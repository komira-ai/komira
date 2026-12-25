# =============================================================================
# run_plan_with and run_plan_write under a RunControl: cancel and progress
# =============================================================================
#
# The plan door's half of what test_run_control proves for run_sql: a logical
# plan, built from SQL on one context (`plan_from_sql`, which is not the SQL
# door) and run on a second, fresh context with no table registered.
#
# What each test proves:
#   * test_a_plan_under_a_fresh_control_counts_every_segment: a plan run
#     under a control nobody cancelled answers the rows it answers without
#     one, and leaves the control's progress at done == total, total above 0;
#     the fresh context parses no statement.
#   * test_a_cancelled_control_refuses_the_plan_at_execute: a control
#     cancelled before the run refuses it at step `execute` with the cancelled
#     error word for word; the run counted its segments and finished none
#     (done 0, total above 0); the context then runs the plan under a fresh
#     control.
#   * test_runs_given_one_control_sum_into_its_progress: two plans given one
#     control leave done and total at twice what the first left.
#   * test_a_cancelled_write_writes_no_file: `run_plan_write` under a
#     cancelled control is refused at `execute` with the cancelled error and
#     creates no file at its destination; under a fresh control the same plan
#     writes the file, answers `Count` 2 and counts every segment.
#   * test_a_refused_destination_is_not_hidden_by_a_cancel: a destination
#     refused at `bind` (a URL) keeps its own refusal under a cancelled
#     control, and nothing is counted (total 0).
#   * test_the_forms_without_a_control_run_as_before: `run_plan` and
#     `run_plan_write` given no control answer and write as before.

from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_BIND,
    STEP_EXECUTE,
    SqlOutcome,
    run_plan,
    run_plan_with,
    run_plan_write,
)
from sdk_exec.engine_write import STORAGE_URL_REFUSED
from sdk_exec.run_control import RunControl
from sql.sql_frontend import plan_from_sql

comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)


def _options() -> EngineOptions:
    return EngineOptions(worker_count=2)


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _authoring(name: String) raises -> EngineContext:
    """A context with the three-row file registered as `three`."""
    var ctx = EngineContext(_options())
    register_parquet(ctx, "three", _three_row_parquet(test_tmpdir() + "/" + name))
    return ctx^


def _plan(ctx: EngineContext) raises -> LogicalPlan:
    """`select k from three where k >= 2 order by k`, bound on `ctx`."""
    return plan_from_sql(
        String("select k from three where k >= 2 order by k"),
        ctx.catalog,
        ctx.footers,
    )


def _k(outcome: SqlOutcome) raises -> List[Int64]:
    """The first column of every row of `outcome`; raises on a refusal."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    var values = List[Int64]()
    for b in range(len(outcome.batches)):
        ref batch = outcome.batches[b]
        for i in range(batch.num_rows()):
            values.append(batch.column_at(0).as_primitive[DType.int64]().get(i))
    return values^


def _assert_two_and_three(outcome: SqlOutcome) raises:
    var got = _k(outcome)
    assert_equal(len(got), 2)
    assert_equal(got[0], Int64(2))
    assert_equal(got[1], Int64(3))


def test_a_plan_under_a_fresh_control_counts_every_segment() raises:
    var authoring = _authoring("plan_control_fresh.parquet")
    var fresh = EngineContext(_options())
    var control = RunControl()
    _assert_two_and_three(
        run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs(), control)
    )
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)
    assert_equal(fresh.statements_parsed, 0)


def test_a_cancelled_control_refuses_the_plan_at_execute() raises:
    var authoring = _authoring("plan_control_cancel.parquet")
    var fresh = EngineContext(_options())
    var control = RunControl()
    control.cancel()
    var out = run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs(), control)
    assert_false(out.ok())
    ref refusal = out.refusal.value()
    assert_equal(refusal.step, String(STEP_EXECUTE))
    assert_equal(refusal.reason, String(_CANCELLED))
    assert_equal(len(out.batches), 0)
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, 0)
    # The context runs the plan again, under a control nobody cancelled.
    _assert_two_and_three(
        run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs(), RunControl())
    )


def test_runs_given_one_control_sum_into_its_progress() raises:
    var authoring = _authoring("plan_control_sum.parquet")
    var fresh = EngineContext(_options())
    var control = RunControl()
    _ = run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs(), control)
    var first = control.snapshot()
    _ = run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs(), control)
    var second = control.snapshot()
    assert_true(first.total > 0)
    assert_equal(second.total, 2 * first.total)
    assert_equal(second.done, second.total)


def _assert_count(outcome: SqlOutcome, rows: Int) raises:
    """`outcome` is one batch of one row: `Count`, holding `rows`."""
    assert_true(outcome.ok())
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), String("Count"))
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(rows))


def test_a_cancelled_write_writes_no_file() raises:
    var authoring = _authoring("plan_control_write_src.parquet")
    var fresh = EngineContext(_options())
    var dest = test_tmpdir() + "/plan_control_write_out.parquet"
    var target = WriteTarget(dest, WFMT_PARQUET, WCOMP_SNAPPY)
    var cancelled = RunControl()
    cancelled.cancel()
    var out = run_plan_write(
        fresh, _plan(authoring), target, LocalOnlyScanFs(), cancelled
    )
    assert_false(out.ok())
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    assert_equal(out.refusal.value().reason, String(_CANCELLED))
    assert_false(exists(dest), "a cancelled write created its file")
    assert_equal(cancelled.snapshot().done, 0)
    # Under a control nobody cancelled, the same plan writes the file.
    var control = RunControl()
    _assert_count(
        run_plan_write(fresh, _plan(authoring), target, LocalOnlyScanFs(), control),
        2,
    )
    assert_true(exists(dest), "the write made no file")
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)


def test_a_refused_destination_is_not_hidden_by_a_cancel() raises:
    var authoring = _authoring("plan_control_url.parquet")
    var fresh = EngineContext(_options())
    var control = RunControl()
    control.cancel()
    var target = WriteTarget(
        String("s3://bucket/o.parquet"), WFMT_PARQUET, WCOMP_SNAPPY
    )
    var out = run_plan_write(
        fresh, _plan(authoring), target, LocalOnlyScanFs(), control
    )
    assert_false(out.ok())
    ref refusal = out.refusal.value()
    assert_equal(refusal.step, String(STEP_BIND))
    assert_true(refusal.reason.startswith(String(STORAGE_URL_REFUSED)), refusal.reason)
    assert_equal(control.snapshot().total, 0)


def test_the_forms_without_a_control_run_as_before() raises:
    var authoring = _authoring("plan_control_none.parquet")
    var fresh = EngineContext(_options())
    _assert_two_and_three(run_plan(fresh, _plan(authoring)))
    _assert_two_and_three(run_plan_with(fresh, _plan(authoring), LocalOnlyScanFs()))
    var dest = test_tmpdir() + "/plan_control_none_out.parquet"
    _assert_count(
        run_plan_write(fresh, _plan(authoring), WriteTarget(dest, WFMT_PARQUET, WCOMP_SNAPPY)),
        2,
    )
    assert_true(exists(dest), "the write made no file")


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_plan_under_a_fresh_control_counts_every_segment]()
    suite.test[test_a_cancelled_control_refuses_the_plan_at_execute]()
    suite.test[test_runs_given_one_control_sum_into_its_progress]()
    suite.test[test_a_cancelled_write_writes_no_file]()
    suite.test[test_a_refused_destination_is_not_hidden_by_a_cancel]()
    suite.test[test_the_forms_without_a_control_run_as_before]()
    suite^.run()

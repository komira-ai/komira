# =============================================================================
# komira_plan_stream_run: a plan under a run handle, its cancel and progress
# =============================================================================
#
# A plan, bound from SQL in this process, and the same plan as a write, run by
# the published libkomira under a run handle (`komira_run_new`), which is the
# control the tests name. No table is registered with the library.
#
# What each test proves:
#   * test_a_plan_under_a_fresh_control_counts_every_segment: a plan run
#     under a control nobody cancelled answers the rows it answers without
#     one, and leaves the control's progress at done == total, total above 0.
#   * test_a_cancelled_control_refuses_the_plan_at_execute: a control
#     cancelled before the run refuses it at step `execute` with the cancelled
#     error word for word; the run counted its segments and finished none
#     (done 0, total above 0); the session then runs the plan under a fresh
#     control.
#   * test_runs_given_one_control_sum_into_its_progress: two plans given one
#     control leave done and total at twice what the first left.
#   * test_a_cancelled_write_writes_no_file: a write under a cancelled control
#     is refused at `execute` with the cancelled error and creates no file at
#     its destination; under a fresh control the same plan writes the file,
#     answers `Count` 2 and counts every segment.
#   * test_a_refused_destination_is_not_hidden_by_a_cancel: a destination
#     refused at `bind` (a URL) keeps its own refusal under a cancelled
#     control, and nothing is counted (total 0).
#   * test_the_forms_without_a_control_run_as_before: `komira_plan_stream`,
#     which takes no control, answers and writes.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.

from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_BIND,
    REFUSED_AT_EXECUTE,
    STATUS_CANCELLED,
    Check,
    SoRefusal,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir

comptime _CANCELLED = (
    "QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the caller"
    " cancelled the run"
)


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


def _session(library: Int, name: String) raises -> SqlDoor:
    """A session with the three-row file registered as `three`."""
    var door = open_sql_door(library)
    door.register_parquet("three", _three_row_parquet(test_tmpdir() + "/" + name))
    return door^


def _plan(door: SqlDoor) raises -> LogicalPlan:
    """`select k from three where k >= 2 order by k`."""
    return door.bind("select k from three where k >= 2 order by k")


def _query(door: SqlDoor) raises -> List[UInt8]:
    return plan_to_bytes(_plan(door))


def _write(door: SqlDoor, path: String) raises -> List[UInt8]:
    """The envelope that writes the rows of `_plan` to the Parquet file `path`."""
    return plan_to_bytes_with_write_target(
        _plan(door), WriteTarget(path, WFMT_PARQUET, WCOMP_SNAPPY)
    )


def _assert_two_and_three(var table: Table) raises:
    var batch = only_batch(table^)
    assert_equal(batch.num_rows(), 2)
    var k = batch.column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0), Int64(2))
    assert_equal(k.get(1), Int64(3))


def _assert_cancelled(refusal: SoRefusal) raises:
    assert_equal(refusal.status, STATUS_CANCELLED)
    assert_equal(refusal.step, REFUSED_AT_EXECUTE)
    assert_equal(refusal.code, "QUERY_CANCELLED")
    assert_equal(refusal.message, String(_CANCELLED))


def _a_plan_under_a_fresh_control_counts_every_segment(library: Int) raises:
    var door = _session(library, "plan_control_fresh.parquet")
    var control = door.door.new_run()
    _assert_two_and_three(door.door.run(_query(door), control))
    var s = control.progress()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)


def _a_cancelled_control_refuses_the_plan_at_execute(library: Int) raises:
    var door = _session(library, "plan_control_cancel.parquet")
    var control = door.door.new_run()
    control.cancel()
    _assert_cancelled(door.door.refusal(_query(door), control))
    var s = control.progress()
    assert_true(s.total > 0)
    assert_equal(s.done, 0)
    # The session runs the plan again, under a control nobody cancelled.
    _assert_two_and_three(door.door.run(_query(door), door.door.new_run()))


def _runs_given_one_control_sum_into_its_progress(library: Int) raises:
    var door = _session(library, "plan_control_sum.parquet")
    var control = door.door.new_run()
    _ = door.door.run(_query(door), control)
    var first = control.progress()
    _ = door.door.run(_query(door), control)
    var second = control.progress()
    assert_true(first.total > 0)
    assert_equal(second.total, 2 * first.total)
    assert_equal(second.done, second.total)


def _assert_count(var table: Table, rows: Int) raises:
    """`table` is one batch of one row: `Count`, holding `rows`."""
    var batch = only_batch(table^)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), String("Count"))
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(rows))


def _a_cancelled_write_writes_no_file(library: Int) raises:
    var door = _session(library, "plan_control_write_src.parquet")
    var dest = test_tmpdir() + "/plan_control_write_out.parquet"
    var write = _write(door, dest)
    var cancelled = door.door.new_run()
    cancelled.cancel()
    _assert_cancelled(door.door.refusal(write, cancelled))
    assert_false(exists(dest), "a cancelled write created its file")
    assert_equal(cancelled.progress().done, 0)
    # Under a control nobody cancelled, the same plan writes the file.
    var control = door.door.new_run()
    _assert_count(door.door.run(write, control), 2)
    assert_true(exists(dest), "the write made no file")
    var s = control.progress()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)


def _a_refused_destination_is_not_hidden_by_a_cancel(library: Int) raises:
    var door = _session(library, "plan_control_url.parquet")
    var control = door.door.new_run()
    control.cancel()
    var refusal = door.door.refusal(_write(door, "s3://bucket/o.parquet"), control)
    assert_equal(refusal.step, REFUSED_AT_BIND)
    assert_true(refusal.message.startswith("bind: STORAGE_URL_REFUSED"), refusal.message)
    assert_equal(control.progress().total, 0)


def _the_forms_without_a_control_run_as_before(library: Int) raises:
    var door = _session(library, "plan_control_none.parquet")
    _assert_two_and_three(door.door.run(_query(door)))
    var dest = test_tmpdir() + "/plan_control_none_out.parquet"
    _assert_count(door.door.run(_write(door, dest)), 2)
    assert_true(exists(dest), "the write made no file")


def test_a_plan_under_a_fresh_control_counts_every_segment() raises:
    _a_plan_under_a_fresh_control_counts_every_segment(LIBKOMIRA)


def test_a_cancelled_control_refuses_the_plan_at_execute() raises:
    _a_cancelled_control_refuses_the_plan_at_execute(LIBKOMIRA)


def test_runs_given_one_control_sum_into_its_progress() raises:
    _runs_given_one_control_sum_into_its_progress(LIBKOMIRA)


def test_a_cancelled_write_writes_no_file() raises:
    _a_cancelled_write_writes_no_file(LIBKOMIRA)


def test_a_refused_destination_is_not_hidden_by_a_cancel() raises:
    _a_refused_destination_is_not_hidden_by_a_cancel(LIBKOMIRA)


def test_the_forms_without_a_control_run_as_before() raises:
    _the_forms_without_a_control_run_as_before(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_plan_under_a_fresh_control_counts_every_segment")
    checks.append(_a_plan_under_a_fresh_control_counts_every_segment)
    names.append("a_cancelled_control_refuses_the_plan_at_execute")
    checks.append(_a_cancelled_control_refuses_the_plan_at_execute)
    names.append("runs_given_one_control_sum_into_its_progress")
    checks.append(_runs_given_one_control_sum_into_its_progress)
    names.append("a_cancelled_write_writes_no_file")
    checks.append(_a_cancelled_write_writes_no_file)
    names.append("a_refused_destination_is_not_hidden_by_a_cancel")
    checks.append(_a_refused_destination_is_not_hidden_by_a_cancel)
    names.append("the_forms_without_a_control_run_as_before")
    checks.append(_the_forms_without_a_control_run_as_before)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

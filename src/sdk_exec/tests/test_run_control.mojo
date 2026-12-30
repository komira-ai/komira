# =============================================================================
# run_plan_with under a RunControl: cancel and progress
# =============================================================================
#
# What these tests prove:
#
#   * A fresh control is not cancelled and reads 0 of 0 segments.
#   * A query run under a control answers as without one and leaves its
#     progress at done == total, with total above 0.
#   * A control cancelled before the run refuses the run at step `execute`
#     with the cancelled error word for word, `pipeline_exec: the query was
#     cancelled: the caller cancelled the run`; the run counted its segments
#     and finished none (done 0, total above 0). The same context then
#     answers the next query.
#   * Cancel is one-way and shared: a cancel through one handle is seen on
#     every handle `share()` made, before and after it; a second cancel does
#     nothing and keeps the reason; a later run given the control is refused
#     too.
#   * Two runs given one control sum into its progress: after the second,
#     done and total are twice what the first left.
#
# Each plan is bound from SQL text against an empty catalog of the test's own
# (`plan_from_sql`) and run by `run_plan_with`. The statement refused at bind
# under a cancelled control, and `run_sql_with` under a control, are held by
# sql_run's test_sql_run_control, where the SQL door is.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from parquet_footers.parquet_footers import ParquetFooters
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import STEP_EXECUTE, SqlOutcome, run_plan_with
from sdk_exec.run_control import RUN_CANCEL_REASON, RunControl
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql

comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)


def _plan(sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, SqlCatalog(), ParquetFooters())


def _run(
    mut ctx: EngineContext, sql: String, control: RunControl
) raises -> SqlOutcome:
    return run_plan_with(ctx, _plan(sql), LocalOnlyScanFs(), control)


def _new_context() raises -> EngineContext:
    return EngineContext(EngineOptions(worker_count=2))


def test_a_fresh_control_is_not_cancelled_and_counts_nothing() raises:
    var control = RunControl()
    assert_false(control.is_cancelled())
    var s = control.snapshot()
    assert_equal(s.done, 0)
    assert_equal(s.total, 0)


def test_a_run_under_a_control_finishes_every_segment() raises:
    var ctx = _new_context()
    var control = RunControl()
    var out = _run(ctx, "select 1 as n", control)
    assert_true(out.ok())
    assert_equal(len(out.batches), 1)
    assert_equal(out.batches[0].num_rows(), 1)
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)


def test_a_cancelled_control_refuses_the_run_at_execute() raises:
    var ctx = _new_context()
    var control = RunControl()
    control.cancel()
    var out = _run(ctx, "select 1 as n", control)
    assert_false(out.ok())
    ref refusal = out.refusal.value()
    assert_equal(refusal.step, String(STEP_EXECUTE))
    assert_equal(refusal.reason, String(_CANCELLED))
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, 0)
    # The context runs the next query, under a control nobody cancelled.
    var fresh = RunControl()
    var next = _run(ctx, "select 2 as n", fresh)
    assert_true(next.ok())
    assert_equal(next.batches[0].num_rows(), 1)


def test_a_cancel_is_one_way_and_shared() raises:
    var control = RunControl()
    var before = control.share()
    control.cancel()
    var after = control.share()
    assert_true(control.is_cancelled())
    assert_true(before.is_cancelled())
    assert_true(after.is_cancelled())
    # A second cancel, through another handle, does nothing.
    before.cancel()
    assert_true(control.is_cancelled())
    assert_equal(control.token().reason(), String(RUN_CANCEL_REASON))
    # Every later run given the control is refused.
    var ctx = _new_context()
    for _ in range(2):
        var out = _run(ctx, "select 1 as n", after)
        assert_equal(out.refusal.value().reason, String(_CANCELLED))


def test_a_cancel_through_a_share_reaches_the_original() raises:
    var control = RunControl()
    var other = control.share()
    other.cancel()
    assert_true(control.is_cancelled())
    var ctx = _new_context()
    var out = _run(ctx, "select 1 as n", control)
    assert_equal(out.refusal.value().reason, String(_CANCELLED))


def test_runs_given_one_control_sum_into_its_progress() raises:
    var ctx = _new_context()
    var control = RunControl()
    assert_true(_run(ctx, "select 1 as n", control).ok())
    var first = control.snapshot()
    assert_true(first.total > 0)
    assert_true(_run(ctx, "select 1 as n", control.share()).ok())
    var second = control.snapshot()
    assert_equal(second.total, 2 * first.total)
    assert_equal(second.done, second.total)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_fresh_control_is_not_cancelled_and_counts_nothing]()
    suite.test[test_a_run_under_a_control_finishes_every_segment]()
    suite.test[test_a_cancelled_control_refuses_the_run_at_execute]()
    suite.test[test_a_cancel_is_one_way_and_shared]()
    suite.test[test_a_cancel_through_a_share_reaches_the_original]()
    suite.test[test_runs_given_one_control_sum_into_its_progress]()
    suite^.run()

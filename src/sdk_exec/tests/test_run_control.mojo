# =============================================================================
# run_plan_with under a RunControl: cancel and progress
# =============================================================================
#
# What these tests prove:
#
#   * A fresh control is not cancelled and reads 0 of 0 segments.
#   * Cancel is one-way and shared: a cancel through one handle is seen on
#     every handle `share()` made, before and after it; a second cancel does
#     nothing and keeps the reason; a later run given the control is refused
#     with the cancelled error word for word, `pipeline_exec: the query was
#     cancelled: the caller cancelled the run`.
#   * A cancel through a share reaches the original: a run given the original
#     is refused with the same error.
#
# Each plan is bound from SQL text against an empty catalog of the test's own
# (`plan_from_sql`) and run by `run_plan_with`. A run under a control through
# libkomira is held by komira_engine_linked_conformance's
# test_run_plan_control: a fresh control counting every segment, a cancelled
# control refusing the plan at `execute` and the session running on, and two
# runs summing into one control's progress. The statement refused at bind
# under a cancelled control, and `run_sql_with` under a control, are held by
# sql_run's test_sql_run_control, where the SQL door is.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from parquet_footers.parquet_footers import ParquetFooters
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import SqlOutcome, run_plan_with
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


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_fresh_control_is_not_cancelled_and_counts_nothing]()
    suite.test[test_a_cancel_is_one_way_and_shared]()
    suite.test[test_a_cancel_through_a_share_reaches_the_original]()
    suite^.run()

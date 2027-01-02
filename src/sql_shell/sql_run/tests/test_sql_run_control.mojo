# =============================================================================
# sql_run under a RunControl: the SQL door's refusals and run_sql_with
# =============================================================================
#
# The SQL text is bound against the catalog of a `SqlEngine` (sql_run) and the
# plan runs on its engine context with sdk_exec's `run_plan_with`. A plan's
# cancel and progress under a control are held through libkomira by
# komira_engine_linked_conformance's test_run_plan_control, and the control's
# own handles by sdk_exec's test_run_control.
#
# What these tests prove:
#
#   * A statement refused before its plan runs (a bind error) is refused at its
#     own step under a cancelled control: the control does not hide it.
#   * `run_sql_with` given a control is cancelled the same way: refused at step
#     `execute` with the cancelled error word for word.

from std.testing import TestSuite, assert_equal, assert_false

from pipeline_exec.source_parquet import LocalOnlyScanFs
from sdk_exec.engine_options import EngineOptions
from sdk_exec.run_control import RunControl
from sql_run.sql_run import STEP_BIND, STEP_EXECUTE, SqlEngine, run_sql, run_sql_with

comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)


def _new_context() raises -> SqlEngine:
    return SqlEngine(EngineOptions(worker_count=2))


def test_a_bind_refusal_is_not_hidden_by_a_cancel() raises:
    var ctx = _new_context()
    var control = RunControl()
    control.cancel()
    var out = run_sql(ctx, "select * from nosuch", control)
    assert_false(out.ok())
    assert_equal(out.refusal.value().step, String(STEP_BIND))
    assert_equal(control.snapshot().total, 0)


def test_run_sql_with_is_cancelled_the_same_way() raises:
    var ctx = _new_context()
    var control = RunControl()
    control.cancel()
    var out = run_sql_with(ctx, "select 1 as n", LocalOnlyScanFs(), control)
    ref refusal = out.refusal.value()
    assert_equal(refusal.step, String(STEP_EXECUTE))
    assert_equal(refusal.reason, String(_CANCELLED))


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_bind_refusal_is_not_hidden_by_a_cancel]()
    suite.test[test_run_sql_with_is_cancelled_the_same_way]()
    suite^.run()

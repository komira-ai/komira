# =============================================================================
# Ctrl-C as a count, and a run it cancels, against the stand-in of ABI 1.12
# =============================================================================
#
# Covers `sql_shell.interrupt` and `SqlShell.run_plan` with a mark: the
# SIGINT latch's count, and plan runs on komira's stand-in of ABI 1.12
# (src/komira/tests/standin/runs.c, staged at `standin/runs.lib`), which
# answers by the worker count the shell asks for (its header lists them). A
# SIGINT is raised in this process with komira_mojo_sigint_raise, which the
# held latch counts.
#
# What each test proves:
#   * test_the_latch_counts_each_sigint: with the latch held, each SIGINT
#     moves the count by one; a mark sees the SIGINTs after it and none
#     before; the process lives on.
#   * test_a_sigint_cancels_a_held_run: a run the stand-in holds until its
#     handle is cancelled ends, after a SIGINT that follows the mark, as the
#     library's own QUERY_CANCELLED refusal at step execute.
#   * test_a_run_with_no_sigint_is_not_cancelled: with a mark and no SIGINT
#     after it, a run the stand-in refuses comes back as that refusal, and a
#     run it answers comes back as its answer (a released stream:
#     RESULT_NOT_READ), not as a cancel.
from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_true

from sql_shell import RESULT_NOT_READ, ShellPlan, ShellRefusal, SigintLatch, SqlShell

comptime _RUNS = "standin/runs.lib"


def _sigint():
    _ = external_call["komira_mojo_sigint_raise", Int32]()


def test_the_latch_counts_each_sigint() raises:
    var latch = SigintLatch()
    var before = latch.mark()
    _sigint()
    var between = latch.mark()
    assert_equal(before.since(), 1)
    assert_equal(between.since(), 0)
    _sigint()
    _sigint()
    assert_equal(before.since(), 3)
    assert_equal(between.since(), 2)
    assert_true(latch.start().since() >= 3)


def _refusal(workers: Int, raise_first: Bool) raises -> ShellRefusal:
    var latch = SigintLatch()
    var shell = SqlShell(_RUNS, workers)
    var mark = latch.mark()
    if raise_first:
        _sigint()
    var refusal: Optional[ShellRefusal] = None
    try:
        _ = shell.run_plan(ShellPlan([UInt8(1), UInt8(2)], False), mark)
    except e:
        refusal = e^
    # Held until here: a dropped latch puts SIGINT's own action back, and the
    # SIGINT raised above must be counted, not end the test.
    _ = latch^
    if not refusal:
        raise Error("the stand-in answered for " + String(workers))
    return refusal.take()


def test_a_sigint_cancels_a_held_run() raises:
    var r = _refusal(2, True)
    assert_equal(r.step, "execute")
    assert_equal(r.message, "QUERY_CANCELLED: execute: the stand-in's run was cancelled")
    assert_equal(r.code(), "QUERY_CANCELLED")


def test_a_run_with_no_sigint_is_not_cancelled() raises:
    var refused = _refusal(3, False)
    assert_equal(refused.step, "lower")
    assert_equal(refused.message, "lower: stand-in refusal")
    var answered = _refusal(1, False)
    assert_equal(answered.step, "")
    assert_true(answered.message.startswith(String(RESULT_NOT_READ)), answered.message)


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_latch_counts_each_sigint]()
    suite.test[test_a_sigint_cancels_a_held_run]()
    suite.test[test_a_run_with_no_sigint_is_not_cancelled]()
    suite^.run()

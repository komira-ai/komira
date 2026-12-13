# =============================================================================
# test_run_with_timeout.mojo -- run_with_timeout: a command run to its end
# under a time limit and an output cap.
#
# One claim per `test_` function (TestSuite). What each holds:
#
#   test_a_command_within_its_limit_returns_its_exit_code_and_both_streams
#       a command that ends by itself: its exit code, both streams whole and
#       apart, not timed out, nothing cut.
#   test_a_command_past_its_limit_is_killed
#       a command that never ends is killed with SIGKILL at its limit and
#       reported as timed out; a limit of 0 kills at once.
#   test_a_command_past_its_limit_is_killed_with_its_group   (Linux)
#       the helper a command started is killed too, by SIGKILL: this process
#       becomes a child subreaper, so it reaps the orphaned helper itself and
#       reads how it ended. Killing only the command's pid leaves the helper
#       to exit by itself, with code 0.
#   test_helpers_left_running_go_when_the_command_ends   (Linux)
#       a command that exits while a helper it started still holds its
#       output open is not timed out: the helper is killed with the group
#       when the command ends, so the output reaches its end.
#   test_output_past_the_cap_is_cut_and_the_cut_is_reported
#       10000 bytes on stdout with a cap of 4096: the first 4096 are kept,
#       every byte is counted and the cut is reported; stderr, under the cap,
#       is not cut.
#   test_output_at_the_cap_is_not_cut_and_a_zero_cap_keeps_nothing
#       the boundary: exactly the cap is kept whole and not reported cut, one
#       byte more is cut; a cap of 0 keeps nothing and reports any output as
#       cut, and no output at all is not cut.
#   test_output_past_the_pipe_buffer_on_both_streams_still_runs_to_its_end
#       1 MiB on each stream with a cap of 16: the bytes past the cap are
#       still read, so the command never blocks on a full pipe and ends by
#       itself (a reader that stops at the cap would time it out).
#   test_a_command_that_closes_its_output_early_is_still_waited_for
#       a command that closes stdout, or both streams, and runs on: its exit
#       code and what it wrote later on stderr are still returned.
#   test_the_command_reads_an_empty_input
#       the command's stdin is a pipe closed at once: `cat` reads end of file
#       and the command goes on, instead of waiting on this process's stdin.
#   test_bad_arguments_and_a_program_that_cannot_start_are_refused
#       a negative limit, a negative cap and a missing program each raise,
#       with the exact message.
#
# Timing: no test measures time. Each limit is either far beyond what the
# command needs (60 s for a command that ends at once) or one the command can
# never meet (it sleeps 30 s or waits for a helper that does).
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from supervisor import (
    ChildSpec,
    SIGKILL,
    adopt_orphans,
    run_with_timeout,
)
from supervisor.proc_ffi import proc_reap


comptime _AMPLE_MS = 60_000


def _helper_ended_by_sigkill(stdout: String) raises:
    """Reap the helper whose pid is `stdout` (this process is its subreaper)
    and check that SIGKILL ended it. A blocking reap: a helper nothing killed
    ends after its own 30 s with code 0, and the check fails."""
    var helper = Int32(atol(String(stdout.strip())))
    assert_true(helper > Int32(0), "the helper's pid: " + stdout)
    var r = proc_reap(helper, nohang=False)
    assert_true(r.collected, "the helper was reaped here")
    assert_true(r.signaled, "the helper was ended by a signal")
    assert_equal(r.signal, SIGKILL, "by SIGKILL")


def test_a_command_within_its_limit_returns_its_exit_code_and_both_streams() raises:
    var r = run_with_timeout(
        ChildSpec.shell("echo out-1; echo err-1 >&2; echo out-2; exit 3"),
        _AMPLE_MS,
        4096,
    )
    assert_false(r.timed_out)
    assert_equal(r.exit.exit_code, Int32(3))
    assert_equal(r.exit.signal, Int32(-1))
    assert_equal(r.stdout, "out-1\nout-2\n")
    assert_equal(r.stderr, "err-1\n")
    assert_equal(r.stdout_bytes, 12)
    assert_equal(r.stderr_bytes, 6)
    assert_false(r.stdout_cut())
    assert_false(r.stderr_cut())


def test_a_command_past_its_limit_is_killed() raises:
    for limit in [200, 0]:
        var r = run_with_timeout(ChildSpec.shell("exec sleep 30"), limit, 4096)
        assert_true(r.timed_out, "timed out at limit " + String(limit))
        assert_equal(r.exit.signal, SIGKILL, "killed at limit " + String(limit))
        assert_equal(r.exit.exit_code, Int32(-1))
        assert_equal(r.exit.shell_code, Int32(137))


comptime _NO_SUBREAPER = (
    "  SKIP (no child subreaper off Linux, so the helper cannot be reaped here)"
)


def test_a_command_past_its_limit_is_killed_with_its_group() raises:
    comptime if CompilationTarget.is_linux():
        _killed_with_its_group()
    else:
        print(_NO_SUBREAPER)


def _killed_with_its_group() raises:
    assert_true(adopt_orphans(), "this process is a child subreaper")
    # The helper's pid is printed right after the fork; the limit is far
    # beyond that, and the command never ends before it (it waits for a
    # helper that sleeps 30 s).
    var r = run_with_timeout(
        ChildSpec.shell("sleep 30 & echo $!; wait"), 5000, 4096
    )
    assert_true(r.timed_out)
    assert_equal(r.exit.signal, SIGKILL, "the command was killed")
    _helper_ended_by_sigkill(r.stdout)


def test_helpers_left_running_go_when_the_command_ends() raises:
    comptime if CompilationTarget.is_linux():
        _helpers_go_with_the_command()
    else:
        print(_NO_SUBREAPER)


def _helpers_go_with_the_command() raises:
    assert_true(adopt_orphans(), "this process is a child subreaper")
    var r = run_with_timeout(
        ChildSpec.shell("sleep 30 & echo $!"), _AMPLE_MS, 4096
    )
    assert_false(r.timed_out, "the output ended when the command did")
    assert_equal(r.exit.exit_code, Int32(0))
    _helper_ended_by_sigkill(r.stdout)


def test_output_past_the_cap_is_cut_and_the_cut_is_reported() raises:
    var r = run_with_timeout(
        ChildSpec.shell(
            "i=0; while [ $i -lt 1000 ]; do printf 0123456789; i=$((i+1)); done;"
            + " echo e >&2"
        ),
        _AMPLE_MS,
        4096,
    )
    var expected = String("")
    for _ in range(409):
        expected += "0123456789"
    expected += "012345"
    assert_false(r.timed_out)
    assert_equal(r.exit.exit_code, Int32(0))
    assert_equal(r.stdout.byte_length(), 4096)
    assert_equal(r.stdout, expected, "the first 4096 bytes")
    assert_equal(r.stdout_bytes, 10000, "every byte written is counted")
    assert_true(r.stdout_cut(), "the cut is reported")
    assert_equal(r.stderr, "e\n")
    assert_equal(r.stderr_bytes, 2)
    assert_false(r.stderr_cut(), "stderr was under the cap")


def test_output_at_the_cap_is_not_cut_and_a_zero_cap_keeps_nothing() raises:
    var at = run_with_timeout(ChildSpec.shell("printf abcd"), _AMPLE_MS, 4)
    assert_equal(at.stdout, "abcd")
    assert_equal(at.stdout_bytes, 4)
    assert_false(at.stdout_cut(), "exactly the cap is not a cut")

    var over = run_with_timeout(ChildSpec.shell("printf abcd"), _AMPLE_MS, 3)
    assert_equal(over.stdout, "abc")
    assert_equal(over.stdout_bytes, 4)
    assert_true(over.stdout_cut(), "one byte past the cap is a cut")

    var zero = run_with_timeout(
        ChildSpec.shell("printf abcd; printf x >&2"), _AMPLE_MS, 0
    )
    assert_equal(zero.stdout, "")
    assert_equal(zero.stderr, "")
    assert_equal(zero.stdout_bytes, 4)
    assert_equal(zero.stderr_bytes, 1)
    assert_true(zero.stdout_cut())
    assert_true(zero.stderr_cut())
    assert_equal(zero.exit.exit_code, Int32(0))

    var silent = run_with_timeout(ChildSpec.shell("exit 0"), _AMPLE_MS, 0)
    assert_equal(silent.stdout_bytes, 0)
    assert_false(silent.stdout_cut(), "no output is not a cut")
    assert_false(silent.stderr_cut())


def test_output_past_the_pipe_buffer_on_both_streams_still_runs_to_its_end() raises:
    comptime MIB = 1048576
    # Only the applets every test platform has: the macOS test tools hold no
    # `yes`, so the bytes are /dev/zero's, turned into `y` by `tr`.
    var r = run_with_timeout(
        ChildSpec.shell(
            "head -c 1048576 /dev/zero | tr '\\000' y;"
            + " head -c 1048576 /dev/zero | tr '\\000' x >&2; exit 5"
        ),
        _AMPLE_MS,
        16,
    )
    assert_false(r.timed_out, "the command ran to its end")
    assert_equal(r.exit.exit_code, Int32(5))
    assert_equal(r.stdout, "y" * 16)
    assert_equal(r.stderr, "x" * 16)
    assert_equal(r.stdout_bytes, MIB)
    assert_equal(r.stderr_bytes, MIB)
    assert_true(r.stdout_cut())
    assert_true(r.stderr_cut())


def test_a_command_that_closes_its_output_early_is_still_waited_for() raises:
    var both = run_with_timeout(
        ChildSpec.shell("exec >/dev/null 2>&1; sleep 1; exit 4"), _AMPLE_MS, 4096
    )
    assert_false(both.timed_out)
    assert_equal(both.exit.exit_code, Int32(4))
    assert_equal(both.stdout, "")
    assert_equal(both.stderr, "")

    var out_only = run_with_timeout(
        ChildSpec.shell("echo early; exec >/dev/null; sleep 1; echo late >&2"),
        _AMPLE_MS,
        4096,
    )
    assert_false(out_only.timed_out)
    assert_equal(out_only.exit.exit_code, Int32(0))
    assert_equal(out_only.stdout, "early\n")
    assert_equal(out_only.stderr, "late\n")


def test_the_command_reads_an_empty_input() raises:
    var r = run_with_timeout(ChildSpec.shell("cat; echo done"), _AMPLE_MS, 4096)
    assert_false(r.timed_out)
    assert_equal(r.stdout, "done\n")
    assert_equal(r.exit.exit_code, Int32(0))


def _refusal(var spec: ChildSpec, limit_ms: Int, max_output_bytes: Int) -> String:
    try:
        _ = run_with_timeout(spec^, limit_ms, max_output_bytes)
    except e:
        return String(e)
    return String("no refusal")


def test_bad_arguments_and_a_program_that_cannot_start_are_refused() raises:
    assert_equal(
        _refusal(ChildSpec.shell("exit 0"), -1, 4096),
        "run_with_timeout: limit_ms is -1; it must be 0 or more",
    )
    assert_equal(
        _refusal(ChildSpec.shell("exit 0"), _AMPLE_MS, -1),
        "run_with_timeout: max_output_bytes is -1; it must be 0 or more",
    )
    assert_equal(
        _refusal(ChildSpec("/nonexistent/komira-run-with-timeout"), _AMPLE_MS, 4096),
        "run_with_timeout: cannot start /nonexistent/komira-run-with-timeout: errno 2",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

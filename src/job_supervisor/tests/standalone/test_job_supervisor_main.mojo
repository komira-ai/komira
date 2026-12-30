# =============================================================================
# test_job_supervisor_main.mojo -- the job_supervisor_main program, started
# as a process
# =============================================================================
#
# The program is this test's data (BUCK: `mojo_test`
# `test_job_supervisor_main`): komira's build of `main/job_supervisor_main.mojo`,
# which builds the program's `BlockingRuntime`, hands its reactor and the
# arguments to `run_entrypoint`, and exits with the status that returns. Each
# case starts the program through supervisor's `Supervisor` with arguments the
# entrypoint refuses before anything runs, so nothing is dialled or spawned,
# and asserts how the process ended and everything it wrote:
#
#   * an unknown flag: exit status 2 (not a signal), nothing on stdout, and
#     stderr exactly the refusal naming the flag;
#   * a flag with no value: the same, with that refusal. Its text names the
#     first argument, so a program that passed its own path along as an
#     argument (a bare word, refused with another message) fails here.
#
# Reaching either refusal means the program built its runtime: `main` builds
# it before it calls `run_entrypoint`, and a runtime it cannot build is a
# refusal with the runtime's own message instead.
#
# Standalone, not in `test_srcs`: the program imports the gated library, so a
# gated test that ran it would wait for itself.
# =============================================================================

from std.testing import assert_equal, assert_true

from supervisor.supervisor import ChildSpec, Supervisor


comptime _PROGRAM = "job_supervisor/bin/job_supervisor_main"


struct _Ran(Movable):
    """How a run ended and what it wrote."""

    var stdout: String
    var stderr: String
    var exit_code: Int32
    var signal: Int32

    def __init__(
        out self,
        var stdout: String,
        var stderr: String,
        exit_code: Int32,
        signal: Int32,
    ):
        self.stdout = stdout^
        self.stderr = stderr^
        self.exit_code = exit_code
        self.signal = signal


def _run(arg: String) raises -> _Ran:
    """Start the program with the one argument `arg`, drain both of its
    pipes to the end, and reap it."""
    var spec = ChildSpec(String(_PROGRAM))
    spec.with_arg(arg)
    var sup = Supervisor()
    var pid = sup.spawn(spec)
    assert_true(pid > Int32(0), "spawn " + _PROGRAM + ": " + String(pid))
    var out = sup.drain_both(sup.stdout_fd(), sup.stderr_fd())
    var info = sup.wait_exit()
    return _Ran(String(out[0]), String(out[1]), info.exit_code, info.signal)


def _assert_refused(ran: _Ran, stderr: String) raises:
    assert_equal(ran.signal, Int32(-1), "ended by a signal: " + ran.stderr)
    assert_equal(ran.exit_code, Int32(2), "a refused start exits 2: " + ran.stderr)
    assert_equal(ran.stdout, String(""), "nothing on stdout")
    assert_equal(ran.stderr, stderr, "stderr")


def test_an_unknown_flag_exits_2_naming_it() raises:
    _assert_refused(
        _run(String("--bogus=1")),
        String("job supervisor: unknown flag --bogus\n"),
    )
    print("  test_an_unknown_flag_exits_2_naming_it: PASS")


def test_a_flag_with_no_value_exits_2_naming_it() raises:
    _assert_refused(
        _run(String("--job-name")),
        String(
            "job supervisor: flag --job-name has no value (write"
            " --job-name=VALUE)\n"
        ),
    )
    print("  test_a_flag_with_no_value_exits_2_naming_it: PASS")


def main() raises:
    print("test_job_supervisor_main:")
    test_an_unknown_flag_exits_2_naming_it()
    test_a_flag_with_no_value_exits_2_naming_it()
    print("test_job_supervisor_main: ALL PASS")

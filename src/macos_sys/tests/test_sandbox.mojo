# =============================================================================
# macos_sys/tests/test_sandbox.mojo -- a Seatbelt profile, applied in a
# process this test starts.
# =============================================================================
#
# A profile is applied for good, so it is applied in a child: this test
# binary started again with a marker argument and the case to run. The
# child prints what it saw and the test reads it.
#
# On Darwin: a profile that denies running the program its parameter names
# (`/bin/ls`, given as the parameter `DENIED`) is applied, after which the
# child cannot start `/bin/ls` and still starts `/bin/echo`; a profile the
# library cannot compile is refused with the library's own message, which
# names the operation it does not know.
#
# A process that runs under a sandbox already (a build farm's macOS worker
# runs its tests in one) is refused any profile, EPERM: the deny case then
# asserts that refusal by its exact text and prints that it skipped the
# rest, and why.
#
# On any other system the call is refused ENOSYS by name, in the test's own
# process (nothing is applied).
# =============================================================================

from std.sys import argv
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.sys_error import Errno
from supervisor import ChildSpec, Supervisor

from macos_sys import apply_sandbox_profile

comptime _CHILD = "--macos-sys-sandbox-child"
"""The marker that makes this binary run one case as the child."""

comptime _DENY_EXEC = (
    '(version 1)(allow default)(deny process-exec (literal (param "DENIED")))'
)
comptime _UNKNOWN_OPERATION = "(version 1)(allow komira-no-such-operation)"


def _ran(path: String) -> Bool:
    """Whether `path` (a program that takes no input) could be started; it
    is waited for."""
    var sup = Supervisor()
    var pid = sup.spawn(ChildSpec(path))
    if pid > 0:
        _ = sup.wait_exit()
    sup.close()
    return pid > 0


def _child(which: String) raises:
    if which == "deny":
        try:
            apply_sandbox_profile(_DENY_EXEC, ["DENIED", "/bin/ls"])
        except e:
            print("refused:", e)
            return
        print("ls", "ran" if _ran("/bin/ls") else "refused")
        print("echo", "ran" if _ran("/bin/echo") else "refused")
        return
    try:
        apply_sandbox_profile(_UNKNOWN_OPERATION, List[String]())
        print("applied")
    except e:
        print(e)


def _run_child(which: String) raises -> String:
    var spec = ChildSpec(String(argv()[0]))
    spec.with_arg(String(_CHILD))
    spec.with_arg(which)
    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0, "the child did not start")
    var out = sup.drain_pipe(sup.stdout_fd())
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    assert_equal(Int(info.exit_code), 0, out + err)
    return out^


def test_a_profile_denies_what_its_parameter_names() raises:
    comptime if CompilationTarget.is_macos():
        var said = _run_child("deny")
        if said.startswith("refused: "):
            assert_equal(
                said,
                "refused: sandbox_init_with_parameters: Operation not"
                " permitted\n",
            )
            print(
                "SKIP test_a_profile_denies_what_its_parameter_names: this"
                " process runs under a sandbox already, which refuses another"
                " profile (EPERM); the denial was not checked"
            )
            return
        assert_equal(said, "ls refused\necho ran\n")
    else:
        var why = String()
        try:
            apply_sandbox_profile(_DENY_EXEC, ["DENIED", "/bin/ls"])
        except e:
            why = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(why, "sandbox_init_with_parameters: ENOSYS (errno 38)")


def test_a_profile_the_library_refuses_carries_its_message() raises:
    comptime if CompilationTarget.is_macos():
        var said = _run_child("unknown")
        assert_true(
            said.startswith("sandbox_init_with_parameters: "), said
        )
        assert_true("komira-no-such-operation" in said, said)
    else:
        var why = String()
        try:
            apply_sandbox_profile(_UNKNOWN_OPERATION, List[String]())
        except e:
            why = String(e)
        assert_equal(why, "sandbox_init_with_parameters: ENOSYS (errno 38)")


def main() raises:
    var args = argv()
    if len(args) > 2 and String(args[1]) == _CHILD:
        _child(String(args[2]))
        return
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# macos_sys/tests/test_audit.mojo -- audit sessions, against processes this
# test starts.
# =============================================================================
#
# A new session is for good, so it is opened in a child: this test binary
# started again with a marker argument, which opens the session, prints its
# id and then becomes `/bin/cat` (execv), holding its standard input open
# and staying in the session.
#
# On Darwin as root: the child's session, read by pid, is the id it printed,
# and differs from the session of a `/bin/cat` started from the test, which
# is the test's own. On Darwin as another user: both calls are root's, and
# each is refused EPERM by name. On any other system each call is refused
# ENOSYS by name.
# =============================================================================

from std.sys import argv
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.process_calls import execv, geteuid
from libc.sys_error import Errno
from supervisor import ChildSpec, Supervisor

from macos_sys import audit_session_of, new_audit_session

comptime _CHILD = "--macos-sys-audit-child"
"""The marker that makes this binary open a session and become cat."""


def _child() raises:
    var asid = new_audit_session(geteuid())
    print(asid, flush=True)
    execv("/bin/cat", ["cat"])


def _started(mut sup: Supervisor, var spec: ChildSpec) raises -> Int32:
    spec.set_stdin_pipe()
    var pid = sup.spawn(spec)
    assert_true(pid > 0, "the child did not start")
    return pid


def _end(mut sup: Supervisor):
    sup.close_stdin()
    _ = sup.wait_exit()
    sup.close()


def _line(mut sup: Supervisor) raises -> String:
    var said = String()
    while not said.endswith("\n"):
        var chunk = sup.read_blocking(sup.stdout_fd())
        assert_true(not (chunk.eof or chunk.error), "the child said nothing")
        said += chunk.text
    return String(said.removesuffix("\n"))


def test_a_new_session_is_the_childs_and_not_the_tests() raises:
    comptime if CompilationTarget.is_macos():
        if geteuid() != 0:
            var opened = String()
            try:
                _ = new_audit_session(geteuid())
            except e:
                opened = String(e)
                assert_true(e.errno == Errno.EPERM)
            assert_equal(
                opened,
                "setaudit_addr(auid "
                + String(geteuid())
                + ", AU_ASSIGN_ASID): EPERM (errno 1)",
            )
            var cat = Supervisor()
            var pid = _started(cat, ChildSpec("/bin/cat"))
            var read = String()
            try:
                _ = audit_session_of(pid)
            except e:
                read = String(e)
            _end(cat)
            assert_equal(
                read,
                "auditon(A_GETPINFO_ADDR, " + String(pid) + "): EPERM (errno 1)",
            )
            return
        var own = Supervisor()
        var cat = _started(own, ChildSpec("/bin/cat"))
        var tests = audit_session_of(cat).value()
        var child = Supervisor()
        var spec = ChildSpec(String(argv()[0]))
        spec.with_arg(String(_CHILD))
        var pid = _started(child, spec^)
        var printed = Int32(Int(_line(child)))
        assert_equal(audit_session_of(pid).value(), printed)
        assert_true(printed != tests, String(printed))
        _end(child)
        _end(own)
    else:
        var opened = String()
        try:
            _ = new_audit_session(UInt32(501))
        except e:
            opened = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(
            opened, "setaudit_addr(auid 501, AU_ASSIGN_ASID): ENOSYS (errno 38)"
        )
        var read = String()
        try:
            _ = audit_session_of(Int32(1))
        except e:
            read = String(e)
        assert_equal(read, "auditon(A_GETPINFO_ADDR, 1): ENOSYS (errno 38)")


def main() raises:
    var args = argv()
    if len(args) > 1 and String(args[1]) == _CHILD:
        _child()
        return
    TestSuite.discover_tests[__functions_in_module()]().run()

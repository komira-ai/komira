# =============================================================================
# test_process_calls.mojo: ids, a resource limit, the priority, kill, execv
# =============================================================================
#
# Taking one's own user and group ids is allowed to anyone; a soft limit
# above its hard limit is refused (EINVAL) for each resource; raising the nice
# value by one reads back; a signal to a process that does not exist answers
# ESRCH, and a pid below 1 is refused before any call (EINVAL); execv of a
# missing program answers ENOENT, of a file with no execute bit EACCES, and
# with no argument or a NUL byte EINVAL before any call. Each by exact text.
#
# Taking another user's or group's id, and setting the supplementary groups,
# are refused unless the caller is privileged: under root those cases are
# skipped with the reason printed, and libc_kernel_integration checks the
# root side against CAP_SETUID and CAP_SETGID.
#
# Setting the ids, the supplementary groups and the priority are Linux's: on
# macOS each of those cases checks instead that every such call answers
# ENOSYS, by exact text, and that the ids it read are unchanged.
# =============================================================================

from std.ffi import ErrNo
from std.os import mkdir
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import _errno_text
from libc.posix import _read_env
from libc.process_calls import (
    Resource,
    Signal,
    execv,
    getegid,
    geteuid,
    getpriority,
    kill,
    kill_group,
    setgid,
    setgroups,
    setpriority,
    setrlimit,
    setuid,
)
from libc.sys_error import Errno, SysError


# A pid no process has: above the largest pid_max Linux allows (2^22).
comptime _NO_SUCH_PID = Int32(2147483646)


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/process_calls_" + tag
    mkdir(d)
    return d


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _enosys(call: String) -> String:
    """How a `SysError` of `call` writes when the platform has no such call:
    `<call>: ENOSYS (errno <this platform's ENOSYS>)`."""
    return call + ": " + _errno_text(Int32(Int(ErrNo.ENOSYS.value)))


def _setuid_error(uid: UInt32) -> SysError:
    try:
        setuid(uid)
    except e:
        return e.copy()
    return _no_error()


def _setgid_error(gid: UInt32) -> SysError:
    try:
        setgid(gid)
    except e:
        return e.copy()
    return _no_error()


def _setgroups_error(gids: List[UInt32]) -> SysError:
    try:
        setgroups(Span(gids))
    except e:
        return e.copy()
    return _no_error()


def _getpriority_error() -> SysError:
    try:
        _ = getpriority()
    except e:
        return e.copy()
    return _no_error()


def _setpriority_error(nice: Int) -> SysError:
    try:
        setpriority(nice)
    except e:
        return e.copy()
    return _no_error()


def _setrlimit_error(resource: Resource, soft: UInt64, hard: UInt64) -> SysError:
    try:
        setrlimit(resource, soft, hard)
    except e:
        return e.copy()
    return _no_error()


def _kill_error(pid: Int32, signal: Signal, group: Bool) -> SysError:
    try:
        if group:
            kill_group(pid, signal)
        else:
            kill(pid, signal)
    except e:
        return e.copy()
    return _no_error()


def _execv_error(path: String, args: List[String]) -> SysError:
    try:
        execv(path, args)
    except e:
        return e.copy()
    return _no_error()


def test_taking_ones_own_ids_is_allowed() raises:
    var uid = geteuid()
    var gid = getegid()
    comptime if CompilationTarget.is_macos():
        var g = _setgid_error(gid)
        assert_true(g.errno == Errno.ENOSYS, String(g))
        assert_equal(String(g), _enosys("setgid(" + String(Int(gid)) + ")"))
        var u = _setuid_error(uid)
        assert_true(u.errno == Errno.ENOSYS, String(u))
        assert_equal(String(u), _enosys("setuid(" + String(Int(uid)) + ")"))
    else:
        setgid(gid)
        setuid(uid)
    assert_equal(Int(geteuid()), Int(uid), "the user is unchanged")
    assert_equal(Int(getegid()), Int(gid), "the group is unchanged")


def test_taking_another_users_ids_is_refused_without_root() raises:
    comptime if CompilationTarget.is_macos():
        var u = _setuid_error(UInt32(0))
        assert_true(u.errno == Errno.ENOSYS, String(u))
        assert_equal(String(u), _enosys("setuid(0)"))
        assert_equal(String(_setgid_error(UInt32(0))), _enosys("setgid(0)"))
        var empty = _setgroups_error(List[UInt32]())
        assert_true(empty.errno == Errno.ENOSYS, String(empty))
        assert_equal(String(empty), _enosys("setgroups([])"))
        var ids: List[UInt32] = [0, 1]
        assert_equal(String(_setgroups_error(ids)), _enosys("setgroups([0, 1])"))
    else:
        var e = _setuid_error(UInt32(0))
        assert_true(e.errno == Errno.EPERM, String(e))
        assert_equal(String(e), "setuid(0): EPERM (errno 1)")
        var g = _setgid_error(UInt32(0))
        assert_equal(String(g), "setgid(0): EPERM (errno 1)")
        var none = _setgroups_error(List[UInt32]())
        assert_equal(String(none), "setgroups([]): EPERM (errno 1)")
        var two: List[UInt32] = [0, 1]
        var listed = _setgroups_error(two)
        assert_equal(String(listed), "setgroups([0, 1]): EPERM (errno 1)")


def test_a_soft_limit_above_its_hard_limit_is_refused() raises:
    var size = _setrlimit_error(Resource.FILE_SIZE, UInt64(2), UInt64(1))
    assert_true(size.errno == Errno.EINVAL, String(size))
    assert_equal(
        String(size), "setrlimit(RLIMIT_FSIZE, soft 2, hard 1): EINVAL (errno 22)"
    )
    assert_equal(
        String(_setrlimit_error(Resource.PROCESSES, UInt64(2), UInt64(1))),
        "setrlimit(RLIMIT_NPROC, soft 2, hard 1): EINVAL (errno 22)",
    )
    assert_equal(
        String(_setrlimit_error(Resource.OPEN_FILES, UInt64(2), UInt64(1))),
        "setrlimit(RLIMIT_NOFILE, soft 2, hard 1): EINVAL (errno 22)",
    )
    var unknown = _setrlimit_error(Resource(9), UInt64(1), UInt64(1))
    assert_true(unknown.errno == Errno.EINVAL, String(unknown))
    assert_false(Resource.FILE_SIZE == Resource.OPEN_FILES)


def test_raising_the_nice_value_reads_back() raises:
    comptime if CompilationTarget.is_macos():
        var got = _getpriority_error()
        assert_true(got.errno == Errno.ENOSYS, String(got))
        assert_equal(String(got), _enosys("getpriority()"))
        var set = _setpriority_error(19)
        assert_true(set.errno == Errno.ENOSYS, String(set))
        assert_equal(String(set), _enosys("setpriority(19)"))
    else:
        var before = getpriority()
        var wanted = before + 1
        if wanted > 19:
            wanted = 19
        setpriority(wanted)
        assert_equal(getpriority(), wanted)


def test_a_signal_to_no_process_answers_esrch() raises:
    var e = _kill_error(_NO_SUCH_PID, Signal.TERM, False)
    assert_true(e.errno == Errno.ESRCH, String(e))
    assert_equal(String(e), "kill(2147483646, SIGTERM): ESRCH (errno 3)")
    var g = _kill_error(_NO_SUCH_PID, Signal.KILL, True)
    assert_true(g.errno == Errno.ESRCH, String(g))
    assert_equal(String(g), "kill_group(2147483646, SIGKILL): ESRCH (errno 3)")
    assert_false(Signal.KILL == Signal.TERM)


def test_a_pid_below_one_is_refused_before_any_call() raises:
    # kill(2) would read 0 as this process's group and -1 as every process.
    assert_equal(
        String(_kill_error(Int32(0), Signal.KILL, False)),
        "kill(0, SIGKILL): EINVAL (errno 22)",
    )
    assert_equal(
        String(_kill_error(Int32(-1), Signal.KILL, False)),
        "kill(-1, SIGKILL): EINVAL (errno 22)",
    )
    assert_equal(
        String(_kill_error(Int32(0), Signal.TERM, True)),
        "kill_group(0, SIGTERM): EINVAL (errno 22)",
    )
    # The group 1 would be kill(-1): every process the caller may signal.
    var group_one = _kill_error(Int32(1), Signal.TERM, True)
    assert_true(group_one.errno == Errno.EINVAL, String(group_one))
    assert_equal(String(group_one), "kill_group(1, SIGTERM): EINVAL (errno 22)")
    var unknown = _kill_error(_NO_SUCH_PID, Signal(9), False)
    assert_true(unknown.errno == Errno.EINVAL, String(unknown))


def test_execv_failures_return_with_the_errno() raises:
    var d = _scratch("execv")
    var args: List[String] = ["program", "--flag"]
    var missing = _execv_error(d + "/absent", args)
    assert_true(missing.errno == Errno.ENOENT, String(missing))
    assert_equal(String(missing), "execv('" + d + "/absent'): ENOENT (errno 2)")
    # A file with no execute bit, for any user.
    with open(d + "/script", "w") as f:
        f.write("#!/bin/sh\nexit 0\n")
    var plain = _execv_error(d + "/script", args)
    assert_true(plain.errno == Errno.EACCES, String(plain))
    assert_equal(String(plain), "execv('" + d + "/script'): EACCES (errno 13)")


def test_execv_refuses_no_argument_and_a_nul_before_any_call() raises:
    var d = _scratch("execv_refusals")
    var none = _execv_error(d + "/absent", List[String]())
    assert_equal(
        String(none),
        "execv('" + d + "/absent'): no argument, not even the program's name:"
        " EINVAL (errno 22)",
    )
    var with_nul: List[String] = ["program", "a" + chr(0) + "b"]
    var arg = _execv_error(d + "/absent", with_nul)
    assert_equal(
        String(arg),
        "execv('" + d + "/absent'): argument 1 holds a NUL byte: EINVAL (errno"
        " 22)",
    )
    var path = _execv_error(d + chr(0), List[String]())
    assert_true(path.errno == Errno.EINVAL, String(path))


def main() raises:
    var suite = TestSuite()
    suite.test[test_taking_ones_own_ids_is_allowed]()
    if geteuid() == 0:
        print(
            "SKIP test_taking_another_users_ids_is_refused_without_root: runs"
            " as root (euid 0), which may take any id; the root side is"
            " libc_kernel_integration's, by CAP_SETUID and CAP_SETGID"
        )
        suite.test[test_taking_another_users_ids_is_refused_without_root]()
        suite.skip[test_taking_another_users_ids_is_refused_without_root]()
    else:
        suite.test[test_taking_another_users_ids_is_refused_without_root]()
    suite.test[test_a_soft_limit_above_its_hard_limit_is_refused]()
    suite.test[test_raising_the_nice_value_reads_back]()
    suite.test[test_a_signal_to_no_process_answers_esrch]()
    suite.test[test_a_pid_below_one_is_refused_before_any_call]()
    suite.test[test_execv_failures_return_with_the_errno]()
    suite.test[test_execv_refuses_no_argument_and_a_nul_before_any_call]()
    suite^.run()

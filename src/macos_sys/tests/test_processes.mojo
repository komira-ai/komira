# =============================================================================
# macos_sys/tests/test_processes.mojo -- the process table, against
# processes this test starts.
# =============================================================================
#
# On Darwin (the macOS build of the library, which runs its tests after the
# merge): a `/bin/cat` this test starts, holding its standard input open, is
# in `all_pids`; `short_info` reads its pid, the test's uid, its name and
# that it has not exited; its start time is read the same twice, in
# microseconds since the epoch; `rusage_of` reads a footprint; and a
# `/bin/sh` that opens seven more descriptors than another holds exactly
# seven more. Once it is reaped, it has no info and no start time. A pid
# below 1 has no start time and no call is made for it.
#
# On any other system the shim answers every call ENOSYS: each call is
# refused with its name and the errno, and none answers as if a process
# were gone. These tests run there as the pull request's check.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.process_calls import geteuid
from libc.sys_error import Errno
from supervisor import ChildSpec, Supervisor

from macos_sys import (
    all_pids,
    open_files_of,
    rusage_of,
    short_info,
    start_time_usec,
)


def _cat(mut sup: Supervisor) raises -> Int32:
    """Starts `/bin/cat` with a pipe for its standard input, which keeps it
    alive until the pipe is closed; answers its pid."""
    var spec = ChildSpec("/bin/cat")
    spec.set_stdin_pipe()
    var pid = sup.spawn(spec)
    assert_true(pid > 0, "cat did not start")
    return pid


def _end(mut sup: Supervisor):
    sup.close_stdin()
    _ = sup.wait_exit()
    sup.close()


def test_a_started_process_is_listed_with_its_info() raises:
    comptime if CompilationTarget.is_macos():
        var sup = Supervisor()
        var pid = _cat(sup)
        var found = False
        for p in all_pids():
            if p == pid:
                found = True
        assert_true(found, "the started cat is not in all_pids")
        var info = short_info(pid).value().copy()
        assert_equal(info.pid, pid)
        assert_equal(info.uid, geteuid())
        assert_equal(info.ruid, info.uid)
        assert_false(info.zombie)
        assert_equal(info.name, "cat")
        _end(sup)
        assert_false(Bool(short_info(pid)))
    else:
        var listing = String()
        try:
            _ = all_pids()
        except e:
            listing = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(listing, "proc_listallpids(NULL, 0): ENOSYS (errno 38)")
        var info = String()
        try:
            _ = short_info(Int32(1))
        except e:
            info = String(e)
        assert_equal(
            info, "proc_pidinfo(1, PROC_PIDT_SHORTBSDINFO): ENOSYS (errno 38)"
        )


def test_a_live_process_has_one_start_time_in_microseconds() raises:
    assert_false(Bool(start_time_usec(Int32(0))))
    assert_false(Bool(start_time_usec(Int32(-1))))
    comptime if CompilationTarget.is_macos():
        var sup = Supervisor()
        var pid = _cat(sup)
        var started = start_time_usec(pid).value()
        assert_equal(start_time_usec(pid).value(), started)
        # A time later than this test was written, in microseconds; in
        # seconds it would be a million times smaller.
        assert_true(started > UInt64(1_788_000_000_000_000), String(started))
        _end(sup)
        assert_false(Bool(start_time_usec(pid)))
    else:
        var why = String()
        try:
            _ = start_time_usec(Int32(1))
        except e:
            why = String(e)
        assert_equal(why, "proc_pidinfo(1, PROC_PIDTBSDINFO): ENOSYS (errno 38)")


def test_a_live_process_has_a_footprint() raises:
    comptime if CompilationTarget.is_macos():
        var sup = Supervisor()
        var pid = _cat(sup)
        var used = rusage_of(pid).value().copy()
        assert_true(used.footprint_bytes > 0, String(used))
        assert_true(used.resident_bytes > 0, String(used))
        _end(sup)
        assert_false(Bool(rusage_of(pid)))
    else:
        var why = String()
        try:
            _ = rusage_of(Int32(1))
        except e:
            why = String(e)
        assert_equal(why, "proc_pid_rusage(1, RUSAGE_INFO_V2): ENOSYS (errno 38)")


def _held_by_a_shell(extra: Int) raises -> UInt64:
    """Starts `/bin/sh` holding `extra` more descriptors than its standard
    ones (each `/dev/null`), and counts its descriptors once it says it holds
    them; it ends when its standard input closes."""
    var opens = String()
    for fd in range(3, 3 + extra):
        opens += " " + String(fd) + "</dev/null"
    var spec = ChildSpec.shell("exec" + opens + "; echo ready; read _")
    spec.set_stdin_pipe()
    var sup = Supervisor()
    var pid = sup.spawn(spec)
    assert_true(pid > 0, "sh did not start")
    var said = String()
    while not said.endswith("\n"):
        var chunk = sup.read_blocking(sup.stdout_fd())
        assert_false(chunk.eof or chunk.error, "sh ended before it was ready")
        said += chunk.text
    assert_equal(said, "ready\n")
    var held = open_files_of(pid).value()
    _ = sup.write_stdin("\n")
    _end(sup)
    return held


def test_a_processs_open_descriptors_are_counted_as_it_holds_them() raises:
    comptime if CompilationTarget.is_macos():
        var three = _held_by_a_shell(0)
        var ten = _held_by_a_shell(7)
        assert_true(three >= 3, String(three))
        assert_equal(ten - three, UInt64(7))
    else:
        var why = String()
        try:
            _ = open_files_of(Int32(1))
        except e:
            why = String(e)
        assert_equal(why, "proc_pidinfo(1, PROC_PIDLISTFDS): ENOSYS (errno 38)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

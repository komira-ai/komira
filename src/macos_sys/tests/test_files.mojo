# =============================================================================
# macos_sys/tests/test_files.mojo -- F_BARRIERFSYNC, the user flags and
# ACLs, against files this test makes.
# =============================================================================
#
# On Darwin:
#   - a file this test wrote syncs with F_BARRIERFSYNC, the sync the call
#     says it made; the kernel refuses the sync of a pipe's open descriptor
#     (EBADF: it syncs files only), and a descriptor that is not open is
#     EBADF too;
#   - a new file has neither flag; IMMUTABLE set by name refuses its removal
#     (EPERM) and cleared again allows it; APPEND set through a descriptor is
#     read back by name and cleared through it, IMMUTABLE set in the same
#     call too; a change that changes nothing succeeds;
#   - the flags of a link are its own: IMMUTABLE set on a link leaves the
#     file it leads to without it;
#   - a file given an ACL (by `/bin/chmod +a`) has one, and after
#     `remove_acl_at` has none; removing the ACL of a name that is not there
#     is done.
#
# On any other system each call is refused ENOSYS by name. A name holding a
# NUL byte is refused before the call on every system.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import OpenFlags, at_cwd, mkdirat, openat, symlinkat, unlinkat
from libc.fd_write_all import write_all_fd
from libc.owned_fd import OwnedFd
from libc.pipe import make_pipe
from libc.sys_error import Errno
from runtime_paths import test_tmpdir
from supervisor import ChildSpec, Supervisor

from macos_sys import (
    FileFlags,
    SyncKind,
    barrier_fsync,
    change_fd_flags,
    change_flags_at,
    flags_at,
    has_acl,
    remove_acl_at,
)


def _dir(name: String) raises -> OwnedFd:
    """A new folder `name` of the test's scratch folder, opened."""
    var path = test_tmpdir() + "/" + name
    _ = mkdirat(at_cwd(), path, 0o700)
    return openat(at_cwd(), path, OpenFlags.DIRECTORY)


def _file(dir: OwnedFd, name: String, text: String) raises -> OwnedFd:
    """A new file `name` of `dir` holding `text`, opened to write."""
    var fd = openat(
        dir.raw(),
        name,
        OpenFlags.WRITE_ONLY | OpenFlags.CREATE | OpenFlags.EXCLUSIVE,
    )
    _ = write_all_fd(fd.raw(), text.as_bytes(), "write " + name)
    return fd^


def _enosys(why: String, call: String) raises:
    assert_equal(why, call + ": ENOSYS (errno 38)")


def test_a_written_file_syncs_with_a_barrier() raises:
    var dir = _dir("barrier")
    var fd = _file(dir, "f", "data")
    comptime if CompilationTarget.is_macos():
        assert_true(barrier_fsync(fd.raw()) == SyncKind.BARRIER)
        var pipe = make_pipe()
        var end = pipe.write_end.raw()
        # The pipe's end is open, so only the kernel's sync refuses it: it
        # syncs files only (EBADF for any other descriptor).
        var piped = String()
        try:
            _ = barrier_fsync(end)
        except e:
            piped = String(e)
            assert_true(e.errno == Errno.EBADF)
        var call = "fcntl(fd " + String(end) + ", F_BARRIERFSYNC)"
        assert_equal(piped, call + ": EBADF (errno 9)")
        _ = pipe^
        var bad = String()
        try:
            _ = barrier_fsync(Int32(-1))
        except e:
            bad = String(e)
            assert_true(e.errno == Errno.EBADF)
        assert_equal(bad, "fcntl(fd -1, F_BARRIERFSYNC): EBADF (errno 9)")
    else:
        var why = String()
        try:
            _ = barrier_fsync(fd.raw())
        except e:
            why = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        _enosys(why, "fcntl(fd " + String(fd.raw()) + ", F_BARRIERFSYNC)")
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = fd^
    _ = dir^


def _removed(dir: OwnedFd, name: String) -> String:
    """`""` when `name` was removed, else the refusal's text."""
    try:
        unlinkat(dir.raw(), name, False)
    except e:
        return String(e)
    return String()


def test_immutable_set_by_name_refuses_removal_until_cleared() raises:
    var dir = _dir("by_name")
    _ = _file(dir, "f", "x")
    var nul = String()
    try:
        _ = flags_at(dir.raw(), "f\x00g")
    except e:
        nul = String(e)
    assert_equal(
        nul, "fstatat(fd " + String(dir.raw()) + ", 'f\x00g'): the name holds a NUL byte"
    )
    comptime if CompilationTarget.is_macos():
        assert_true(flags_at(dir.raw(), "f") == FileFlags.NONE)
        change_flags_at(dir.raw(), "f", FileFlags.IMMUTABLE, FileFlags.NONE)
        assert_true(flags_at(dir.raw(), "f") == FileFlags.IMMUTABLE)
        var refused = _removed(dir, "f")
        assert_true(refused.endswith("EPERM (errno 1)"), refused)
        change_flags_at(dir.raw(), "f", FileFlags.NONE, FileFlags.IMMUTABLE)
        assert_true(flags_at(dir.raw(), "f") == FileFlags.NONE)
        assert_equal(_removed(dir, "f"), "")
    else:
        var read = String()
        try:
            _ = flags_at(dir.raw(), "f")
        except e:
            read = String(e)
        _enosys(read, "fstatat(fd " + String(dir.raw()) + ", 'f')")
        var changed = String()
        try:
            change_flags_at(dir.raw(), "f", FileFlags.IMMUTABLE, FileFlags.NONE)
        except e:
            changed = String(e)
        _enosys(changed, "setattrlistat(fd " + String(dir.raw()) + ", 'f') flags")
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = dir^


def test_flags_change_through_a_descriptor_and_keep_the_others() raises:
    var dir = _dir("by_fd")
    var fd = _file(dir, "f", "x")
    comptime if CompilationTarget.is_macos():
        change_fd_flags(fd.raw(), FileFlags.APPEND, FileFlags.NONE)
        assert_true(flags_at(dir.raw(), "f") == FileFlags.APPEND)
        change_fd_flags(fd.raw(), FileFlags.IMMUTABLE, FileFlags.NONE)
        assert_true(
            flags_at(dir.raw(), "f") == FileFlags.IMMUTABLE | FileFlags.APPEND
        )
        # Nothing to change: no call, no error.
        change_fd_flags(fd.raw(), FileFlags.APPEND, FileFlags.NONE)
        change_fd_flags(
            fd.raw(), FileFlags.NONE, FileFlags.IMMUTABLE | FileFlags.APPEND
        )
        assert_true(flags_at(dir.raw(), "f") == FileFlags.NONE)
        assert_equal(_removed(dir, "f"), "")
    else:
        var why = String()
        try:
            change_fd_flags(fd.raw(), FileFlags.APPEND, FileFlags.NONE)
        except e:
            why = String(e)
        _enosys(why, "fchflags(fd " + String(fd.raw()) + ")")
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = fd^
    _ = dir^


def test_the_flags_of_a_link_are_its_own() raises:
    var dir = _dir("link")
    comptime if CompilationTarget.is_macos():
        _ = _file(dir, "target", "x")
        symlinkat("target", dir.raw(), "l")
        change_flags_at(dir.raw(), "l", FileFlags.IMMUTABLE, FileFlags.NONE)
        assert_true(flags_at(dir.raw(), "l") == FileFlags.IMMUTABLE)
        assert_true(flags_at(dir.raw(), "target") == FileFlags.NONE)
        change_flags_at(dir.raw(), "l", FileFlags.NONE, FileFlags.IMMUTABLE)
        assert_equal(_removed(dir, "l"), "")
    else:
        # The link case needs the calls; the refusal of each is held by the
        # other tests of this file.
        var why = String()
        try:
            change_flags_at(dir.raw(), "l", FileFlags.IMMUTABLE, FileFlags.NONE)
        except e:
            why = String(e)
        _enosys(why, "setattrlistat(fd " + String(dir.raw()) + ", 'l') flags")
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = dir^


def _chmod_acl(path: String) raises:
    var spec = ChildSpec("/bin/chmod")
    spec.with_arg("+a")
    spec.with_arg("everyone deny delete")
    spec.with_arg(path)
    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0, "chmod did not start")
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    assert_equal(Int(info.exit_code), 0, err)


def test_an_acl_is_seen_and_removed() raises:
    var dir = _dir("acl")
    var fd = _file(dir, "f", "x")
    comptime if CompilationTarget.is_macos():
        assert_false(has_acl(fd.raw()))
        _chmod_acl(test_tmpdir() + "/acl/f")
        assert_true(has_acl(fd.raw()))
        remove_acl_at(dir.raw(), "f")
        assert_false(has_acl(fd.raw()))
        remove_acl_at(dir.raw(), "missing")
    else:
        var seen = String()
        try:
            _ = has_acl(fd.raw())
        except e:
            seen = String(e)
        _enosys(seen, "acl_get_fd_np(fd " + String(fd.raw()) + ")")
        var removed = String()
        try:
            remove_acl_at(dir.raw(), "f")
        except e:
            removed = String(e)
        _enosys(removed, "acl_set_link_np(fd " + String(dir.raw()) + ", 'f')")
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = fd^
    _ = dir^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

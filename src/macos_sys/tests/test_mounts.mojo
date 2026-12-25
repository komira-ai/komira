# =============================================================================
# macos_sys/tests/test_mounts.mojo -- the mount table and unmount, against
# the host and a folder this test makes.
# =============================================================================
#
# On Darwin: `/` is among the mount points and every mount point is an
# absolute path; an unmount of a path that is not there is ENOENT, and of
# a folder no filesystem is mounted at (one this test made) EINVAL, the
# folder left as it was; through a link to that folder it is ELOOP, as
# MNT_NOFOLLOW asks (a call that followed the link would answer EINVAL).
# Nothing is mounted or unmounted.
#
# On any other system each call is refused ENOSYS by name. A path holding a
# NUL byte is refused before the call on every system.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.at_calls import at_cwd, fstatat, mkdirat, symlinkat
from libc.sys_error import Errno
from runtime_paths import test_tmpdir

from macos_sys import mounted, unmount_forced


def test_the_root_is_mounted_and_every_mount_point_is_absolute() raises:
    comptime if CompilationTarget.is_macos():
        var points = mounted()
        var root = False
        for p in points:
            assert_true(p.startswith("/"), p)
            if p == "/":
                root = True
        assert_true(root, "/ is not in the mount table")
    else:
        var why = String()
        try:
            _ = mounted()
        except e:
            why = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(why, "getfsstat(NULL, 0, MNT_NOWAIT): ENOSYS (errno 38)")


def test_an_unmount_where_nothing_is_mounted_is_refused() raises:
    var nul = String()
    try:
        unmount_forced("/Volumes/a\x00b")
    except e:
        nul = String(e)
    assert_equal(nul, "unmount: the path holds a NUL byte")
    var folder = test_tmpdir() + "/not_a_mount"
    _ = mkdirat(at_cwd(), folder, 0o700)
    comptime if CompilationTarget.is_macos():
        var missing = String()
        try:
            unmount_forced(folder + "/missing")
        except e:
            missing = String(e)
            assert_true(e.errno == Errno.ENOENT)
        assert_equal(
            missing,
            "unmount('" + folder + "/missing', MNT_FORCE | MNT_NOFOLLOW): ENOENT"
            " (errno 2)",
        )
        var plain = String()
        try:
            unmount_forced(folder)
        except e:
            plain = String(e)
            assert_true(e.errno == Errno.EINVAL)
        assert_equal(
            plain,
            "unmount('" + folder + "', MNT_FORCE | MNT_NOFOLLOW): EINVAL"
            " (errno 22)",
        )
        var link = folder + "_link"
        symlinkat(folder, at_cwd(), link)
        var linked = String()
        try:
            unmount_forced(link)
        except e:
            linked = String(e)
            assert_true(e.errno == Errno.ELOOP)
        assert_equal(
            linked,
            "unmount('" + link + "', MNT_FORCE | MNT_NOFOLLOW): ELOOP"
            " (errno 62)",
        )
    else:
        var why = String()
        try:
            unmount_forced(folder)
        except e:
            why = String(e)
        assert_equal(
            why,
            "unmount('" + folder + "', MNT_FORCE | MNT_NOFOLLOW): ENOSYS"
            " (errno 38)",
        )
    assert_true(Bool(fstatat(at_cwd(), folder)), "the folder is gone")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

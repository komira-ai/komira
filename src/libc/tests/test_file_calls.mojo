# =============================================================================
# test_file_calls.mojo: fstat, fchown, fchmod, statfs and fstatfs
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): `fstat` reports
# the file a descriptor holds, its owner being this process's user; `fchmod`
# sets the bits whatever the umask; `fchown` to the file's own ids is allowed;
# `statfs` of a path and `fstatfs` of a descriptor on it name the same file
# system, and a tmpfs is reported as one exactly when its type number is the
# tmpfs magic. A descriptor that is not open answers EBADF and a missing path
# ENOENT, by exact text.
#
# Giving a file to another user is refused unless the caller is privileged:
# under root that case is skipped with the reason printed, and
# libc_kernel_integration checks it against CAP_CHOWN.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import OpenFlags, at_cwd, openat
from libc.file_calls import FsType, fchmod, fchown, fstat, fstatfs, statfs
from libc.path_calls import FileKind, lstat
from libc.posix import _read_env
from libc.process_calls import geteuid
from libc.sys_error import Errno, SysError


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/file_calls_" + tag
    mkdir(d)
    return d


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _fstat_error(fd: Int32) -> SysError:
    try:
        _ = fstat(fd)
    except e:
        return e.copy()
    return _no_error()


def _fchown_error(fd: Int32, uid: UInt32, gid: UInt32) -> SysError:
    try:
        fchown(fd, uid, gid)
    except e:
        return e.copy()
    return _no_error()


def _fchmod_error(fd: Int32, mode: Int) -> SysError:
    try:
        fchmod(fd, mode)
    except e:
        return e.copy()
    return _no_error()


def _statfs_error(path: String) -> SysError:
    try:
        _ = statfs(path)
    except e:
        return e.copy()
    return _no_error()


def _fstatfs_error(fd: Int32) -> SysError:
    try:
        _ = fstatfs(fd)
    except e:
        return e.copy()
    return _no_error()


def test_fstat_reports_the_file_the_descriptor_holds() raises:
    var d = _scratch("fstat")
    _write(d + "/f", "twelve bytes")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    var st = fstat(fd.raw())
    assert_true(st.kind == FileKind.REGULAR)
    assert_equal(st.size, 12)
    assert_equal(Int(st.uid), Int(geteuid()))
    # The same facts lstat gives of its path.
    assert_true(st == lstat(d + "/f").value())
    _ = fd^


def test_fchmod_sets_the_bits_whatever_the_umask() raises:
    var d = _scratch("fchmod")
    _write(d + "/f", "x")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    fchmod(fd.raw(), 0o777)
    assert_equal(fstat(fd.raw()).mode, 0o777)
    fchmod(fd.raw(), 0o600)
    assert_equal(fstat(fd.raw()).mode, 0o600)
    _ = fd^


def test_fchown_to_its_own_ids_is_allowed() raises:
    var d = _scratch("fchown")
    _write(d + "/f", "x")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    var st = fstat(fd.raw())
    fchown(fd.raw(), st.uid, st.gid)
    var after = fstat(fd.raw())
    assert_equal(Int(after.uid), Int(st.uid))
    assert_equal(Int(after.gid), Int(st.gid))
    _ = fd^


def test_fchown_to_another_user_is_refused_without_root() raises:
    var d = _scratch("fchown_other")
    _write(d + "/f", "x")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    var st = fstat(fd.raw())
    var e = _fchown_error(fd.raw(), UInt32(0), st.gid)
    assert_true(e.errno == Errno.EPERM, String(e))
    assert_equal(
        String(e),
        "fchown(fd " + String(Int(fd.raw())) + ", uid 0, gid "
        + String(Int(st.gid)) + "): EPERM (errno 1)",
    )
    _ = fd^


def test_a_descriptor_that_is_not_open_answers_ebadf() raises:
    assert_equal(String(_fstat_error(Int32(-1))), "fstat(fd -1): EBADF (errno 9)")
    assert_equal(
        String(_fchown_error(Int32(-1), UInt32(1), UInt32(2))),
        "fchown(fd -1, uid 1, gid 2): EBADF (errno 9)",
    )
    assert_equal(
        String(_fchmod_error(Int32(-1), 0o640)),
        "fchmod(fd -1, mode 0o640): EBADF (errno 9)",
    )
    var e = _fstatfs_error(Int32(-1))
    assert_true(e.errno == Errno.EBADF, String(e))
    assert_equal(String(e), "fstatfs(fd -1): EBADF (errno 9)")


def test_statfs_and_fstatfs_name_one_file_system() raises:
    var d = _scratch("statfs")
    var by_path = statfs(d)
    var fd = openat(at_cwd(), d, OpenFlags.DIRECTORY)
    var by_fd = fstatfs(fd.raw())
    _ = fd^
    assert_true(by_path == by_fd)
    assert_true(by_path.magic != 0, "every file system has a type number")
    # Linux's TMPFS_MAGIC.
    assert_equal(by_path.tmpfs, by_path.magic == 0x01021994)
    assert_false(FsType(1, False) == FsType(1, True))
    assert_false(FsType(1, False) == FsType(2, False))


def test_statfs_of_a_missing_path_or_a_nul_is_refused() raises:
    var d = _scratch("statfs_missing")
    var missing = _statfs_error(d + "/absent")
    assert_true(missing.errno == Errno.ENOENT, String(missing))
    assert_equal(String(missing), "statfs('" + d + "/absent'): ENOENT (errno 2)")
    var nul = _statfs_error(d + chr(0))
    assert_equal(
        String(nul), "statfs: the path holds a NUL byte: EINVAL (errno 22)"
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_fstat_reports_the_file_the_descriptor_holds]()
    suite.test[test_fchmod_sets_the_bits_whatever_the_umask]()
    suite.test[test_fchown_to_its_own_ids_is_allowed]()
    if geteuid() == 0:
        print(
            "SKIP test_fchown_to_another_user_is_refused_without_root: runs as"
            " root (euid 0), which may give a file away; the root side is"
            " libc_kernel_integration's, by CAP_CHOWN"
        )
        suite.test[test_fchown_to_another_user_is_refused_without_root]()
        suite.skip[test_fchown_to_another_user_is_refused_without_root]()
    else:
        suite.test[test_fchown_to_another_user_is_refused_without_root]()
    suite.test[test_a_descriptor_that_is_not_open_answers_ebadf]()
    suite.test[test_statfs_and_fstatfs_name_one_file_system]()
    suite.test[test_statfs_of_a_missing_path_or_a_nul_is_refused]()
    suite^.run()

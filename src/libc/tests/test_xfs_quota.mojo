# =============================================================================
# test_xfs_quota.mojo: the refusals of the XFS project-quota calls
# =============================================================================
#
# The project-attribute ioctls on a pipe answer ENOTTY (a pipe has no such
# attributes); the quotactl calls on a scratch file and on a missing path are
# refused, and a device path holding a NUL byte is refused before any call
# (EINVAL). Each by exact text.
#
# Which errno quotactl gives depends on the sandbox: the kernel answers
# ENOTBLK for a file that is no block device and ENOENT for a missing path,
# but a seccomp filter that withholds quotactl from a process without
# CAP_SYS_ADMIN answers EPERM first. These tests accept either and check the
# text for the one they got; the integration target pins each side by the
# capability the process holds.
#
# The project-attribute ioctls and quotactl are Linux's: on macOS each call
# answers ENOSYS, and these tests check that text instead. A NUL byte in a
# device path is refused before any call, on both.
# =============================================================================

from std.ffi import ErrNo
from std.os import mkdir
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import _errno_text
from libc.pipe import make_pipe
from libc.posix import _read_env
from libc.sys_error import Errno, SysError
from libc.xfs_quota import (
    FsxAttr,
    ProjectQuota,
    ProjectQuotaState,
    fs_get_xattr,
    fs_set_xattr,
    xfs_get_quota,
    xfs_quota_state,
    xfs_set_limits,
)


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/quota_" + tag
    mkdir(d)
    return d


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _enosys_text() -> String:
    """`ENOSYS (errno <this platform's ENOSYS>)`."""
    return _errno_text(Int32(Int(ErrNo.ENOSYS.value)))


def _get_xattr_error(fd: Int32) -> SysError:
    try:
        _ = fs_get_xattr(fd)
    except e:
        return e.copy()
    return _no_error()


def _set_xattr_error(fd: Int32, attr: FsxAttr) -> SysError:
    try:
        fs_set_xattr(fd, attr)
    except e:
        return e.copy()
    return _no_error()


def _state_error(device: String) -> SysError:
    try:
        _ = xfs_quota_state(device)
    except e:
        return e.copy()
    return _no_error()


def _get_quota_error(device: String, project: UInt32) -> SysError:
    try:
        _ = xfs_get_quota(device, project)
    except e:
        return e.copy()
    return _no_error()


def _set_limits_error(device: String, project: UInt32) -> SysError:
    try:
        xfs_set_limits(device, project, UInt64(2048), UInt64(100))
    except e:
        return e.copy()
    return _no_error()


def test_project_attributes_of_a_pipe_answer_enotty() raises:
    var p = make_pipe()
    var fd = p.read_end.raw()
    comptime if CompilationTarget.is_macos():
        var on_mac = _get_xattr_error(fd)
        assert_true(on_mac.errno == Errno.ENOSYS, String(on_mac))
        assert_equal(
            String(on_mac),
            "fs_get_xattr(fd " + String(Int(fd)) + "): " + _enosys_text(),
        )
        assert_equal(
            String(_set_xattr_error(fd, FsxAttr(7, True))),
            "fs_set_xattr(fd " + String(Int(fd)) + ", project 7, inherit True): "
            + _enosys_text(),
        )
        _ = p^
    else:
        var got = _get_xattr_error(fd)
        assert_true(got.errno == Errno.ENOTTY, String(got))
        assert_equal(
            String(got), "fs_get_xattr(fd " + String(Int(fd)) + "): ENOTTY (errno 25)"
        )
        var set = _set_xattr_error(fd, FsxAttr(7, True))
        assert_equal(
            String(set),
            "fs_set_xattr(fd " + String(Int(fd)) + ", project 7, inherit True):"
            " ENOTTY (errno 25)",
        )
        _ = p^
        var closed = _set_xattr_error(Int32(-1), FsxAttr(0, False))
        assert_true(closed.errno == Errno.EBADF, String(closed))


def _kernel_answer(got: SysError, kernel: Errno, kernel_text: String) raises -> String:
    """The errno text of a quotactl refusal: the kernel's own answer, or EPERM
    where a seccomp filter withholds quotactl; on macOS, which has no
    quotactl of XFS, ENOSYS."""
    comptime if CompilationTarget.is_macos():
        assert_true(got.errno == Errno.ENOSYS, String(got))
        return _enosys_text()
    else:
        if got.errno == Errno.EPERM:
            return "EPERM (errno 1)"
        assert_true(got.errno == kernel, String(got))
        return kernel_text


def test_quotactl_of_a_file_that_is_no_device_is_refused() raises:
    var d = _scratch("enotblk")
    var file = d + "/plain"
    with open(file, "w") as f:
        f.write("not a block device")
    var state = _state_error(file)
    var text = _kernel_answer(state, Errno.ENOTBLK, "ENOTBLK (errno 15)")
    assert_equal(String(state), "xfs_quota_state('" + file + "'): " + text)
    assert_equal(
        String(_get_quota_error(file, UInt32(7))),
        "xfs_get_quota('" + file + "', project 7): " + text,
    )
    assert_equal(
        String(_set_limits_error(file, UInt32(7))),
        "xfs_set_limits('" + file + "', project 7, blocks 2048, inodes 100): "
        + text,
    )


def test_quotactl_of_a_missing_device_or_a_nul_is_refused() raises:
    var d = _scratch("missing")
    var absent = d + "/absent"
    var state = _state_error(absent)
    var text = _kernel_answer(state, Errno.ENOENT, "ENOENT (errno 2)")
    assert_equal(String(state), "xfs_quota_state('" + absent + "'): " + text)
    var nul = d + chr(0)
    assert_equal(
        String(_state_error(nul)),
        "xfs_quota_state: the device holds a NUL byte: EINVAL (errno 22)",
    )
    assert_equal(
        String(_get_quota_error(nul, UInt32(1))),
        "xfs_get_quota: the device holds a NUL byte: EINVAL (errno 22)",
    )
    assert_equal(
        String(_set_limits_error(nul, UInt32(1))),
        "xfs_set_limits: the device holds a NUL byte: EINVAL (errno 22)",
    )


def test_quota_values_compare_by_value() raises:
    assert_true(FsxAttr(7, True) == FsxAttr(7, True))
    assert_false(FsxAttr(7, True) == FsxAttr(7, False))
    assert_false(FsxAttr(7, True) == FsxAttr(8, True))
    assert_false(ProjectQuotaState(True, True) == ProjectQuotaState(True, False))
    assert_false(ProjectQuotaState(True, True) == ProjectQuotaState(False, True))
    var q = ProjectQuota(1, 2, 3, 4)
    assert_true(q == ProjectQuota(1, 2, 3, 4))
    assert_false(q == ProjectQuota(9, 2, 3, 4))
    assert_false(q == ProjectQuota(1, 9, 3, 4))
    assert_false(q == ProjectQuota(1, 2, 9, 4))
    assert_false(q == ProjectQuota(1, 2, 3, 9))


def main() raises:
    var suite = TestSuite()
    suite.test[test_project_attributes_of_a_pipe_answer_enotty]()
    suite.test[test_quotactl_of_a_file_that_is_no_device_is_refused]()
    suite.test[test_quotactl_of_a_missing_device_or_a_nul_is_refused]()
    suite.test[test_quota_values_compare_by_value]()
    suite^.run()

# =============================================================================
# test_xfs_quota_and_passwd.mojo: the quota calls' refusals; a passwd record
# =============================================================================
#
# The project-attribute ioctls on a pipe answer ENOTTY (a pipe has no such
# attributes); the quotactl calls on a scratch file answer ENOTBLK (it is no
# block device), on a missing path ENOENT, and a device path holding a NUL
# byte is refused before any call (EINVAL). Each by exact text.
#
# The account database is not read here (a unit test touches no host
# account): what the C side writes back is turned into a record, `None` when
# there is none, a refusal when the name is not UTF-8, and a name holding a
# NUL byte is refused before any lookup. libc_kernel_integration reads the
# real database.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.passwd import UserRecord, _record, getpwnam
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


def test_quotactl_of_a_file_that_is_no_device_answers_enotblk() raises:
    var d = _scratch("enotblk")
    var file = d + "/plain"
    with open(file, "w") as f:
        f.write("not a block device")
    var state = _state_error(file)
    assert_true(state.errno == Errno.ENOTBLK, String(state))
    assert_equal(String(state), "xfs_quota_state('" + file + "'): ENOTBLK (errno 15)")
    assert_equal(
        String(_get_quota_error(file, UInt32(7))),
        "xfs_get_quota('" + file + "', project 7): ENOTBLK (errno 15)",
    )
    assert_equal(
        String(_set_limits_error(file, UInt32(7))),
        "xfs_set_limits('" + file + "', project 7, blocks 2048, inodes 100):"
        " ENOTBLK (errno 15)",
    )


def test_quotactl_of_a_missing_device_or_a_nul_is_refused() raises:
    var d = _scratch("missing")
    var state = _state_error(d + "/absent")
    assert_true(state.errno == Errno.ENOENT, String(state))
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


def _name_bytes(text: String) -> List[UInt8]:
    var out = List[UInt8](length=256, fill=UInt8(0))
    var i = 0
    for b in text.as_bytes():
        out[i] = b
        i += 1
    return out^


def test_a_passwd_record_is_read_from_what_the_lookup_wrote() raises:
    var none: List[Int64] = [0, 0, 0, 0]
    assert_false(Bool(_record("getpwnam('x')", _name_bytes(""), none)))
    var found: List[Int64] = [1, 1000, 100, 5]
    var record = _record("getpwnam('alice')", _name_bytes("alice"), found)
    assert_true(record.value() == UserRecord("alice", 1000, 100))
    assert_false(UserRecord("alice", 1000, 100) == UserRecord("alice", 1001, 100))
    assert_false(UserRecord("alice", 1000, 100) == UserRecord("alice", 1000, 101))
    assert_false(UserRecord("alice", 1000, 100) == UserRecord("bob", 1000, 100))


def test_a_passwd_name_that_is_not_utf8_is_refused() raises:
    var bytes = List[UInt8](length=256, fill=UInt8(0))
    bytes[0] = 0xFF
    var facts: List[Int64] = [1, 1000, 100, 1]
    var message = String("no error")
    try:
        _ = _record("getpwuid(1000)", bytes, facts)
    except e:
        message = String(e)
    assert_equal(
        message, "getpwuid(1000): the user's name is not UTF-8: EINVAL (errno 22)"
    )


def test_a_passwd_name_holding_a_nul_is_refused_before_any_lookup() raises:
    var message = String("no error")
    try:
        _ = getpwnam("ro" + chr(0) + "ot")
    except e:
        message = String(e)
    assert_equal(
        message,
        "getpwnam('ro" + chr(0) + "ot'): the name holds a NUL byte: EINVAL"
        " (errno 22)",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_project_attributes_of_a_pipe_answer_enotty]()
    suite.test[test_quotactl_of_a_file_that_is_no_device_answers_enotblk]()
    suite.test[test_quotactl_of_a_missing_device_or_a_nul_is_refused]()
    suite.test[test_quota_values_compare_by_value]()
    suite.test[test_a_passwd_record_is_read_from_what_the_lookup_wrote]()
    suite.test[test_a_passwd_name_that_is_not_utf8_is_refused]()
    suite.test[test_a_passwd_name_holding_a_nul_is_refused_before_any_lookup]()
    suite^.run()

# =============================================================================
# test_kernel_integration.mojo: libc's calls against the host they run on
# =============================================================================
#
# The cases a unit test may not run: they read /proc, and their answer
# depends on the capabilities the process holds. Each case that needs a
# capability reads it from /proc/self/status (`CapEff`) and runs on one side
# of it: with the capability the call does what it says;
# without it the call is refused (EPERM). The side that cannot run is skipped
# with the reason printed, never passed in silence. Nothing here attaches a
# mount or changes the host: a cloned mount tree stays detached and goes with
# its descriptor, and the namespaces joined are the process's own. A limit
# changed is put back, except where the process may not: without
# CAP_SYS_RESOURCE the lowered hard limit of open files cannot be raised
# back, so that case leaves this test process's hard limit one lower.
#
# - CAP_SYS_ADMIN: `setns` into this process's own network namespace and
#   `bind_in_netns` there, two listeners on ports the kernel picks and
#   EADDRINUSE for a port taken; `open_tree_clone` of a scratch directory and
#   `mount_setattr` read-only, after which a file cannot be made in the
#   clone (EROFS); `quotactl` of a scratch file answering ENOTBLK and of a
#   missing path ENOENT, as a seccomp filter may withhold the call without
#   it; `unshare` of the mount namespace, after which the thread's
#   /proc/thread-self/ns/mnt names another namespace.
# - CAP_SYS_RESOURCE: a lowered hard limit of open files raised back.
# - CAP_SETGID and CAP_CHOWN: the supplementary groups set to two and then to
#   none, each read back from /proc/thread-self/status; the group id taken
#   and given back; and a scratch file given to another user.
# - No capability: the soft limit of open files lowered and restored, read
#   back from /proc/self/limits.
# - XFS: the project attributes of a scratch directory read and written back
#   when $TEST_TMPDIR is on XFS.
#
# A named integration target (//src/libc:libc_kernel_integration), run by
# `buck2 test` on a Linux worker; not one of the library's welded tests.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import OpenFlags, at_cwd, openat
from libc.file_calls import fchown, fstat, statfs
from libc.mount_calls import MountAttrs, mount_setattr, move_mount, open_tree_clone
from libc.namespaces import Namespace, bind_in_netns, setns, unshare
from libc.owned_fd import OwnedFd
from libc.path_calls import FileKind, readlink
from libc.posix import _read_env
from libc.process_calls import (
    Resource,
    getegid,
    geteuid,
    setgid,
    setgroups,
    setrlimit,
    setuid,
)
from libc.sys_error import Errno, SysError
from libc.xfs_quota import fs_get_xattr, fs_set_xattr, xfs_quota_state

# The capability bits of CapEff (<linux/capability.h>).
comptime _CAP_CHOWN = 0
comptime _CAP_SETGID = 6
comptime _CAP_SETUID = 7
comptime _CAP_SYS_ADMIN = 21
comptime _CAP_SYS_RESOURCE = 24

# XFS_SUPER_MAGIC of statfs(2).
comptime _XFS_MAGIC = 0x58465342

# The user and group the cases give a file or a group id to: `nobody`'s ids.
comptime _OTHER_ID = UInt32(65534)


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/kernel_" + tag
    mkdir(d)
    return d


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _line_after(text: String, label: String) raises -> List[UInt8]:
    """The bytes of the line of `text` that starts with `label`, after it."""
    var bytes = text.as_bytes()
    var at = text.find(label).or_else(-1)
    if at < 0:
        raise Error("no line starts with " + label)
    var out = List[UInt8]()
    var i = at + label.byte_length()
    while i < len(bytes) and bytes[i] != 10:
        out.append(bytes[i])
        i += 1
    return out^


def _cap_eff() raises -> UInt64:
    """The effective capabilities of this process (CapEff of
    /proc/self/status)."""
    var value = UInt64(0)
    for b in _line_after(_read("/proc/self/status"), "CapEff:"):
        var c = Int(b)
        if c == 9 or c == 32:
            continue
        var digit: Int
        if c >= 48 and c <= 57:
            digit = c - 48
        elif c >= 97 and c <= 102:
            digit = c - 87
        else:
            raise Error("CapEff is not hexadecimal")
        value = value * 16 + UInt64(digit)
    return value


def _has(cap: Int) raises -> Bool:
    return (_cap_eff() >> UInt64(cap)) & 1 == 1


def _open_files_limits() raises -> List[UInt64]:
    """The soft and hard limit of open files (RLIMIT_NOFILE), from
    /proc/self/limits."""
    var out = List[UInt64]()
    var number = UInt64(0)
    var in_number = False
    for b in _line_after(_read("/proc/self/limits"), "Max open files"):
        var c = Int(b)
        if c >= 48 and c <= 57:
            number = number * 10 + UInt64(c - 48)
            in_number = True
        elif in_number:
            out.append(number)
            number = 0
            in_number = False
    if in_number:
        out.append(number)
    if len(out) < 2:
        raise Error("Max open files has no soft and hard number")
    return out^


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _own_netns() raises -> OwnedFd:
    return openat(at_cwd(), "/proc/self/ns/net", OpenFlags.READ_ONLY)


def _skip_line(name: String, reason: String):
    print("SKIP " + name + ": " + reason)


def test_bind_in_netns_makes_listeners_with_cap_sys_admin() raises:
    var ns = _own_netns()
    setns(ns.raw(), Namespace.NET)
    var ports: List[UInt16] = [0, 0]
    var made = bind_in_netns(ns.raw(), Span(ports))
    assert_equal(len(made), 2)
    assert_true(made.port(0) > 0 and made.port(1) > 0, "the kernel picked")
    assert_true(made.port(0) != made.port(1))
    var first = made.take(0)
    assert_true(first.is_valid())
    assert_true(fstat(first.raw()).kind == FileKind.OTHER, "a socket")
    # The port the first listener holds is taken.
    var taken: List[UInt16] = [made.port(0)]
    var message = String("no error")
    try:
        var again = bind_in_netns(ns.raw(), Span(taken))
        _ = again^
    except e:
        message = String(e)
    assert_equal(
        message,
        "bind_in_netns(fd " + String(Int(ns.raw())) + "): bind of port "
        + String(Int(made.port(0))) + ": EADDRINUSE (errno 98)",
    )
    _ = first^
    _ = made^
    _ = ns^


def test_setns_and_bind_in_netns_are_refused_without_cap_sys_admin() raises:
    var ns = _own_netns()
    var setns_error = _no_error()
    try:
        setns(ns.raw(), Namespace.NET)
    except e:
        setns_error = e.copy()
    assert_true(setns_error.errno == Errno.EPERM, String(setns_error))
    var ports: List[UInt16] = [0]
    var message = String("no error")
    try:
        var made = bind_in_netns(ns.raw(), Span(ports))
        _ = made^
    except e:
        message = String(e)
    assert_equal(
        message,
        "bind_in_netns(fd " + String(Int(ns.raw())) + "): setns: EPERM (errno 1)",
    )
    _ = ns^


def test_a_cloned_tree_made_read_only_refuses_a_new_file() raises:
    var d = _scratch("clone")
    var dir = openat(at_cwd(), d, OpenFlags.DIRECTORY | OpenFlags.PATH)
    var tree = open_tree_clone(dir.raw())
    mount_setattr(tree.raw(), MountAttrs(True, True))
    var message = String("no error")
    try:
        var made = openat(
            tree.raw(), "new", OpenFlags.CREATE | OpenFlags.WRITE_ONLY
        )
        _ = made^
    except e:
        message = String(e)
    assert_equal(
        message,
        "openat(fd " + String(Int(tree.raw())) + ", 'new'): EROFS (errno 30)",
    )
    _ = tree^
    _ = dir^


def test_the_mount_calls_are_refused_without_cap_sys_admin() raises:
    var d = _scratch("mount_eperm")
    var dir = openat(at_cwd(), d, OpenFlags.DIRECTORY | OpenFlags.PATH)
    var errors = List[SysError]()
    try:
        var tree = open_tree_clone(dir.raw())
        _ = tree^
    except e:
        errors.append(e.copy())
    try:
        mount_setattr(dir.raw(), MountAttrs(True, False))
    except e:
        errors.append(e.copy())
    try:
        move_mount(dir.raw(), d)
    except e:
        errors.append(e.copy())
    try:
        unshare(Namespace.MOUNT)
    except e:
        errors.append(e.copy())
    _ = dir^
    assert_equal(len(errors), 4, "every call was refused")
    for i in range(len(errors)):
        assert_true(errors[i].errno == Errno.EPERM, String(errors[i]))


def _mount_namespace() raises -> String:
    """The calling thread's mount namespace (`mnt:[<inode>]`)."""
    return readlink("/proc/thread-self/ns/mnt")


def test_unshare_gives_a_mount_namespace_with_cap_sys_admin() raises:
    var before = _mount_namespace()
    assert_true(before.startswith("mnt:["), before)
    unshare(Namespace.MOUNT)
    var after = _mount_namespace()
    assert_true(after.startswith("mnt:["), after)
    assert_false(after == before, "the thread is in a new mount namespace")


def test_the_open_files_soft_limit_is_lowered_and_restored() raises:
    var before = _open_files_limits()
    var soft = before[0]
    var hard = before[1]
    setrlimit(Resource.OPEN_FILES, soft - 1, hard)
    var lowered = _open_files_limits()
    assert_equal(Int(lowered[0]), Int(soft - 1))
    assert_equal(Int(lowered[1]), Int(hard))
    setrlimit(Resource.OPEN_FILES, soft, hard)
    assert_equal(Int(_open_files_limits()[0]), Int(soft))


def _lower_hard_then_raise() raises -> SysError:
    """Lowers the hard limit of open files by one, then asks it back."""
    var before = _open_files_limits()
    var soft = before[0]
    var hard = before[1]
    var lower_soft = soft
    if lower_soft > hard - 1:
        lower_soft = hard - 1
    setrlimit(Resource.OPEN_FILES, lower_soft, hard - 1)
    assert_equal(Int(_open_files_limits()[1]), Int(hard - 1))
    try:
        setrlimit(Resource.OPEN_FILES, soft, hard)
    except e:
        return e.copy()
    assert_equal(Int(_open_files_limits()[1]), Int(hard))
    return _no_error()


def test_a_lowered_hard_limit_is_raised_back_with_cap_sys_resource() raises:
    var e = _lower_hard_then_raise()
    assert_equal(Int(e.code), 0, String(e))


def test_raising_a_hard_limit_is_refused_without_cap_sys_resource() raises:
    var e = _lower_hard_then_raise()
    assert_true(e.errno == Errno.EPERM, String(e))


def _groups() raises -> List[UInt32]:
    """The calling thread's supplementary groups (`Groups:` of
    /proc/thread-self/status), in the order the kernel lists them."""
    var out = List[UInt32]()
    var number = UInt32(0)
    var in_number = False
    for b in _line_after(_read("/proc/thread-self/status"), "Groups:"):
        var c = Int(b)
        if c >= 48 and c <= 57:
            number = number * 10 + UInt32(c - 48)
            in_number = True
        elif in_number:
            out.append(number)
            number = 0
            in_number = False
    if in_number:
        out.append(number)
    return out^


def test_groups_and_the_group_id_are_set_with_cap_setgid() raises:
    var gid = getegid()
    var two: List[UInt32] = [gid, _OTHER_ID]
    var none = List[UInt32]()
    setgroups(Span(two))
    # The kernel keeps the list sorted (groups_sort).
    var low = min(gid, _OTHER_ID)
    var high = max(gid, _OTHER_ID)
    var held = _groups()
    assert_equal(len(held), 2, "both groups are held")
    assert_equal(Int(held[0]), Int(low))
    assert_equal(Int(held[1]), Int(high))
    setgroups(Span(none))
    assert_equal(len(_groups()), 0, "no supplementary group is left")
    setgid(_OTHER_ID)
    assert_equal(Int(getegid()), Int(_OTHER_ID))
    setgid(gid)
    assert_equal(Int(getegid()), Int(gid), "given back")


def test_groups_and_another_group_are_refused_without_cap_setgid() raises:
    var errors = List[SysError]()
    var none = List[UInt32]()
    try:
        setgroups(Span(none))
    except e:
        errors.append(e.copy())
    try:
        setgid(_OTHER_ID)
    except e:
        errors.append(e.copy())
    assert_equal(len(errors), 2, "both were refused")
    for i in range(len(errors)):
        assert_true(errors[i].errno == Errno.EPERM, String(errors[i]))


def test_another_uid_is_refused_without_cap_setuid() raises:
    var target = _OTHER_ID
    if geteuid() == _OTHER_ID:
        target = UInt32(0)
    var message = String("no error")
    try:
        setuid(target)
    except e:
        message = String(e)
    assert_equal(message, "setuid(" + String(Int(target)) + "): EPERM (errno 1)")


def test_a_file_is_given_to_another_user_with_cap_chown() raises:
    var d = _scratch("chown")
    with open(d + "/f", "w") as f:
        f.write("x")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    fchown(fd.raw(), _OTHER_ID, _OTHER_ID)
    var st = fstat(fd.raw())
    assert_equal(Int(st.uid), Int(_OTHER_ID))
    assert_equal(Int(st.gid), Int(_OTHER_ID))
    _ = fd^


def test_giving_a_file_away_is_refused_without_cap_chown() raises:
    var d = _scratch("chown_eperm")
    with open(d + "/f", "w") as f:
        f.write("x")
    var fd = openat(at_cwd(), d + "/f", OpenFlags.READ_ONLY)
    var target = _OTHER_ID
    if geteuid() == _OTHER_ID:
        target = UInt32(0)
    var code = Errno.OTHER
    try:
        fchown(fd.raw(), target, fstat(fd.raw()).gid)
    except e:
        code = e.errno
    assert_true(code == Errno.EPERM)
    _ = fd^


def test_quotactl_answers_the_kernel_errno_with_cap_sys_admin() raises:
    var d = _scratch("quotactl")
    var file = d + "/plain"
    with open(file, "w") as f:
        f.write("not a block device")
    var code = Errno.OTHER
    try:
        _ = xfs_quota_state(file)
    except e:
        assert_equal(
            String(e), "xfs_quota_state('" + file + "'): ENOTBLK (errno 15)"
        )
        code = e.errno
    assert_true(code == Errno.ENOTBLK)
    var absent = d + "/absent"
    try:
        _ = xfs_quota_state(absent)
    except e:
        assert_equal(
            String(e), "xfs_quota_state('" + absent + "'): ENOENT (errno 2)"
        )
        code = e.errno
    assert_true(code == Errno.ENOENT)


def test_project_attributes_are_read_and_written_back_on_xfs() raises:
    var d = _scratch("xfs")
    var dir = openat(
        at_cwd(), d, OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW
    )
    var attr = fs_get_xattr(dir.raw())
    fs_set_xattr(dir.raw(), attr)
    assert_true(fs_get_xattr(dir.raw()) == attr)
    _ = dir^


def main() raises:
    # Everything that may raise is read before the suite exists: a suite
    # must end in `run()`.
    var sys_admin = _has(_CAP_SYS_ADMIN)
    var sys_resource = _has(_CAP_SYS_RESOURCE)
    var setgid_cap = _has(_CAP_SETGID)
    var setuid_cap = _has(_CAP_SETUID)
    var chown_cap = _has(_CAP_CHOWN)
    var fs = statfs(_read_env("TEST_TMPDIR"))
    var suite = TestSuite()
    var root = String("euid ") + String(Int(geteuid()))
    suite.test[test_the_open_files_soft_limit_is_lowered_and_restored]()

    if sys_admin:
        suite.test[test_bind_in_netns_makes_listeners_with_cap_sys_admin]()
        suite.test[test_a_cloned_tree_made_read_only_refuses_a_new_file]()
        suite.test[test_quotactl_answers_the_kernel_errno_with_cap_sys_admin]()
        suite.test[test_unshare_gives_a_mount_namespace_with_cap_sys_admin]()
        _skip_line(
            "test_setns_and_bind_in_netns_are_refused_without_cap_sys_admin",
            "the process holds CAP_SYS_ADMIN (" + root + ")",
        )
        suite.test[test_setns_and_bind_in_netns_are_refused_without_cap_sys_admin]()
        suite.skip[test_setns_and_bind_in_netns_are_refused_without_cap_sys_admin]()
        _skip_line(
            "test_the_mount_calls_are_refused_without_cap_sys_admin",
            "the process holds CAP_SYS_ADMIN (" + root + ")",
        )
        suite.test[test_the_mount_calls_are_refused_without_cap_sys_admin]()
        suite.skip[test_the_mount_calls_are_refused_without_cap_sys_admin]()
    else:
        var why = "needs CAP_SYS_ADMIN, which the process lacks (" + root + ")"
        _skip_line("test_bind_in_netns_makes_listeners_with_cap_sys_admin", why)
        suite.test[test_bind_in_netns_makes_listeners_with_cap_sys_admin]()
        suite.skip[test_bind_in_netns_makes_listeners_with_cap_sys_admin]()
        _skip_line("test_a_cloned_tree_made_read_only_refuses_a_new_file", why)
        suite.test[test_a_cloned_tree_made_read_only_refuses_a_new_file]()
        suite.skip[test_a_cloned_tree_made_read_only_refuses_a_new_file]()
        _skip_line("test_quotactl_answers_the_kernel_errno_with_cap_sys_admin", why)
        suite.test[test_quotactl_answers_the_kernel_errno_with_cap_sys_admin]()
        suite.skip[test_quotactl_answers_the_kernel_errno_with_cap_sys_admin]()
        _skip_line("test_unshare_gives_a_mount_namespace_with_cap_sys_admin", why)
        suite.test[test_unshare_gives_a_mount_namespace_with_cap_sys_admin]()
        suite.skip[test_unshare_gives_a_mount_namespace_with_cap_sys_admin]()
        suite.test[test_setns_and_bind_in_netns_are_refused_without_cap_sys_admin]()
        suite.test[test_the_mount_calls_are_refused_without_cap_sys_admin]()

    if sys_resource:
        suite.test[test_a_lowered_hard_limit_is_raised_back_with_cap_sys_resource]()
        _skip_line(
            "test_raising_a_hard_limit_is_refused_without_cap_sys_resource",
            "the process holds CAP_SYS_RESOURCE (" + root + ")",
        )
        suite.test[test_raising_a_hard_limit_is_refused_without_cap_sys_resource]()
        suite.skip[test_raising_a_hard_limit_is_refused_without_cap_sys_resource]()
    else:
        _skip_line(
            "test_a_lowered_hard_limit_is_raised_back_with_cap_sys_resource",
            "needs CAP_SYS_RESOURCE, which the process lacks (" + root + ")",
        )
        suite.test[test_a_lowered_hard_limit_is_raised_back_with_cap_sys_resource]()
        suite.skip[test_a_lowered_hard_limit_is_raised_back_with_cap_sys_resource]()
        suite.test[test_raising_a_hard_limit_is_refused_without_cap_sys_resource]()

    if setgid_cap:
        suite.test[test_groups_and_the_group_id_are_set_with_cap_setgid]()
        _skip_line(
            "test_groups_and_another_group_are_refused_without_cap_setgid",
            "the process holds CAP_SETGID (" + root + ")",
        )
        suite.test[test_groups_and_another_group_are_refused_without_cap_setgid]()
        suite.skip[test_groups_and_another_group_are_refused_without_cap_setgid]()
    else:
        _skip_line(
            "test_groups_and_the_group_id_are_set_with_cap_setgid",
            "needs CAP_SETGID, which the process lacks (" + root + ")",
        )
        suite.test[test_groups_and_the_group_id_are_set_with_cap_setgid]()
        suite.skip[test_groups_and_the_group_id_are_set_with_cap_setgid]()
        suite.test[test_groups_and_another_group_are_refused_without_cap_setgid]()

    # Taking another uid with CAP_SETUID would drop the test thread's root for
    # good, so only the refusal is run.
    if setuid_cap:
        _skip_line(
            "test_another_uid_is_refused_without_cap_setuid",
            "the process holds CAP_SETUID (" + root + "); taking another uid"
            " cannot be undone on the test's thread",
        )
        suite.test[test_another_uid_is_refused_without_cap_setuid]()
        suite.skip[test_another_uid_is_refused_without_cap_setuid]()
    else:
        suite.test[test_another_uid_is_refused_without_cap_setuid]()

    if chown_cap:
        suite.test[test_a_file_is_given_to_another_user_with_cap_chown]()
        _skip_line(
            "test_giving_a_file_away_is_refused_without_cap_chown",
            "the process holds CAP_CHOWN (" + root + ")",
        )
        suite.test[test_giving_a_file_away_is_refused_without_cap_chown]()
        suite.skip[test_giving_a_file_away_is_refused_without_cap_chown]()
    else:
        _skip_line(
            "test_a_file_is_given_to_another_user_with_cap_chown",
            "needs CAP_CHOWN, which the process lacks (" + root + ")",
        )
        suite.test[test_a_file_is_given_to_another_user_with_cap_chown]()
        suite.skip[test_a_file_is_given_to_another_user_with_cap_chown]()
        suite.test[test_giving_a_file_away_is_refused_without_cap_chown]()

    if fs.magic == _XFS_MAGIC:
        suite.test[test_project_attributes_are_read_and_written_back_on_xfs]()
    else:
        _skip_line(
            "test_project_attributes_are_read_and_written_back_on_xfs",
            "TEST_TMPDIR is on a file system of type " + hex(fs.magic)
            + ", not XFS (0x58465342)",
        )
        suite.test[test_project_attributes_are_read_and_written_back_on_xfs]()
        suite.skip[test_project_attributes_are_read_and_written_back_on_xfs]()
    suite^.run()

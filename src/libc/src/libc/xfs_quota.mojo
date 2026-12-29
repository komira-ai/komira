# =============================================================================
# xfs_quota.mojo: XFS project quota, by two ioctls and quotactl
# =============================================================================
#
# A directory of an XFS file system carries a project id, and with
# `project_inherit` every file made below it takes that id; the file system
# then counts, and may limit, the blocks and inodes of each project.
#
# - `fs_get_xattr` and `fs_set_xattr` read and change a directory's project
#   id and inherit flag through a descriptor (FS_IOC_FSGETXATTR,
#   FS_IOC_FSSETXATTR), so the directory checked is the directory changed:
#   open it with `OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW`. `fs_set_xattr`
#   reads the attributes and writes them back with those two changed.
# - `xfs_quota_state`, `xfs_get_quota` and `xfs_set_limits` ask the file
#   system on a block device (quotactl(2) with Q_XGETQSTAT, Q_XGETQUOTA and
#   Q_XSETQLIM for project quota). Blocks are of 512 bytes; a limit of 0 is
#   none.
#
# A file system that has no project attributes answers ENOTTY or EOPNOTSUPP;
# a path that is no block device answers ENOTBLK. These calls are Linux's; on
# macOS each answers ENOSYS. A failure raises a `SysError` naming the call:
# "xfs_get_quota('/dev/sdb1', project 7): ESRCH (errno 3)".
#
# FFI-BOUNDARY: `komira_libc_fsx_get`, `komira_libc_fsx_set`,
# `komira_libc_xfs_quota_state`, `komira_libc_xfs_get_quota` and
# `komira_libc_xfs_set_limits` (native/komira_libc_host.c) take the
# descriptor, integers, a NUL-terminated device path and an out list, the
# last two owned by the calling function as locals and freed when it
# returns. The kernel structs live on the C side's stack for the call; the C
# side keeps no pointer.
# =============================================================================

from std.ffi import external_call

from libc.sys_error import SysError, _check_no_nul, _fd_name, _quoted


@fieldwise_init
struct FsxAttr(Equatable, ImplicitlyCopyable):
    """The project attributes of a directory: its `project_id`, and whether
    every file made below it takes that id (`project_inherit`,
    FS_XFLAG_PROJINHERIT)."""

    var project_id: UInt32
    var project_inherit: Bool

    def __eq__(self, other: Self) -> Bool:
        return (
            self.project_id == other.project_id
            and self.project_inherit == other.project_inherit
        )


@fieldwise_init
struct ProjectQuotaState(Equatable, ImplicitlyCopyable):
    """Whether a file system counts project quota (`counted`,
    FS_QUOTA_PDQ_ACCT) and enforces its limits (`enforced`,
    FS_QUOTA_PDQ_ENFD)."""

    var counted: Bool
    var enforced: Bool

    def __eq__(self, other: Self) -> Bool:
        return self.counted == other.counted and self.enforced == other.enforced


@fieldwise_init
struct ProjectQuota(Equatable, ImplicitlyCopyable):
    """One project's usage and hard limits, in blocks of 512 bytes and in
    inodes; a limit of 0 is none."""

    var blocks_used: UInt64
    var inodes_used: UInt64
    var blocks_limit: UInt64
    var inodes_limit: UInt64

    def __eq__(self, other: Self) -> Bool:
        return (
            self.blocks_used == other.blocks_used
            and self.inodes_used == other.inodes_used
            and self.blocks_limit == other.blocks_limit
            and self.inodes_limit == other.inodes_limit
        )


def fs_get_xattr(fd: Int32) raises SysError -> FsxAttr:
    """The project attributes of the directory open as `fd`
    (FS_IOC_FSGETXATTR).

    Raises a `SysError` (ENOTTY for a descriptor of something with no such
    attributes, such as a pipe; EBADF).
    """
    var out = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `out` is a local of two slots that outlives the synchronous
    # call, which writes them and keeps no pointer.
    var e = external_call["komira_libc_fsx_get", Int32](fd, out.unsafe_ptr())
    if e != 0:
        raise SysError("fs_get_xattr(" + _fd_name(fd) + ")", e)
    return FsxAttr(out[0].cast[DType.uint32](), out[1] != 0)


def fs_set_xattr(fd: Int32, attr: FsxAttr) raises SysError:
    """Give the directory open as `fd` the project id and inherit flag of
    `attr`, every other attribute as it was (FS_IOC_FSGETXATTR, then
    FS_IOC_FSSETXATTR).

    Raises a `SysError` (ENOTTY as `fs_get_xattr`, EPERM when the caller may
    not change the project).
    """
    var e = external_call["komira_libc_fsx_set", Int32](
        fd, attr.project_id, Int32(1 if attr.project_inherit else 0)
    )
    if e != 0:
        raise SysError(
            "fs_set_xattr(" + _fd_name(fd) + ", project "
            + String(Int(attr.project_id)) + ", inherit "
            + String(attr.project_inherit) + ")",
            e,
        )


def xfs_quota_state(device: String) raises SysError -> ProjectQuotaState:
    """Whether the file system on the block device `device` counts and
    enforces project quota (quotactl Q_XGETQSTAT).

    Raises a `SysError` (ENOTBLK for a path that is no block device, ENOENT,
    EINVAL for a path holding a NUL byte).
    """
    _check_no_nul("xfs_quota_state", "the device", device)
    var d = device
    var out = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `d` owns its NUL-terminated buffer and `out` its two slots;
    # both are locals that outlive the synchronous call, which writes two
    # values and keeps neither pointer.
    var e = external_call["komira_libc_xfs_quota_state", Int32](
        d.as_c_string_span().ptr(), out.unsafe_ptr()
    )
    if e != 0:
        raise SysError("xfs_quota_state(" + _quoted(device) + ")", e)
    return ProjectQuotaState(out[0] != 0, out[1] != 0)


def xfs_get_quota(device: String, project: UInt32) raises SysError -> ProjectQuota:
    """The usage and hard limits of the project `project` on the block device
    `device` (quotactl Q_XGETQUOTA).

    Raises a `SysError` (ENOTBLK, ENOENT, ESRCH where project quota is off,
    EINVAL for a path holding a NUL byte).
    """
    _check_no_nul("xfs_get_quota", "the device", device)
    var d = device
    var out = List[Int64](length=4, fill=Int64(0))
    # SAFETY: `d` owns its NUL-terminated buffer and `out` its four slots;
    # both are locals that outlive the synchronous call, which writes four
    # values and keeps neither pointer.
    var e = external_call["komira_libc_xfs_get_quota", Int32](
        d.as_c_string_span().ptr(), project, out.unsafe_ptr()
    )
    if e != 0:
        raise SysError(
            "xfs_get_quota(" + _quoted(device) + ", project "
            + String(Int(project)) + ")",
            e,
        )
    return ProjectQuota(
        out[0].cast[DType.uint64](),
        out[1].cast[DType.uint64](),
        out[2].cast[DType.uint64](),
        out[3].cast[DType.uint64](),
    )


def xfs_set_limits(
    device: String, project: UInt32, blocks: UInt64, inodes: UInt64
) raises SysError:
    """Set the hard limits of the project `project` on the block device
    `device` to `blocks` blocks of 512 bytes and `inodes` inodes, 0 being
    none (quotactl Q_XSETQLIM).

    Raises a `SysError` (ENOTBLK, ENOENT, EPERM without CAP_SYS_ADMIN, EINVAL
    for a path holding a NUL byte).
    """
    _check_no_nul("xfs_set_limits", "the device", device)
    var d = device
    # SAFETY: `d` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel reads the path and keeps no pointer.
    var e = external_call["komira_libc_xfs_set_limits", Int32](
        d.as_c_string_span().ptr(), project, blocks, inodes
    )
    if e != 0:
        raise SysError(
            "xfs_set_limits(" + _quoted(device) + ", project "
            + String(Int(project)) + ", blocks " + String(blocks) + ", inodes "
            + String(inodes) + ")",
            e,
        )

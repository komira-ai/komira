# =============================================================================
# mount_calls.mojo: the mount API (open_tree, mount_setattr, move_mount)
# =============================================================================
#
# A host directory reaches a job's tree in three calls, each on a descriptor
# so no path is looked up twice: `open_tree_clone` makes a detached copy of
# the mount tree at a directory already open (found, for example, with
# `openat2` beneath its allowed root), `mount_setattr` makes that copy
# private, nosuid and nodev, and read-only or noexec as asked, and
# `move_mount` attaches it at a mount point. A detached copy that is never
# attached goes when its descriptor is closed.
#
# Each needs CAP_SYS_ADMIN over the caller's mount namespace (EPERM without
# it), and the Linux version its docstring names; an older kernel answers
# ENOSYS, and so does macOS. A caller that asks whether the kernel has a call makes it and reads
# any answer but ENOSYS as yes.
#
# A failure raises a `SysError` naming the call: "open_tree_clone(fd 5): EPERM
# (errno 1)".
#
# FFI-BOUNDARY: `komira_libc_open_tree_clone` and `komira_libc_mount_setattr`
# take integers only; `komira_libc_move_mount` also reads a NUL-terminated
# path that the calling function owns as a local and frees when it returns
# (native/komira_libc_host.c). The C side keeps no pointer. A descriptor it
# returns is owned by the `OwnedFd` it is wrapped in here.
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd
from libc.sys_error import SysError, _check_no_nul, _fd_name, _quoted


@fieldwise_init
struct MountAttrs(Equatable, ImplicitlyCopyable):
    """What `mount_setattr` sets besides private, nosuid and nodev, which it
    always sets: `read_only` (MOUNT_ATTR_RDONLY) and `no_exec`
    (MOUNT_ATTR_NOEXEC)."""

    var read_only: Bool
    var no_exec: Bool

    def __eq__(self, other: Self) -> Bool:
        return self.read_only == other.read_only and self.no_exec == other.no_exec


def open_tree_clone(fd: Int32) raises SysError -> OwnedFd:
    """A detached copy of the mount tree at the directory open as `fd`, with
    every mount below it (open_tree(2) with OPEN_TREE_CLONE and
    AT_RECURSIVE), close-on-exec.

    Raises a `SysError`: EPERM without CAP_SYS_ADMIN, EINVAL when `fd` is in
    no mount of this namespace, ENOSYS before Linux 5.2 and on macOS.
    """
    var tree = external_call["komira_libc_open_tree_clone", Int32](fd)
    if tree < 0:
        raise SysError("open_tree_clone(" + _fd_name(fd) + ")", -tree)
    return OwnedFd(tree)


def mount_setattr(tree: Int32, attrs: MountAttrs) raises SysError:
    """Make the mount tree open as `tree`, and every mount below it, private
    (no mount or unmount propagates in or out), nosuid and nodev, and
    read-only and noexec as `attrs` asks (mount_setattr(2)). Nothing is
    cleared: a tree that is read-only stays so.

    Raises a `SysError`: EPERM without CAP_SYS_ADMIN, EINVAL when `tree` is
    not the root of a mount, ENOSYS before Linux 5.12 and on macOS.
    """
    var e = external_call["komira_libc_mount_setattr", Int32](
        tree, Int32(1 if attrs.read_only else 0), Int32(1 if attrs.no_exec else 0)
    )
    if e != 0:
        raise SysError(
            "mount_setattr(" + _fd_name(tree) + ", read_only "
            + String(attrs.read_only) + ", no_exec " + String(attrs.no_exec)
            + ")",
            e,
        )


def move_mount(tree: Int32, point: String) raises SysError:
    """Attach the mount tree open as `tree` at the directory `point`
    (move_mount(2) with MOVE_MOUNT_F_EMPTY_PATH; a relative `point` is read
    from the current directory).

    Raises a `SysError`: EPERM without CAP_SYS_ADMIN, EINVAL when `tree` is
    not a mount that may be moved, ENOENT for a missing point, ENOSYS before
    Linux 5.2 and on macOS, and EINVAL for a point holding a NUL byte.
    """
    _check_no_nul("move_mount", "the point", point)
    var p = point
    # SAFETY: `p` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel reads the path and keeps no pointer.
    var e = external_call["komira_libc_move_mount", Int32](
        tree, p.as_c_string_span().ptr()
    )
    if e != 0:
        raise SysError(
            "move_mount(" + _fd_name(tree) + ", " + _quoted(point) + ")", e
        )

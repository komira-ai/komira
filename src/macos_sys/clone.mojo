# =============================================================================
# macos_sys/clone.mojo -- APFS clones.
# =============================================================================
#
# A clone is a copy that shares the original's blocks until either is
# written: the copy has its own inodes, a write to it leaves the original
# as it was. Both calls refuse a name that is taken (EEXIST) rather than
# replace it, and a source on another volume (EXDEV) or on a file system
# with no clones (ENOTSUP). Neither follows a link at the source: a link is
# cloned as a link (`CLONE_NOFOLLOW`).
#
#   * `clone_at`: the file or whole tree `src` of a directory, cloned to a
#     name of a directory (`clonefileat`).
#   * `clone_fd_at`: an open file, cloned to a name of a directory
#     (`fclonefileat`).
#
# A directory given as `libc.at_calls.at_cwd()` reads a name as a path.
# =============================================================================

from macos_sys._ffi import _clone_at, _clone_fd_at
from macos_sys.error import MacSysError, _checked, _no_nul


def clone_at(
    src_dirfd: Int32, src: String, dst_dirfd: Int32, dst: String
) raises MacSysError:
    """Clones `src` of the directory `src_dirfd` (a file, or a directory and
    all below it) to `dst` of the directory `dst_dirfd`.

    Raises a `MacSysError`: EEXIST for a `dst` that is taken, ENOENT for a
    `src` that is not there, EXDEV across volumes, ENOTSUP where the file
    system has no clones, ENOSYS on a system that is not Darwin; a name that
    holds a NUL byte, refused before the call.
    """
    var call = (
        "clonefileat(fd "
        + String(src_dirfd)
        + ", '"
        + src
        + "', fd "
        + String(dst_dirfd)
        + ", '"
        + dst
        + "')"
    )
    _no_nul(call, "the source", src)
    _no_nul(call, "the destination", dst)
    _ = _checked(call, _clone_at(src_dirfd, src, dst_dirfd, dst))


def clone_fd_at(src_fd: Int32, dst_dirfd: Int32, dst: String) raises MacSysError:
    """Clones the open file `src_fd` to `dst` of the directory `dst_dirfd`.

    Raises a `MacSysError`: EEXIST for a `dst` that is taken, EBADF for a
    descriptor that is not open, EXDEV across volumes, ENOTSUP where the
    file system has no clones, ENOSYS on a system that is not Darwin; a name
    that holds a NUL byte, refused before the call.
    """
    var call = (
        "fclonefileat(fd "
        + String(src_fd)
        + ", fd "
        + String(dst_dirfd)
        + ", '"
        + dst
        + "')"
    )
    _no_nul(call, "the destination", dst)
    _ = _checked(call, _clone_fd_at(src_fd, dst_dirfd, dst))

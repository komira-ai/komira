# =============================================================================
# macos_sys/mounts.mojo -- the mount table and unmount(2).
# =============================================================================
#
#   * `mounted`: the mount point of every filesystem mounted now
#     (`getfsstat`, `f_mntonname`), as the table spells them. The table is
#     read into room for 8 more filesystems than were counted just before;
#     a table that fills it (filesystems mounted in between) is refused with
#     EAGAIN, and the caller may read it again.
#   * `unmount_forced`: unmounts the filesystem mounted at a path, forced
#     (`MNT_FORCE`), and refused if the path ends in a link
#     (`MNT_NOFOLLOW`).
# =============================================================================

from macos_sys._ffi import _mount_count, _mount_points, _unmount_forced
from macos_sys.error import MacSysError, _checked, _no_nul

comptime _MOUNT_HEADROOM = 8
"""The filesystems of room beyond the count, for ones mounted since."""

comptime _NAME_BYTES = 1024
"""The bytes of room for each mount point (MNAMELEN of Darwin, NUL
included): the shim writes each name's own length and its NUL."""


def _mount_room(count: Int64) -> Int:
    """The filesystems to read into: `count` (none when it failed) and
    `_MOUNT_HEADROOM` more."""
    return max(Int(count), 0) + _MOUNT_HEADROOM


def _names(got: Int, bytes: List[UInt8]) -> List[String]:
    """The first `got` NUL-terminated names of `bytes`."""
    var names = List[String]()
    var start = 0
    var at = 0
    while len(names) < got and at < len(bytes):
        if bytes[at] == 0:
            names.append(String(from_utf8_lossy=Span(bytes)[start:at]))
            start = at + 1
        at += 1
    return names^


def _mounted_answer(count: Int64, got: Int64, bytes: List[UInt8]) raises MacSysError -> List[String]:
    _ = _checked("getfsstat(NULL, 0, MNT_NOWAIT)", count)
    _ = _checked("getfsstat(MNT_NOWAIT)", got)
    return _names(Int(got), bytes)


def mounted() raises MacSysError -> List[String]:
    """The mount points of every filesystem mounted now.

    Raises a `MacSysError`: EAGAIN when filesystems were mounted while the
    table was read, any other failed call by its errno, ENOSYS on a system
    that is not Darwin.
    """
    var count = _mount_count()
    var room = _mount_room(count)
    var bytes = List[UInt8](length=room * _NAME_BYTES, fill=UInt8(0))
    var got = _mount_points(bytes, room)
    return _mounted_answer(count, got, bytes)


def unmount_forced(path: String) raises MacSysError:
    """Unmounts the filesystem mounted at `path`, forced, and refused if
    `path` ends in a link.

    Raises a `MacSysError`: ENOENT for a path that is not there, EINVAL for
    one no filesystem is mounted at, EPERM for a caller that may not, ENOSYS
    on a system that is not Darwin; a path that holds a NUL byte, refused
    before the call.
    """
    _no_nul("unmount", "the path", path)
    _ = _checked(
        "unmount('" + path + "', MNT_FORCE | MNT_NOFOLLOW)",
        _unmount_forced(path),
    )

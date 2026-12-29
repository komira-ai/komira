# =============================================================================
# file_calls.mojo: calls on an open file and on the file system of a file
# =============================================================================
#
# `fstat`, `fchown` and `fchmod` look at and change the file a descriptor
# holds, so the file checked is the file changed, whatever happens to its
# name meanwhile; `statfs` and `fstatfs` say what kind of file system holds a
# path or a descriptor (`FsType`: its type number, and whether it is a tmpfs).
#
# A descriptor is lent as a plain `Int32` (`OwnedFd.raw()`, `RawWriteFd.raw()`);
# no call here opens or closes one, and the caller keeps its owner alive until
# the call returns (`_ = owner^` after it). A failure raises a `SysError`
# naming the call and its arguments: "fchown(fd 7, uid 0, gid 0): EPERM
# (errno 1)".
#
# FFI-BOUNDARY: `komira_libc_fstat`, `komira_libc_fchown`,
# `komira_libc_fchmod`, `komira_libc_statfs` and `komira_libc_fstatfs`
# (native/komira_libc_at.c) take the descriptor, integers, a NUL-terminated
# path and an out buffer, the last two owned by the calling function as
# locals and freed when it returns; the C side writes the buffer during the
# call and keeps no pointer.
# =============================================================================

from std.ffi import external_call

from libc.at_calls import _octal
from libc.path_calls import FileStat, _STAT_FACTS, _stat_from_facts
from libc.sys_error import SysError, _check_no_nul, _fd_name, _quoted


struct FsType(Equatable, ImplicitlyCopyable, Movable):
    """The kind of a file system, from `statfs(2)`. `magic` is its type
    number (on Linux the magic of statfs(2): 0x01021994 for a tmpfs,
    0x58465342 for XFS); `tmpfs` says whether it is a tmpfs, which is never
    so on macOS."""

    var magic: Int
    var tmpfs: Bool

    def __init__(out self, magic: Int, tmpfs: Bool):
        self.magic = magic
        self.tmpfs = tmpfs

    def __eq__(self, other: Self) -> Bool:
        return self.magic == other.magic and self.tmpfs == other.tmpfs


def fstat(fd: Int32) raises SysError -> FileStat:
    """The facts of the file open as `fd` (fstat(2)): its kind, mode, size,
    owner and group, as `lstat` reports them for a path.

    Raises a `SysError` (EBADF for a descriptor that is not open).
    """
    var facts = List[Int64](length=_STAT_FACTS, fill=Int64(0))
    # SAFETY: `facts` is a local of `_STAT_FACTS` slots that outlives the
    # synchronous call, which writes them and keeps no pointer.
    var e = external_call["komira_libc_fstat", Int32](fd, facts.unsafe_ptr())
    if e != 0:
        raise SysError("fstat(" + _fd_name(fd) + ")", e)
    return _stat_from_facts(Span(facts))


def fchown(fd: Int32, uid: UInt32, gid: UInt32) raises SysError:
    """Give the file open as `fd` to the user `uid` and the group `gid`
    (fchown(2)).

    Raises a `SysError`: EPERM when the caller may not (only a caller with
    CAP_CHOWN may change the owner), EBADF.
    """
    var e = external_call["komira_libc_fchown", Int32](fd, uid, gid)
    if e != 0:
        raise SysError(
            "fchown(" + _fd_name(fd) + ", uid " + String(Int(uid)) + ", gid "
            + String(Int(gid)) + ")",
            e,
        )


def fchmod(fd: Int32, mode: Int) raises SysError:
    """Set the permission bits of the file open as `fd` to `mode` (fchmod(2)),
    whatever the umask.

    Raises a `SysError`: EPERM when the caller does not own the file, EBADF.
    """
    var e = external_call["komira_libc_fchmod", Int32](fd, Int32(mode))
    if e != 0:
        raise SysError(
            "fchmod(" + _fd_name(fd) + ", mode 0o" + _octal(mode) + ")", e
        )


def _fs_type(facts: List[Int64]) -> FsType:
    return FsType(Int(facts[0]), facts[1] != 0)


def statfs(path: String) raises SysError -> FsType:
    """The kind of the file system that holds `path` (statfs(2)), links
    followed.

    Raises a `SysError` (ENOENT for a missing path, EINVAL for a path holding
    a NUL byte).
    """
    _check_no_nul("statfs", "the path", path)
    var p = path
    var facts = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `p` owns its NUL-terminated buffer and `facts` its two slots;
    # both are locals that outlive the synchronous call, which writes two
    # values into `facts` and keeps neither pointer.
    var e = external_call["komira_libc_statfs", Int32](
        p.as_c_string_span().ptr(), facts.unsafe_ptr()
    )
    if e != 0:
        raise SysError("statfs(" + _quoted(path) + ")", e)
    return _fs_type(facts)


def fstatfs(fd: Int32) raises SysError -> FsType:
    """The kind of the file system of the file open as `fd` (fstatfs(2)),
    which asks the file system itself: a FUSE file system whose server is
    gone answers ENOTCONN.

    Raises a `SysError` (EBADF for a descriptor that is not open).
    """
    var facts = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `facts` is a local of two slots that outlives the synchronous
    # call, which writes them and keeps no pointer.
    var e = external_call["komira_libc_fstatfs", Int32](fd, facts.unsafe_ptr())
    if e != 0:
        raise SysError("fstatfs(" + _fd_name(fd) + ")", e)
    return _fs_type(facts)

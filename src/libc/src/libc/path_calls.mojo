# =============================================================================
# path_calls.mojo: calls on a path
# =============================================================================
#
# `statvfs` (the space of the file system holding a path), `link_create_only`
# (a second name for a file, whose "the name exists" is an answer of its own
# and not an error), `lstat` (the facts of a path, a symbolic link described
# and not followed; a missing path is `None`) and `readlink` (the target of a
# symbolic link).
#
# Each call is a fixed-arity C wrapper in native/komira_libc_posix.c that
# returns 0 or the positive errno, read right after the call (a call
# interrupted by a signal is made again there), and fills a buffer this
# module owns. A failure raises with the call, the path and the errno's
# name: "lstat('/a/b'): EACCES (errno 13)".
#
# A path is a `String`. Text that comes back from the kernel (a link's
# target here, a name in `dir_walk`) becomes a `String` only when it is
# UTF-8; anything else is refused by name rather than decoded loosely.
#
# FFI-BOUNDARY: `komira_libc_statvfs`, `komira_libc_link`,
# `komira_libc_lstat` and `komira_libc_readlink` (native/komira_libc_posix.c)
# take NUL-terminated paths and out buffers that the calling function owns
# as locals and frees when it returns; the C side writes into them during
# the call and keeps no pointer. `komira_libc_enoent` and
# `komira_libc_eexist` take nothing.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import _errno_text


# The kinds of the stat facts (KOMIRA_LIBC_KIND_* in the C file).
comptime _KIND_REGULAR = 1
comptime _KIND_DIRECTORY = 2
comptime _KIND_SYMLINK = 3

# The number of stat facts the C side writes (KOMIRA_LIBC_STAT_FACTS).
comptime _STAT_FACTS = 9

# The largest link target `readlink` reads, in bytes: PATH_MAX on Linux.
comptime _LINK_TARGET_CAP = 4096


def _quoted(path: String) -> String:
    return "'" + path + "'"


def _valid_utf8(bytes: Span[UInt8, _]) -> Bool:
    """True when `bytes` is well-formed UTF-8 (RFC 3629): no overlong form,
    no surrogate, nothing above U+10FFFF, no sequence cut short."""
    var n = len(bytes)
    var i = 0
    while i < n:
        var c = Int(bytes[i])
        if c < 0x80:
            i += 1
            continue
        # The number of continuation bytes, and the range of the first one.
        var need = 0
        var lo = 0x80
        var hi = 0xBF
        if c >= 0xC2 and c <= 0xDF:
            need = 1
        elif c == 0xE0:
            need = 2
            lo = 0xA0
        elif c == 0xED:
            need = 2
            hi = 0x9F
        elif c >= 0xE1 and c <= 0xEF:
            need = 2
        elif c == 0xF0:
            need = 3
            lo = 0x90
        elif c == 0xF4:
            need = 3
            hi = 0x8F
        elif c >= 0xF1 and c <= 0xF3:
            need = 3
        else:
            return False
        if i + need >= n:
            return False
        var first = Int(bytes[i + 1])
        if first < lo or first > hi:
            return False
        for k in range(2, need + 1):
            var b = Int(bytes[i + k])
            if b < 0x80 or b > 0xBF:
                return False
        i += need + 1
    return True


def _utf8_string(bytes: Span[UInt8, _], what: String) raises -> String:
    """`bytes` as a String; raises naming `what` when they are not UTF-8."""
    if not _valid_utf8(bytes):
        raise Error(what + " is not UTF-8")
    return String(unsafe_from_utf8=bytes)


struct FsUsage(Equatable, ImplicitlyCopyable, Movable):
    """The space of one file system, from `statvfs(3)`.

    Byte counts are block counts times `block_size`, the fragment size.
    `available_bytes` is what an unprivileged writer may still use;
    `free_bytes` also counts the blocks reserved for root.
    """

    var block_size: Int
    var total_bytes: Int
    var free_bytes: Int
    var available_bytes: Int
    var total_inodes: Int
    var free_inodes: Int

    def __init__(
        out self,
        block_size: Int,
        total_bytes: Int,
        free_bytes: Int,
        available_bytes: Int,
        total_inodes: Int,
        free_inodes: Int,
    ):
        self.block_size = block_size
        self.total_bytes = total_bytes
        self.free_bytes = free_bytes
        self.available_bytes = available_bytes
        self.total_inodes = total_inodes
        self.free_inodes = free_inodes

    def __eq__(self, other: Self) -> Bool:
        return (
            self.block_size == other.block_size
            and self.total_bytes == other.total_bytes
            and self.free_bytes == other.free_bytes
            and self.available_bytes == other.available_bytes
            and self.total_inodes == other.total_inodes
            and self.free_inodes == other.free_inodes
        )

    def __ne__(self, other: Self) -> Bool:
        return not (self == other)


def statvfs(path: String) raises -> FsUsage:
    """The space of the file system that holds `path` (statvfs(3)).

    Raises with the errno's name when the call fails (ENOENT for a path
    that does not exist).
    """
    var p = path
    var facts = List[Int64](length=6, fill=Int64(0))
    # SAFETY: `p` owns its NUL-terminated buffer and `facts` its six slots;
    # both are locals that outlive the synchronous call, which writes six
    # values into `facts` and keeps neither pointer.
    var e = external_call["komira_libc_statvfs", Int32](
        p.as_c_string_slice().unsafe_ptr(), facts.unsafe_ptr()
    )
    if e != 0:
        raise Error("statvfs(" + _quoted(path) + "): " + _errno_text(e))
    return FsUsage(
        Int(facts[0]),
        Int(facts[1]),
        Int(facts[2]),
        Int(facts[3]),
        Int(facts[4]),
        Int(facts[5]),
    )


struct LinkAnswer(Equatable, ImplicitlyCopyable, Movable):
    """What `link_create_only` answers: `LINKED` (the new name now names the
    file) or `EXISTS` (the new name was taken, and is left as it was)."""

    var _exists: Bool

    comptime LINKED = LinkAnswer(False)
    comptime EXISTS = LinkAnswer(True)

    def __init__(out self, exists: Bool):
        self._exists = exists

    def __eq__(self, other: Self) -> Bool:
        return self._exists == other._exists

    def __ne__(self, other: Self) -> Bool:
        return self._exists != other._exists


def _eexist() -> Int32:
    return external_call["komira_libc_eexist", Int32]()


def link_create_only(existing: String, new_path: String) raises -> LinkAnswer:
    """Give the file `existing` the second name `new_path` (link(2)).

    The new name appears with the whole file or not at all, and a name that
    already exists is never replaced: that answers `LinkAnswer.EXISTS`, and
    the file it names is untouched. Any other failure raises with the
    errno's name
    (ENOENT when `existing` or the folder of `new_path` is missing, EXDEV
    across file systems).
    """
    var a = existing
    var b = new_path
    # SAFETY: `a` and `b` own their NUL-terminated buffers and outlive the
    # synchronous call; the kernel copies the paths and keeps no pointer.
    var e = external_call["komira_libc_link", Int32](
        a.as_c_string_slice().unsafe_ptr(), b.as_c_string_slice().unsafe_ptr()
    )
    if e == 0:
        return LinkAnswer.LINKED
    if e == _eexist():
        return LinkAnswer.EXISTS
    raise Error(
        "link_create_only(" + _quoted(existing) + ", " + _quoted(new_path)
        + "): " + _errno_text(e)
    )


struct FileKind(Equatable, ImplicitlyCopyable, Movable):
    """What a path names: `REGULAR`, `DIRECTORY`, `SYMLINK`, or `OTHER` (a
    device, a FIFO, a socket)."""

    var _value: Int

    comptime REGULAR = FileKind(_KIND_REGULAR)
    comptime DIRECTORY = FileKind(_KIND_DIRECTORY)
    comptime SYMLINK = FileKind(_KIND_SYMLINK)
    comptime OTHER = FileKind(4)

    def __init__(out self, value: Int):
        self._value = value

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value


struct FileStat(Equatable, ImplicitlyCopyable, Movable):
    """The facts `lstat(2)` gives of one path.

    `mode` is the permission bits with set-user-id, set-group-id and sticky
    (`st_mode & 0o7777`); `kind` is the file type. For a symbolic link,
    `size` is the length of its target in bytes. `mtime_ns` is the last
    modification, in nanoseconds since the Unix epoch. `uid` and `gid` are
    the file's owner and group.
    """

    var kind: FileKind
    var mode: Int
    var size: Int
    var mtime_ns: Int
    var inode: Int
    var device: Int
    var link_count: Int
    var uid: UInt32
    var gid: UInt32

    def __init__(
        out self,
        kind: FileKind,
        mode: Int,
        size: Int,
        mtime_ns: Int,
        inode: Int,
        device: Int,
        link_count: Int,
        uid: UInt32,
        gid: UInt32,
    ):
        self.kind = kind
        self.mode = mode
        self.size = size
        self.mtime_ns = mtime_ns
        self.inode = inode
        self.device = device
        self.link_count = link_count
        self.uid = uid
        self.gid = gid

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.mode == other.mode
            and self.size == other.size
            and self.mtime_ns == other.mtime_ns
            and self.inode == other.inode
            and self.device == other.device
            and self.link_count == other.link_count
            and self.uid == other.uid
            and self.gid == other.gid
        )

    def __ne__(self, other: Self) -> Bool:
        return not (self == other)


def _stat_from_facts(facts: Span[Int64, _]) -> FileStat:
    """A `FileStat` from the nine facts the C side writes, in its order:
    kind, mode, size, mtime_ns, inode, device, link count, uid, gid."""
    var k = Int(facts[0])
    var kind = FileKind.OTHER
    if k == _KIND_REGULAR:
        kind = FileKind.REGULAR
    elif k == _KIND_DIRECTORY:
        kind = FileKind.DIRECTORY
    elif k == _KIND_SYMLINK:
        kind = FileKind.SYMLINK
    return FileStat(
        kind,
        Int(facts[1]),
        Int(facts[2]),
        Int(facts[3]),
        Int(facts[4]),
        Int(facts[5]),
        Int(facts[6]),
        facts[7].cast[DType.uint32](),
        facts[8].cast[DType.uint32](),
    )


def _enoent() -> Int32:
    return external_call["komira_libc_enoent", Int32]()


def lstat(path: String) raises -> Optional[FileStat]:
    """The facts of `path`, a symbolic link described and not followed.

    `None` only when `path` does not exist (ENOENT). Every other failure
    raises with the errno's name: EACCES, ENOTDIR (a part of the path is a
    file), ELOOP, ENAMETOOLONG. A path that cannot be read is not a missing
    one.
    """
    var p = path
    var facts = List[Int64](length=_STAT_FACTS, fill=Int64(0))
    # SAFETY: `p` owns its NUL-terminated buffer and `facts` its
    # `_STAT_FACTS` slots; both are locals that outlive the synchronous
    # call, which writes the facts and keeps neither pointer.
    var e = external_call["komira_libc_lstat", Int32](
        p.as_c_string_slice().unsafe_ptr(), facts.unsafe_ptr()
    )
    if e == 0:
        return _stat_from_facts(Span(facts))
    if e == _enoent():
        return None
    raise Error("lstat(" + _quoted(path) + "): " + _errno_text(e))


def readlink(path: String) raises -> String:
    """The target of the symbolic link `path`, as stored (not resolved).

    Raises with the errno's name when the call fails (EINVAL when `path` is
    not a symbolic link, ENOENT when it does not exist), ENAMETOOLONG for a
    target of 4096 bytes or more, and by name for a target that is not
    UTF-8.
    """
    var p = path
    var buf = List[UInt8](length=_LINK_TARGET_CAP, fill=UInt8(0))
    var got = List[Int64](length=1, fill=Int64(0))
    # SAFETY: `p` owns its NUL-terminated buffer, `buf` its
    # `_LINK_TARGET_CAP` bytes and `got` its one slot; all are locals that
    # outlive the synchronous call, which writes at most `_LINK_TARGET_CAP`
    # bytes into `buf` and one value into `got`, and keeps no pointer.
    var e = external_call["komira_libc_readlink", Int32](
        p.as_c_string_slice().unsafe_ptr(),
        buf.unsafe_ptr(),
        Int64(_LINK_TARGET_CAP),
        got.unsafe_ptr(),
    )
    if e != 0:
        raise Error("readlink(" + _quoted(path) + "): " + _errno_text(e))
    var n = Int(got[0])
    return _utf8_string(
        Span(buf)[:n], "readlink(" + _quoted(path) + "): the target"
    )

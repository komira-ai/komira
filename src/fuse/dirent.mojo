# =============================================================================
# fuse/dirent.mojo — the entry lists of a READDIR and a READDIRPLUS reply.
# =============================================================================
#
# A list is records one after another, each its head (`Dirent`, or
# `DirentPlus` for READDIRPLUS), the name, and zero padding to a multiple of
# 8 bytes (`FUSE_REC_ALIGN`). A list holds at most the request's `size`
# bytes: `push` adds a record only when all of it fits, and answers False
# when it does not, so the list is complete for this request and the next
# READDIR resumes at the last record's `off`. A name the kernel refuses
# (empty, longer than `NAME_MAX`, or holding `/` or NUL: the kernel fails the
# whole READDIR on it) is refused `INVALID_NAME` and not written. The rules
# are `tsfuse`'s (`crates/tsfuse/src/abi/encode.rs` of komira-ai/tierstore).
#
# A list reserves its `max_bytes` when it is made and never grows past them.
# =============================================================================

from fuse.abi import NAME_MAX
from fuse.error import FuseError, FuseRefusal
from fuse.replies import Dirent, DirentPlus, EntryOut


@fieldwise_init
struct EntryKind(Equatable, ImplicitlyCopyable):
    """The type of a directory entry: the kinds of node a tree holds, each
    its `DT_*` value."""

    var _dtype: UInt32

    comptime DIRECTORY = EntryKind(4)
    """A directory (`DT_DIR`)."""
    comptime FILE = EntryKind(8)
    """A regular file (`DT_REG`)."""
    comptime SYMLINK = EntryKind(10)
    """A symbolic link (`DT_LNK`)."""

    def dtype(self) -> UInt32:
        """The `DT_*` value of `fuse_dirent.type`."""
        return self._dtype

    def __eq__(self, other: Self) -> Bool:
        return self._dtype == other._dtype


struct DirentBuf(Movable):
    """The records of one READDIR reply, at most `max_bytes` bytes."""

    var _buf: List[UInt8]
    var _max: Int

    def __init__(out self, max_bytes: Int):
        """An empty list for a reply of at most `max_bytes` bytes (the
        request's `size`)."""
        self._max = max(max_bytes, 0)
        self._buf = List[UInt8](capacity=self._max)

    def push(
        mut self, ino: UInt64, off: UInt64, kind: EntryKind, name: Span[UInt8, _]
    ) raises FuseError -> Bool:
        """Appends the entry `name` of node `ino`, whose `off` is the READDIR
        offset that resumes after it. False, and the list unchanged, when the
        record does not fit. Refuses `INVALID_NAME` (the module header)."""
        var head = Dirent(
            ino=ino, off=off, namelen=UInt32(len(name)), typ=kind.dtype()
        )
        return _push_record(self._buf, self._max, head.encode(), name)

    def as_bytes(self) -> Span[UInt8, type_of(Span(self._buf)).origin]:
        """The reply payload."""
        return Span[UInt8](self._buf)


struct DirentPlusBuf(Movable):
    """The records of one READDIRPLUS reply, at most `max_bytes` bytes."""

    var _buf: List[UInt8]
    var _max: Int

    def __init__(out self, max_bytes: Int):
        """An empty list for a reply of at most `max_bytes` bytes (the
        request's `size`)."""
        self._max = max(max_bytes, 0)
        self._buf = List[UInt8](capacity=self._max)

    def push(
        mut self,
        ino: UInt64,
        off: UInt64,
        kind: EntryKind,
        name: Span[UInt8, _],
        entry: EntryOut,
    ) raises FuseError -> Bool:
        """Appends the entry `name` of node `ino` with its lookup reply
        `entry`; an `entry` whose `nodeid` is 0, as for `.` and `..`, gives
        the kernel the name only. Otherwise as `DirentBuf.push`."""
        var head = DirentPlus(
            entry_out=entry,
            dirent=Dirent(
                ino=ino, off=off, namelen=UInt32(len(name)), typ=kind.dtype()
            ),
        )
        return _push_record(self._buf, self._max, head.encode(), name)

    def as_bytes(self) -> Span[UInt8, type_of(Span(self._buf)).origin]:
        """The reply payload."""
        return Span[UInt8](self._buf)


def _push_record(
    mut buf: List[UInt8],
    max_bytes: Int,
    head: List[UInt8],
    name: Span[UInt8, _],
) raises FuseError -> Bool:
    """Appends `head`, `name` and zero padding to 8 bytes if all of it fits
    in `max_bytes`."""
    if not _valid_name(name):
        raise FuseError(
            FuseRefusal.INVALID_NAME,
            "the directory entry's name is empty, too long, or holds '/' or"
            " NUL",
        )
    var record = (len(head) + len(name) + 7) // 8 * 8
    if len(buf) + record > max_bytes:
        return False
    for i in range(len(head)):
        buf.append(head[i])
    for i in range(len(name)):
        buf.append(name[i])
    for _ in range(record - len(head) - len(name)):
        buf.append(0)
    return True


def _valid_name(name: Span[UInt8, _]) -> Bool:
    if len(name) == 0 or len(name) > NAME_MAX:
        return False
    for i in range(len(name)):
        if name[i] == UInt8(ord("/")) or name[i] == 0:
            return False
    return True

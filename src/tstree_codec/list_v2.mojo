# =============================================================================
# tstree_codec/list_v2.mojo — the tree list, version 2 (`TSTREE`): the same
# tree as version 1, in fixed-size records a reader checks in one walk and
# reads in place.
# =============================================================================
#
# The format is tierstore's (`crates/tierstore/src/tree_list_v2.rs` and
# `docs/stored-formats.md` of komira-ai/tierstore). All numbers are
# little-endian; every section begins at a multiple of 8, in this order, and
# the gaps between them are zero:
#
#   header      64 bytes: magic `TSTREE\0\0`, major u16 (1), minor u16
#               (ignored), required flags u32 (0), then for each section an
#               offset u32 and a count u32
#   entries     count records of 32 bytes, breadth first: the root, then
#               each directory's children sorted by name, bytewise
#   sha256      count digests of 32 bytes: a file's contents (a directory's
#               and a link's are zero)
#   key offset  (keys + 1) u32: where each key begins in the key bytes
#   key         the keys, UTF-8, 1 to 1024 bytes each, sorted, each once
#   name        the names, each stored once, and the links' targets
#   range       ranges of 24 bytes (key u32, zero u32, offset u64, length
#               u64): what to read of each key, merged across small gaps
#
# `TreeListV2.open(bytes)` checks the size, the magic, the version, the required
# flags, the sections, the counts, every key and every range; `build` walks
# the entries once (`walk.mojo`), handing the caller the span of each new
# digest as its file is checked, and then hashes the directories into the
# records `tstr_codec.build_tree` makes of the same tree.
# =============================================================================

from std.collections import Set

from tstr_codec import (
    BlobSource,
    BuiltFile,
    BuiltRecord,
    BuiltTree,
    ChildKind,
    FolderChild,
    FolderRecord,
    TreeDigest,
    TreeLimits,
)

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.list_v1 import MAX_TREE_LIST_BYTES, _too_large
from tstree_codec.util import (
    _digest_at,
    _hex,
    _is_utf8,
    _le_u16,
    _le_u32,
    _le_u64,
    _quoted,
    _text,
)
from tstree_codec.walk import (
    ListSpan,
    SpanSink,
    _Format,
    _KIND_DIR,
    _KIND_FILE,
    _RECORD_LEN,
    _SPANS_PER_DIGEST,
    _Shape,
    _Walk,
    _tree_refused,
)


comptime TREE_LIST_V2_MAGIC: StaticString = "TSTREE\0\0"
"""The first 8 bytes of a version 2 tree list."""
comptime MAX_KEY_BYTES: Int = 1024
"""The longest key of a version 2 or an L2 list, in bytes: the bound of an
object key."""

comptime _HEADER_LEN: Int = 64
comptime _RANGE_LEN: Int = 24
comptime _MAJOR: UInt16 = 1
comptime _SECTION_NAMES: List[StaticString] = [
    "entry",
    "sha256",
    "key offset",
    "key",
    "name",
    "range",
]
"""The name of each section, in the order of the header and the object."""


def is_tree_list_v2(bytes: Span[UInt8, _]) -> Bool:
    """Whether `bytes` begin with the magic of a version 2 tree list: what
    tells the two versions apart, since a version 1 list begins with `{`."""
    var magic = TREE_LIST_V2_MAGIC.as_bytes()
    if len(bytes) < len(magic):
        return False
    for i in range(len(magic)):
        if bytes[i] != magic[i]:
            return False
    return True


@fieldwise_init
struct ListRange(Equatable, ImplicitlyCopyable, Writable):
    """A range of a pack the writer says the tree reads: a hint, checked only
    to be in bounds. It writes `key offset+len`."""

    var key: UInt32
    """The number of the key of the pack."""
    var offset: UInt64
    """The first byte."""
    var len: UInt64
    """The number of bytes, above 0."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.key == other.key
            and self.offset == other.offset
            and self.len == other.len
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.key, " ", self.offset, "+", self.len)


def _header_error(refusal: TstreeRefusal, index: Int, fault: String) -> TstreeError:
    return TstreeError(refusal, index, "tree list header: " + fault)


def _key_error(refusal: TstreeRefusal, index: Int, fault: String) -> TstreeError:
    return TstreeError(
        refusal, index, "tree list key " + String(index) + ": " + fault
    )


struct TreeListV2[o: ImmOrigin](Movable):
    """A version 2 tree list, its header, keys and ranges checked, over the
    bytes of the object (a `List`, or a `ByteView` of a mapping through its
    span): nothing is copied but the keys."""

    var _entries: Span[UInt8, Self.o]
    var _digests: Span[UInt8, Self.o]
    var _names: Span[UInt8, Self.o]
    var _ranges: Span[UInt8, Self.o]
    var _keys: List[String]

    def __init__(
        out self,
        *,
        _entries: Span[UInt8, Self.o],
        _digests: Span[UInt8, Self.o],
        _names: Span[UInt8, Self.o],
        _ranges: Span[UInt8, Self.o],
        var _keys: List[String],
    ):
        """Holds sections `open` has checked; use `open`."""
        self._entries = _entries
        self._digests = _digests
        self._names = _names
        self._ranges = _ranges
        self._keys = _keys^

    # A static `open` rather than a raising constructor: Mojo 1.2 crashes
    # compiling a call to a typed-raising constructor of a struct with an
    # origin parameter (a struct `S[o: ImmOrigin]` whose `__init__` is
    # `raises E` reproduces it with no other code).
    @staticmethod
    def open(bytes: Span[UInt8, Self.o]) raises TstreeError -> Self:
        """Opens the list in `bytes`: checks the size, the magic, the
        version, the required flags, that the sections are aligned, in order
        and within the object, the counts, every key and every range. The
        entries are checked by `build`, as it walks them."""
        if len(bytes) > MAX_TREE_LIST_BYTES:
            raise _too_large(len(bytes))
        if not is_tree_list_v2(bytes):
            raise TstreeError(
                TstreeRefusal.BAD_MAGIC,
                -1,
                "not a version 2 tree list: bad magic",
            )
        if len(bytes) < _HEADER_LEN:
            raise _header_error(TstreeRefusal.HEADER_TRUNCATED, -1, "truncated")
        var major = _le_u16(bytes, 8)
        if major != _MAJOR:
            raise TstreeError(
                TstreeRefusal.UNSUPPORTED_VERSION,
                -1,
                "unsupported tree list version " + String(major),
            )
        var flags = _le_u32(bytes, 12)
        if flags != 0:
            raise _header_error(
                TstreeRefusal.REQUIRED_FLAGS,
                -1,
                "unknown required flags 0x" + _hex(UInt64(flags)),
            )
        var names = materialize[_SECTION_NAMES]()
        var starts = List[Int](capacity=6)
        var ends = List[Int](capacity=6)
        var counts = List[Int](capacity=6)
        var previous_end = _HEADER_LEN
        for at in range(6):
            var offset = Int(_le_u32(bytes, 16 + 8 * at))
            var count = Int(_le_u32(bytes, 20 + 8 * at))
            # A count and an offset are below 2^32 and a section is at most
            # 32 bytes a count: no sum or product overflows an Int.
            var length = count * _RECORD_LEN
            if at == 2:
                length = (count + 1) * 4
            elif at == 3 or at == 4:
                length = count
            elif at == 5:
                length = count * _RANGE_LEN
            var section = String(names[at])
            if offset % 8 != 0:
                raise _header_error(
                    TstreeRefusal.MISALIGNED,
                    at,
                    "the " + section + " section is not 8-byte aligned",
                )
            if offset < previous_end:
                raise _header_error(
                    TstreeRefusal.OVERLAP,
                    at,
                    "the " + section + " section overlaps the one before it",
                )
            if offset + length > len(bytes):
                raise _header_error(
                    TstreeRefusal.PAST_END,
                    at,
                    "the " + section + " section is past the end",
                )
            starts.append(offset)
            ends.append(offset + length)
            counts.append(count)
            previous_end = offset + length
        if counts[0] == 0:
            raise _header_error(
                TstreeRefusal.ENTRY_COUNT, -1, "bad entry count 0"
            )
        if counts[1] != counts[0]:
            raise _header_error(
                TstreeRefusal.DIGEST_COUNT,
                -1,
                String(counts[1]) + " digests for another count of entries",
            )
        var list = Self(
            _entries=bytes[starts[0] : ends[0]],
            _digests=bytes[starts[1] : ends[1]],
            _names=bytes[starts[4] : ends[4]],
            _ranges=bytes[starts[5] : ends[5]],
            _keys=_keys_of(bytes[starts[2] : ends[2]], bytes[starts[3] : ends[3]]),
        )
        for index in range(counts[5]):
            if not list._range(index):
                raise TstreeError(
                    TstreeRefusal.RANGE,
                    index,
                    "tree list range "
                    + String(index)
                    + ": no such key, empty, or past 2^64",
                )
        return list^

    def len(self) -> Int:
        """How many entries the list has, the root included."""
        return len(self._entries) // _RECORD_LEN

    def is_empty(self) -> Bool:
        """Whether the list has nothing but the root."""
        return self.len() == 1

    def keys(self) -> List[String]:
        """The keys of the objects that hold the files' bytes, which a span
        or a range names by its number."""
        return self._keys.copy()

    def ranges(self) -> List[ListRange]:
        """The ranges of the packs the writer says the tree reads, in the
        order of the list: a hint of what to read, merged across small gaps,
        checked to name a key and to be in bounds, and nothing more."""
        var out = List[ListRange]()
        for index in range(len(self._ranges) // _RANGE_LEN):
            var range = self._range(index)
            if range:
                out.append(range.value())
        return out^

    def _range(self, index: Int) -> Optional[ListRange]:
        """Range `index`, if it names a key, is not empty and ends within 64
        bits."""
        var at = index * _RANGE_LEN
        var key = _le_u32(self._ranges, at)
        var offset = _le_u64(self._ranges, at + 8)
        var length = _le_u64(self._ranges, at + 16)
        if Int(key) >= len(self._keys) or length == 0:
            return None
        if offset > UInt64.MAX - length:
            return None
        return ListRange(key, offset, length)

    def _walk(
        self, format: _Format
    ) -> _Walk[Self.o, Self.o, Self.o, ImmStaticOrigin]:
        return _Walk(
            self._entries,
            self._digests,
            self._names,
            Span[UInt8, ImmStaticOrigin](),
            format,
        )

    def _check[
        S: SpanSink
    ](
        self, limits: TreeLimits, spans: Int, mut sink: S
    ) raises TstreeError -> _Shape:
        """The walk under `limits`, handing `sink` the spans `spans` asks
        for."""
        var walk = self._walk(_Format(False, len(self._keys), spans))
        return walk.run(Optional(limits), sink)

    def build[
        S: SpanSink
    ](self, limits: TreeLimits, mut sink: S) raises TstreeError -> BuiltTree:
        """Walks the entries once and makes the tree of them: each file of
        size above 0 whose digest the walk has not met before hands `sink`
        its span, as soon as the file is checked; then the directories are
        hashed, from the last to the root, into the records the tree store
        keeps, each distinct record once. The files of the result are in the
        order of the list; a file of size 0 has no source. The spans handed
        out before a refusal are not taken back."""
        _ = self._check(limits, _SPANS_PER_DIGEST, sink)
        return self._finish()

    def _finish(self) raises TstreeError -> BuiltTree:
        var walk = self._walk(_Format(False, len(self._keys), 0))
        var count = self.len()
        var digests = List[TreeDigest](length=count, fill=TreeDigest())
        var records = List[BuiltRecord]()
        var seen = Set[String]()
        for k in range(count):
            var dir = count - 1 - k
            var record = walk.record(dir)
            if record.kind != _KIND_DIR:
                continue
            var first = Int(record.x)
            var children = List[FolderChild](capacity=Int(record.a))
            for index in range(first, first + Int(record.a)):
                var child = walk.record(index)
                var name = walk.name(child)
                if child.kind == _KIND_DIR:
                    children.append(FolderChild.dir(name^, digests[index]))
                elif child.kind == _KIND_FILE:
                    # The record's twelve bits of mode are at most 07777.
                    children.append(
                        FolderChild(
                            ChildKind.FILE,
                            name^,
                            child.mode,
                            child.b,
                            _digest_at(self._digests, index * _RECORD_LEN),
                            String(),
                        )
                    )
                else:
                    var start = Int(child.a)
                    children.append(
                        FolderChild.symlink(
                            name^,
                            _text(self._names[start : start + Int(child.b)]),
                        )
                    )
            # A record holds at most `tstr_codec.MAX_DIR_ENTRIES` children; a
            # directory of more, which only a caller's limit above that lets
            # through the walk, is refused `DIRECTORY_TOO_LARGE`. The walk
            # checked everything else a record refuses.
            var folder: FolderRecord
            try:
                folder = FolderRecord(record.mode, children^)
            except:
                raise _tree_refused(
                    TstreeRefusal.DIRECTORY_TOO_LARGE,
                    "directory too large at " + _quoted(walk.path(dir)),
                )
            var digest = folder.digest()
            digests[dir] = digest
            var key = digest.hex()
            if key not in seen:
                seen.add(key^)
                records.append(BuiltRecord(digest, folder^))
        var paths = List[String](length=count, fill=String())
        var files = List[BuiltFile]()
        for dir in range(count):
            var record = walk.record(dir)
            if record.kind != _KIND_DIR:
                continue
            var first = Int(record.x)
            for index in range(first, first + Int(record.a)):
                var child = walk.record(index)
                var path = walk.name(child)
                if dir != 0:
                    path = paths[dir] + "/" + path.copy()
                if child.kind == _KIND_DIR:
                    paths[index] = path^
                elif child.kind == _KIND_FILE:
                    var source = Optional[BlobSource](None)
                    if child.b > 0:
                        source = BlobSource(self._keys[Int(child.x)], child.a)
                    files.append(
                        BuiltFile(
                            path^,
                            _digest_at(self._digests, index * _RECORD_LEN),
                            child.b,
                            source,
                        )
                    )
        return BuiltTree(digests[0], records^, files^)


def _keys_length() -> TstreeError:
    return _header_error(
        TstreeRefusal.KEYS_LENGTH,
        -1,
        "the key offsets do not end at the end of the keys",
    )


def _keys_of(
    offsets: Span[UInt8, _], blob: Span[UInt8, _]
) raises TstreeError -> List[String]:
    """The keys of the key offsets `offsets` into `blob`: each 1 to
    `MAX_KEY_BYTES` bytes of UTF-8, the first at 0, the last ending at the
    end of `blob`."""
    var count = len(offsets) // 4 - 1
    if _le_u32(offsets, 0) != 0:
        raise _key_error(TstreeRefusal.KEY_START, 0, "does not begin at 0")
    var keys = List[String](capacity=count)
    for index in range(count):
        var start = Int(_le_u32(offsets, index * 4))
        var end = Int(_le_u32(offsets, index * 4 + 4))
        if end <= start:
            raise _key_error(TstreeRefusal.KEY_EMPTY, index, "empty")
        if end - start > MAX_KEY_BYTES:
            raise _key_error(TstreeRefusal.KEY_TOO_LONG, index, "over 1024 bytes")
        if end > len(blob):
            raise _keys_length()
        var raw = blob[start:end]
        if not _is_utf8(raw):
            raise _key_error(TstreeRefusal.KEY_NOT_UTF8, index, "not UTF-8")
        keys.append(_text(raw))
    if Int(_le_u32(offsets, count * 4)) != len(blob):
        raise _keys_length()
    return keys^

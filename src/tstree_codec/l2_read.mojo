# =============================================================================
# tstree_codec/l2_read.mojo — the L2 tree list (`TSL2TREE`): the entries of a
# version 2 list with each file's pack and the SHA-256 of every 1 MiB cell
# of every pack, checked once at open and then read in place.
# =============================================================================
#
# The format is tierstore's (`crates/tierstore-list/src/layout.rs`, `open.rs`
# and `read.rs` of komira-ai/tierstore). All numbers are little-endian:
#
#   header  192 bytes or more (its length a multiple of 8): magic
#           `TSL2TREE`, major u16 (1), minor u16 (ignored), required flags
#           u32 (0), header length u32, cell digest u8 (1, SHA-256), cell
#           shift u8 (20), 2 zero bytes, the tree id (the SHA-256 of the
#           version 2 list it was made from) at 24, then for each of the
#           eight sections an offset u64 and a count u64 at 56, and the
#           CRC-32C of the header (its own 4 bytes as zero) at 188
#   entry, sha256, name, range   as version 2, a range naming a pack
#   pack    48 bytes each: key offset u32, key length u32, size u64, first
#           cell u64, cell count u32, cell shift u8 (20), flags u8, 2 zero
#           bytes, upload part size u64, 8 zero bytes
#   cell    32-byte SHA-256 of each 1 MiB cell of each pack, the last short
#   key     the packs' keys, sorted, each once
#   extension  records of a tag u32 and a length u32, then the bytes padded
#           to 8; a tag with bit 31 set is required
#
# `TreeListL2.open(bytes)` checks the header (its CRC before anything it holds),
# the packs, the ranges, the extensions and the entries (`walk.mojo`, with
# no limits); `open_sidecar` checks too that the list is of the tree asked
# for and that the version 2 list it holds, its projection, hashes to that
# tree id. A pack's root is the SHA-256 of `TSPACK1`, its size, the cell
# shift and its cells: computed by each call, not kept.
# =============================================================================

from crypto import Sha256
from hashing import crc32c, crc32c_append
from tstr_codec import TreeDigest

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.l2_types import (
    L2Shape,
    Node,
    NodeRange,
    PackRange,
    PackRecord,
)
from tstree_codec.list_v2 import MAX_KEY_BYTES, TREE_LIST_V2_MAGIC
from tstree_codec.util import (
    _align8,
    _compare,
    _digest_at,
    _hex,
    _hex8,
    _is_utf8,
    _le_u16,
    _le_u32,
    _le_u64,
    _put_u16,
    _put_u32,
    _text,
)
from tstree_codec.walk import (
    NoSpans,
    _Format,
    _KIND_DIR,
    _KIND_FILE,
    _RECORD_LEN,
    _Record,
    _SPANS_NONE,
    _Walk,
)


comptime L2_MAGIC: StaticString = "TSL2TREE"
"""The first 8 bytes of an L2 tree list."""
comptime L2_HEADER_LEN: Int = 192
"""The length of the header this release writes, and the least a reader
reads."""
comptime CELL_SHIFT: UInt8 = 20
"""The cells of a pack are 2^20 bytes, the last short."""
comptime CELL_BYTES: UInt64 = 1 << 20
"""The bytes of a cell."""
comptime CELL_DIGEST_SHA256: UInt8 = 1
"""The cell digest function: SHA-256."""
comptime EXTENSION_REQUIRED: UInt32 = 1 << 31
"""The bit of an extension tag a reader that does not know the tag
refuses."""
comptime PACK_FULLY_COVERED: UInt8 = 1
"""A pack flag: the files of the list cover the whole pack, with no gap."""
comptime PACK_SHARED: UInt8 = 2
"""A pack flag: the pack is shared with other trees."""

comptime _PACK_LEN: Int = 48
comptime _RANGE_LEN: Int = 24
comptime _CRC_AT: Int = 188
comptime _SECTIONS_AT: Int = 56
comptime _MAJOR: UInt16 = 1
comptime _PACK_ROOT_PREFIX: StaticString = "TSPACK1"
comptime _SECTION_NAMES: List[StaticString] = [
    "entry",
    "sha256",
    "pack",
    "cell",
    "key",
    "name",
    "range",
    "extension",
]
comptime _SECTION_UNITS: List[Int] = [32, 32, 48, 32, 1, 1, 24, 1]
comptime _ENTRIES = 0
comptime _DIGESTS = 1
comptime _PACKS = 2
comptime _CELLS = 3
comptime _KEYS = 4
comptime _NAMES = 5
comptime _RANGES = 6
comptime _EXTENSIONS = 7


# --- the refusals ------------------------------------------------------------


def _unsupported(refusal: TstreeRefusal, reason: String) -> TstreeError:
    return TstreeError(refusal, -1, "tree list not supported: " + reason)


def _l2(refusal: TstreeRefusal, index: Int, fault: String) -> TstreeError:
    return TstreeError(refusal, index, "tree list L2: " + fault)


def _header(refusal: TstreeRefusal, index: Int, fault: String) -> TstreeError:
    return _l2(refusal, index, "header: " + fault)


def _pack(refusal: TstreeRefusal, index: Int, fault: String) -> TstreeError:
    return _l2(refusal, index, "pack " + String(index) + ": " + fault)


def _extension(
    refusal: TstreeRefusal, at: Int, fault: String
) -> TstreeError:
    return _l2(refusal, at, "extension at byte " + String(at) + ": " + fault)


def _starts_with(bytes: Span[UInt8, _], prefix: StaticString) -> Bool:
    var p = prefix.as_bytes()
    if len(bytes) < len(p):
        return False
    for i in range(len(p)):
        if bytes[i] != p[i]:
            return False
    return True


def _header_crc(header: Span[UInt8, _]) -> UInt32:
    """The CRC-32C of `header` with its own 4 bytes at 188 as zero."""
    var zero = List[UInt8](length=4, fill=0)
    var crc = crc32c(header[0:_CRC_AT])
    crc = crc32c_append(crc, Span(zero))
    return crc32c_append(crc, header[_CRC_AT + 4 : len(header)])


def _cells_of(size: UInt64) -> UInt64:
    """The number of cells of a pack of `size` bytes."""
    return size // CELL_BYTES + UInt64(1 if size % CELL_BYTES != 0 else 0)


# --- the list ----------------------------------------------------------------


struct TreeListL2[o: ImmOrigin](Movable):
    """An L2 tree list over its bytes (a `List`, or a `ByteView` of a
    mapping through its span), checked once at open and then read in
    place."""

    var _bytes: Span[UInt8, Self.o]
    var _starts: List[Int]
    var _ends: List[Int]
    var _counts: List[Int]
    var _shape: L2Shape

    def __init__(out self, *, _bytes: Span[UInt8, Self.o]):
        """Holds `_bytes` before `open` checks them; use `open`."""
        self._bytes = _bytes
        self._starts = List[Int](capacity=8)
        self._ends = List[Int](capacity=8)
        self._counts = List[Int](capacity=8)
        self._shape = L2Shape(0, 0, 0, 0, 0, 0)

    # A static `open` rather than a raising constructor, as `TreeListV2.open`
    # (Mojo 1.2 crashes compiling a call to a typed-raising constructor of a
    # struct with an origin parameter).
    @staticmethod
    def open(bytes: Span[UInt8, Self.o]) raises TstreeError -> Self:
        """Opens the list in `bytes`: the header, the packs, the ranges, the
        extensions and the entries, in that order. The tree id is not
        checked (`check_tree_id`, `open_sidecar`)."""
        var list = Self(_bytes=bytes)
        list._open_header()
        list._open_packs()
        list._open_ranges()
        list._open_extensions()
        var walk = list._walk()
        var sink = NoSpans()
        var shape = walk.run(None, sink)
        list._shape = L2Shape(
            UInt32(shape.entries),
            UInt32(shape.files),
            shape.file_bytes,
            UInt32(shape.max_depth),
            UInt32(shape.max_children),
            shape.path_bytes,
        )
        return list^

    def _open_header(mut self) raises TstreeError:
        var bytes = self._bytes
        if not _starts_with(bytes, L2_MAGIC):
            if _starts_with(bytes, "{") or _starts_with(
                bytes, TREE_LIST_V2_MAGIC
            ):
                raise _unsupported(TstreeRefusal.V1_LIST, "v1_list")
            raise _l2(TstreeRefusal.BAD_MAGIC, -1, "bad magic")
        if len(bytes) < L2_HEADER_LEN:
            raise _header(TstreeRefusal.HEADER_TRUNCATED, -1, "truncated")
        if _le_u16(bytes, 8) != _MAJOR:
            raise _unsupported(
                TstreeRefusal.UNKNOWN_LIST_VERSION, "unknown_version"
            )
        var header_len = Int(_le_u32(bytes, 16))
        if (
            header_len < L2_HEADER_LEN
            or header_len % 8 != 0
            or header_len > len(bytes)
        ):
            raise _header(
                TstreeRefusal.HEADER_LENGTH,
                -1,
                "bad header length " + String(header_len),
            )
        var stored = _le_u32(bytes, _CRC_AT)
        var computed = _header_crc(bytes[0:header_len])
        if stored != computed:
            raise _header(
                TstreeRefusal.CRC,
                -1,
                "crc32c 0x"
                + _hex8(computed)
                + ", the header says 0x"
                + _hex8(stored),
            )
        var flags = _le_u32(bytes, 12)
        if flags != 0:
            raise _header(
                TstreeRefusal.REQUIRED_FLAGS,
                -1,
                "unknown required flags 0x" + _hex(UInt64(flags)),
            )
        if bytes[20] != CELL_DIGEST_SHA256:
            raise _unsupported(
                TstreeRefusal.UNKNOWN_CELL_DIGEST, "unknown_cell_digest"
            )
        if bytes[21] != CELL_SHIFT:
            raise _header(
                TstreeRefusal.CELL_SHIFT,
                -1,
                "default cell shift " + String(bytes[21]) + ", not 20",
            )
        var names = materialize[_SECTION_NAMES]()
        var units = materialize[_SECTION_UNITS]()
        var previous_end = UInt64(header_len)
        for at in range(8):
            var offset = _le_u64(bytes, _SECTIONS_AT + 16 * at)
            var count = _le_u64(bytes, _SECTIONS_AT + 16 * at + 8)
            var section = String(names[at])
            if offset % 8 != 0:
                raise _header(
                    TstreeRefusal.MISALIGNED,
                    at,
                    "the " + section + " section is not 8-byte aligned",
                )
            if offset < previous_end:
                raise _header(
                    TstreeRefusal.OVERLAP,
                    at,
                    "the " + section + " section overlaps the one before it",
                )
            if count > UInt64(UInt32.MAX):
                raise _header(
                    TstreeRefusal.TOO_MANY,
                    at,
                    "the "
                    + section
                    + " section has more than 2^32 - 1 records or bytes",
                )
            # A count below 2^32 of units of at most 48 bytes fits.
            var length = count * UInt64(units[at])
            if offset > UInt64(len(bytes)) or length > UInt64(len(bytes)) - offset:
                raise _header(
                    TstreeRefusal.PAST_END,
                    at,
                    "the " + section + " section is past the end",
                )
            self._starts.append(Int(offset))
            self._ends.append(Int(offset + length))
            self._counts.append(Int(count))
            previous_end = offset + length
        if self._counts[_ENTRIES] == 0:
            raise _header(TstreeRefusal.ENTRY_COUNT, -1, "no entries")
        if self._counts[_DIGESTS] != self._counts[_ENTRIES]:
            raise _header(
                TstreeRefusal.DIGEST_COUNT,
                -1,
                String(self._counts[_DIGESTS])
                + " digests for another count of entries",
            )
        if self._counts[_EXTENSIONS] % 8 != 0:
            raise _header(
                TstreeRefusal.EXTENSION_LENGTH,
                -1,
                "an extension section of "
                + String(self._counts[_EXTENSIONS])
                + " bytes, not a multiple of 8",
            )

    def _section(self, at: Int) -> Span[UInt8, Self.o]:
        return self._bytes[self._starts[at] : self._ends[at]]

    def _open_packs(self) raises TstreeError:
        var keys = self._section(_KEYS)
        var records = self._section(_PACKS)
        var key_end = 0
        var previous_at = 0
        var previous_len = 0
        var cell_next = UInt64(0)
        for index in range(self._counts[_PACKS]):
            var at = index * _PACK_LEN
            var key_off = Int(_le_u32(records, at))
            var key_len = Int(_le_u32(records, at + 4))
            if key_off != key_end:
                raise _pack(
                    TstreeRefusal.PACK_KEY_START,
                    index,
                    "its key does not begin where the one before it ends",
                )
            if key_len == 0 or key_len > MAX_KEY_BYTES:
                raise _pack(
                    TstreeRefusal.PACK_KEY_LENGTH,
                    index,
                    "a key of " + String(key_len) + " bytes, not 1 to 1024",
                )
            if key_off + key_len > len(keys):
                raise _pack(
                    TstreeRefusal.PACK_KEY_BOUNDS,
                    index,
                    "its key is past the end of the keys",
                )
            var key = keys[key_off : key_off + key_len]
            if not _is_utf8(key):
                raise _pack(
                    TstreeRefusal.PACK_KEY_NOT_UTF8,
                    index,
                    "its key is not UTF-8",
                )
            var before = keys[previous_at : previous_at + previous_len]
            if index > 0 and _compare(before, key) >= 0:
                raise _pack(
                    TstreeRefusal.PACK_KEY_NOT_ASCENDING,
                    index,
                    "its key does not sort after the one before it",
                )
            var size = _le_u64(records, at + 8)
            if size == 0:
                raise _pack(TstreeRefusal.PACK_EMPTY, index, "size 0")
            var shift = records[at + 28]
            if shift != CELL_SHIFT:
                raise _pack(
                    TstreeRefusal.PACK_CELL_SHIFT,
                    index,
                    "cell shift " + String(shift) + ", not 20",
                )
            var count = _le_u32(records, at + 24)
            var expected = _cells_of(size)
            if UInt64(count) != expected:
                raise _pack(
                    TstreeRefusal.PACK_CELL_COUNT,
                    index,
                    String(count) + " cells, its size has " + String(expected),
                )
            var first = _le_u64(records, at + 16)
            if first != cell_next:
                raise _pack(
                    TstreeRefusal.PACK_CELL_FIRST,
                    index,
                    "first cell "
                    + String(first)
                    + ", the packs before it end at "
                    + String(cell_next),
                )
            cell_next += UInt64(count)
            key_end = key_off + key_len
            previous_at = key_off
            previous_len = key_len
        if key_end != len(keys):
            raise _l2(
                TstreeRefusal.KEYS_LENGTH,
                -1,
                "the keys do not end where the last pack's key ends",
            )
        var cells = UInt64(self._counts[_CELLS])
        if cells != cell_next:
            raise _l2(
                TstreeRefusal.CELL_TOTAL,
                -1,
                String(cells) + " cells for packs of " + String(cell_next),
            )

    def _pack_size(self, pack: Int) -> UInt64:
        return _le_u64(self._section(_PACKS), pack * _PACK_LEN + 8)

    def _open_ranges(self) raises TstreeError:
        var ranges = self._section(_RANGES)
        for index in range(self._counts[_RANGES]):
            var at = index * _RANGE_LEN
            var pack = Int(_le_u32(ranges, at))
            var offset = _le_u64(ranges, at + 8)
            var length = _le_u64(ranges, at + 16)
            var valid = (
                pack < self._counts[_PACKS]
                and length > 0
                and offset <= UInt64.MAX - length
            )
            if not valid or offset + length > self._pack_size(pack):
                raise _l2(
                    TstreeRefusal.RANGE,
                    index,
                    "range "
                    + String(index)
                    + ": no such pack, empty, or past the end of its pack",
                )

    def _open_extensions(self) raises TstreeError:
        var section = self._section(_EXTENSIONS)
        var at = 0
        while at < len(section):
            var tag = _le_u32(section, at)
            var length = Int(_le_u32(section, at + 4))
            if at + 8 + _align8(length) > len(section):
                raise _extension(
                    TstreeRefusal.EXTENSION_TRUNCATED, at, "truncated"
                )
            if tag & EXTENSION_REQUIRED != 0:
                raise _extension(
                    TstreeRefusal.EXTENSION_REQUIRED,
                    at,
                    "unknown required tag 0x" + _hex(UInt64(tag)),
                )
            at += 8 + _align8(length)

    def _walk(
        self,
    ) -> _Walk[Self.o, Self.o, Self.o, Self.o]:
        return _Walk(
            self._section(_ENTRIES),
            self._section(_DIGESTS),
            self._section(_NAMES),
            self._section(_PACKS),
            _Format(True, 0, _SPANS_NONE),
        )

    # --- reads --------------------------------------------------------------

    def tree_id(self) -> TreeDigest:
        """The tree id the header holds: the SHA-256 of the version 2 list
        the L2 list was made from."""
        return _digest_at(self._bytes, 24)

    def shape(self) -> L2Shape:
        """What the walk at open learnt of the tree."""
        return self._shape

    def len(self) -> Int:
        """How many entries, the root included."""
        return self._counts[_ENTRIES]

    def is_empty(self) -> Bool:
        """Whether the list has nothing but the root."""
        return self.len() == 1

    def bytes(self) -> Span[UInt8, Self.o]:
        """The bytes of the list."""
        return self._bytes

    def _record(self, index: UInt64) -> Optional[_Record]:
        if index >= UInt64(self.len()):
            return None
        return _Record.of(self._section(_ENTRIES), Int(index) * _RECORD_LEN)

    def _name_of(self, record: _Record) -> Span[UInt8, Self.o]:
        # The walk checked every name to be UTF-8 within the names.
        var start = Int(record.name_off)
        return self._section(_NAMES)[start : start + Int(record.name_len)]

    def node(self, index: UInt64) -> Optional[Node]:
        """Node `index`; none past the last."""
        var found = self._record(index)
        if not found:
            return None
        var record = found.value()
        var name = _text(self._name_of(record))
        var parent = UInt64(record.parent)
        if record.kind == _KIND_DIR:
            return Node.dir(
                parent, name^, record.mode, UInt64(record.x), record.a
            )
        if record.kind == _KIND_FILE:
            if record.b == 0:
                return Node.file(parent, name^, record.mode, None, 0, 0)
            return Node.file(
                parent, name^, record.mode, record.x, record.a, record.b
            )
        # The walk checked every link's target to be UTF-8 within the names.
        var start = Int(record.a)
        var target = _text(self._section(_NAMES)[start : start + Int(record.b)])
        var node = Node.symlink(parent, name^, target^)
        node.mode = record.mode
        return node^

    def children(self, dir: UInt64) -> Optional[NodeRange]:
        """The children of directory `dir`; none for any other node."""
        var found = self._record(dir)
        if not found or found.value().kind != _KIND_DIR:
            return None
        var first = UInt64(found.value().x)
        return NodeRange(first, first + found.value().a)

    def file_sha256(self, index: UInt64) -> Optional[TreeDigest]:
        """The SHA-256 of file `index`'s contents; none for any other
        node."""
        var found = self._record(index)
        if not found or found.value().kind != _KIND_FILE:
            return None
        return _digest_at(self._section(_DIGESTS), Int(index) * _RECORD_LEN)

    def pack_count(self) -> UInt32:
        """How many packs."""
        return UInt32(self._counts[_PACKS])

    def _pack_at(self, pack: UInt32) -> Optional[Int]:
        """Where pack `pack`'s record is in PACKS; none past the last."""
        if Int(pack) >= self._counts[_PACKS]:
            return None
        return Int(pack) * _PACK_LEN

    def pack_key(self, pack: UInt32) -> Optional[String]:
        """Pack `pack`'s key; none past the last."""
        var at = self._pack_at(pack)
        if not at:
            return None
        var records = self._section(_PACKS)
        var start = Int(_le_u32(records, at.value()))
        var length = Int(_le_u32(records, at.value() + 4))
        # The open checked every key to be UTF-8 within the keys.
        return _text(self._section(_KEYS)[start : start + length])

    def upload_part_size(self, pack: UInt32) -> Optional[UInt64]:
        """The part size pack `pack` was uploaded in; none past the last."""
        var at = self._pack_at(pack)
        if not at:
            return None
        return _le_u64(self._section(_PACKS), at.value() + 32)

    def pack_record(self, pack: UInt32) -> Optional[PackRecord]:
        """Pack `pack`'s record; none past the last."""
        var at = self._pack_at(pack)
        if not at:
            return None
        var records = self._section(_PACKS)
        var a = at.value()
        return PackRecord(
            self.pack_key(pack).value(),
            _le_u64(records, a + 8),
            _le_u64(records, a + 16),
            _le_u32(records, a + 24),
            records[a + 28],
            records[a + 29],
        )

    def _pack_cells(self, pack: UInt32) -> Optional[Span[UInt8, Self.o]]:
        var at = self._pack_at(pack)
        if not at:
            return None
        var records = self._section(_PACKS)
        # The open checked every pack's cells to lie within CELLS.
        var first = Int(_le_u64(records, at.value() + 16))
        var count = Int(_le_u32(records, at.value() + 24))
        return self._section(_CELLS)[
            first * _RECORD_LEN : (first + count) * _RECORD_LEN
        ]

    def cell_digest(self, pack: UInt32, cell: UInt32) -> Optional[TreeDigest]:
        """The SHA-256 of cell `cell` of pack `pack`; none past either's
        last."""
        var cells = self._pack_cells(pack)
        if not cells:
            return None
        var at = Int(cell) * _RECORD_LEN
        if at + _RECORD_LEN > len(cells.value()):
            return None
        return _digest_at(cells.value(), at)

    def pack_root(self, pack: UInt32) -> Optional[TreeDigest]:
        """The root of pack `pack`: `pack_root_of` its size and cells; none
        past the last."""
        var cells = self._pack_cells(pack)
        if not cells:
            return None
        return pack_root_of(self._pack_size(Int(pack)), cells.value())

    def ranges(self) -> List[PackRange]:
        """The ranges of the packs the writer says the tree reads."""
        var section = self._section(_RANGES)
        var out = List[PackRange](capacity=self._counts[_RANGES])
        for index in range(self._counts[_RANGES]):
            var at = index * _RANGE_LEN
            out.append(
                PackRange(
                    _le_u32(section, at),
                    _le_u64(section, at + 8),
                    _le_u64(section, at + 16),
                )
            )
        return out^

    def dir_lookup(self, dir: UInt64, name: Span[UInt8, _]) -> Optional[UInt64]:
        """The child of directory `dir` named `name`, by a binary search of
        its children (which the walk checked to be within the entries,
        sorted); none when there is none or `dir` is not a directory."""
        var children = self.children(dir)
        if not children:
            return None
        var low = children.value().start
        var high = children.value().end
        while low < high:
            var middle = low + (high - low) // 2
            var record = _Record.of(
                self._section(_ENTRIES), Int(middle) * _RECORD_LEN
            )
            var order = _compare(self._name_of(record), name)
            if order < 0:
                low = middle + 1
            elif order > 0:
                high = middle
            else:
                return middle
        return None

    # --- the version 2 list it holds ----------------------------------------

    def _projection_header(self) -> List[UInt8]:
        """The 64-byte header of the projection, then the key offsets: the
        two pieces the projection makes that are not sections of the L2
        list."""
        var packs = self._counts[_PACKS]
        var offsets = List[UInt8](capacity=(packs + 1) * 4)
        _put_u32(offsets, 0)
        var records = self._section(_PACKS)
        for index in range(packs):
            var at = index * _PACK_LEN
            _put_u32(offsets, _le_u32(records, at) + _le_u32(records, at + 4))
        return offsets^

    def _project[W: _Put](self, mut put: W):
        """Writes the version 2 list the L2 list holds, piece by piece."""
        var offsets = self._projection_header()
        var lengths: List[Int] = [
            self._ends[_ENTRIES] - self._starts[_ENTRIES],
            self._ends[_DIGESTS] - self._starts[_DIGESTS],
            len(offsets),
            self._ends[_KEYS] - self._starts[_KEYS],
            self._ends[_NAMES] - self._starts[_NAMES],
            self._ends[_RANGES] - self._starts[_RANGES],
        ]
        var counts: List[Int] = [
            self._counts[_ENTRIES],
            self._counts[_DIGESTS],
            self._counts[_PACKS],
            self._counts[_KEYS],
            self._counts[_NAMES],
            self._counts[_RANGES],
        ]
        var header = List[UInt8](capacity=64)
        header.extend(TREE_LIST_V2_MAGIC.as_bytes())
        _put_u16(header, 1)
        _put_u16(header, 0)
        _put_u32(header, 0)
        var places = List[Int](capacity=6)
        var at = 64
        for i in range(6):
            places.append(_align8(at))
            at = places[i] + lengths[i]
            # A version 2 list is at most 256 MiB: an offset past 32 bits is
            # no version 2 list, and its cut value makes a digest no key
            # names.
            _put_u32(header, UInt32(places[i] & 0xFFFFFFFF))
            _put_u32(header, UInt32(counts[i]))
        put.put(Span(header))
        var zero = List[UInt8](length=8, fill=0)
        var sections: List[Int] = [_ENTRIES, _DIGESTS, -1, _KEYS, _NAMES, _RANGES]
        at = 64
        for i in range(6):
            put.put(Span(zero)[0 : places[i] - at])
            if sections[i] < 0:
                put.put(Span(offsets))
            else:
                put.put(self._section(sections[i]))
            at = places[i] + lengths[i]

    def projection(self) -> List[UInt8]:
        """The bytes of the version 2 list the L2 list holds."""
        var out = _Collect()
        self._project(out)
        return out^.into_bytes()

    def projection_digest(self) -> TreeDigest:
        """The SHA-256 of `projection()`, hashed as it is made."""
        var out = _Hash()
        self._project(out)
        return out.digest()

    def check_tree_id(self) raises TstreeError:
        """Refuses a list whose projection does not hash to its tree id
        (`PROJECTION`)."""
        var found = self.projection_digest()
        if not (found == self.tree_id()):
            raise _l2(
                TstreeRefusal.PROJECTION,
                -1,
                "the version 2 list it holds hashes to "
                + found.hex()
                + ", not to its tree id",
            )


def open_sidecar[
    o: ImmOrigin
](fetched: Optional[Span[UInt8, o]], tree_id: TreeDigest) raises TstreeError -> TreeListL2[o]:
    """Opens the L2 sidecar of the tree `tree_id` from what its fetch gave:
    none is `MISSING_SIDECAR`; a list of another tree is `WRONG_TREE`; a
    list whose projection does not hash to its tree id is `PROJECTION`."""
    if not fetched:
        raise _unsupported(TstreeRefusal.MISSING_SIDECAR, "missing_sidecar")
    var list = TreeListL2[o].open(fetched.value())
    var found = list.tree_id()
    if not (found == tree_id):
        raise _l2(
            TstreeRefusal.WRONG_TREE,
            -1,
            "the list is of tree " + found.hex() + ", not " + tree_id.hex(),
        )
    list.check_tree_id()
    return list^


def pack_root_of(size: UInt64, cells: Span[UInt8, _]) -> TreeDigest:
    """The root of a pack of `size` bytes whose cells' digests are `cells`:
    the SHA-256 of `TSPACK1`, the size (u64 little-endian), the cell shift
    (20) and the cells."""
    var hasher = Sha256()
    hasher.update(_PACK_ROOT_PREFIX.as_bytes())
    var head = List[UInt8](capacity=9)
    for i in range(8):
        head.append(UInt8((size >> UInt64(8 * i)) & 0xFF))
    head.append(CELL_SHIFT)
    hasher.update(Span(head))
    hasher.update(cells)
    return _finish(hasher)


def _finish(mut hasher: Sha256) -> TreeDigest:
    var out = List[UInt8](length=32, fill=0)
    hasher.finalize_into(Span(out))
    return TreeDigest.from_bytes(Span(out)).value()


# --- where a projection goes -------------------------------------------------


trait _Put:
    def put(mut self, piece: Span[UInt8, _]):
        ...


struct _Collect(_Put):
    var bytes: List[UInt8]

    def __init__(out self):
        self.bytes = List[UInt8]()

    def put(mut self, piece: Span[UInt8, _]):
        self.bytes.extend(piece)

    def into_bytes(deinit self) -> List[UInt8]:
        return self.bytes^


struct _Hash(_Put):
    var hasher: Sha256

    def __init__(out self):
        self.hasher = Sha256()

    def put(mut self, piece: Span[UInt8, _]):
        self.hasher.update(piece)

    def digest(mut self) -> TreeDigest:
        return _finish(self.hasher)

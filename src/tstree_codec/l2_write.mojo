# =============================================================================
# tstree_codec/l2_write.mojo — the writer of an L2 tree list: the cell
# digests of a pack as its bytes stream (`CellHasher`), and the L2 sidecar of
# a version 2 list (`sidecar_from_v2`), named by `sidecar_key`.
# =============================================================================
#
# The writer is tierstore's (`crates/tierstore-list/src/write.rs` of
# komira-ai/tierstore): the same version 2 list and the same packs make the
# same bytes. `l2_read.mojo` has the layout.
# =============================================================================

from crypto import Sha256
from tstr_codec import TreeDigest

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.l2_read import (
    CELL_BYTES,
    CELL_DIGEST_SHA256,
    CELL_SHIFT,
    L2_HEADER_LEN,
    L2_MAGIC,
    PACK_FULLY_COVERED,
    PACK_SHARED,
    _CRC_AT,
    _cells_of,
    _finish,
    _header_crc,
)
from tstree_codec.list_v2 import MAX_KEY_BYTES, is_tree_list_v2
from tstree_codec.util import (
    _Ordered,
    _align8,
    _compare,
    _is_utf8,
    _le_u16,
    _le_u32,
    _le_u64,
    _put_u32,
    _put_u64,
    _quoted,
    _set_u32,
    _set_u64,
    _stable_order,
    _text,
)
from tstree_codec.walk import _KIND_FILE, _RECORD_LEN, _Record


comptime SIDECAR_PREFIX: StaticString = "cas/l2/"
"""The prefix of the key of an L2 sidecar in the default folder `cas/`."""

comptime _RANGE_LEN: Int = 24
comptime _V2_HEADER_LEN: Int = 64


def sidecar_key(tree_id: TreeDigest) -> String:
    """The key of the L2 sidecar of tree `tree_id` in the default folder:
    `cas/l2/<64 hex>`."""
    return sidecar_key_under("cas/", tree_id)


def sidecar_key_under(prefix: String, tree_id: TreeDigest) -> String:
    """The key of the L2 sidecar of tree `tree_id` under the folder
    `prefix`: `<prefix>l2/<64 hex>`."""
    return prefix + "l2/" + tree_id.hex()


struct PackCells(Copyable, Equatable, Movable):
    """The cells of a pack: its size and the SHA-256 of each 1 MiB cell, the
    last short."""

    var size: UInt64
    var digests: List[TreeDigest]

    def __init__(out self, size: UInt64, var digests: List[TreeDigest]):
        self.size = size
        self.digests = digests^

    @staticmethod
    def of(bytes: Span[UInt8, _]) -> PackCells:
        """The cells of a pack of `bytes`."""
        var hasher = CellHasher()
        hasher.update(bytes)
        return hasher.finish()

    def __eq__(self, other: Self) -> Bool:
        if self.size != other.size or len(self.digests) != len(other.digests):
            return False
        for i in range(len(self.digests)):
            if not (self.digests[i] == other.digests[i]):
                return False
        return True


struct CellHasher(Movable):
    """The cells of a pack as its bytes stream past, in pieces of any
    size."""

    var _cell: Sha256
    var _in_cell: UInt64
    var _size: UInt64
    var _digests: List[TreeDigest]

    def __init__(out self):
        self._cell = Sha256()
        self._in_cell = 0
        self._size = 0
        self._digests = List[TreeDigest]()

    def update(mut self, bytes: Span[UInt8, _]):
        """Takes the next bytes of the pack."""
        var at = 0
        while at < len(bytes):
            # The room left in the cell is at most 1 MiB.
            var take = min(Int(CELL_BYTES - self._in_cell), len(bytes) - at)
            self._cell.update(bytes[at : at + take])
            self._in_cell += UInt64(take)
            self._size += UInt64(take)
            at += take
            if self._in_cell == CELL_BYTES:
                self._close()

    def size(self) -> UInt64:
        """The bytes taken so far."""
        return self._size

    def _close(mut self):
        self._digests.append(_finish(self._cell))
        self._cell = Sha256()
        self._in_cell = 0

    def finish(mut self) -> PackCells:
        """The cells of the bytes taken, the last hashed short; the hasher is
        then empty again, for the next pack."""
        if self._in_cell > 0:
            self._close()
        var cells = PackCells(self._size, self._digests.copy())
        self._digests.clear()
        self._size = 0
        return cells^


@fieldwise_init
struct PackInfo(Copyable, Movable):
    """What the writer needs of a pack the list names: its cells, the part
    size it was uploaded in, and whether other trees share it."""

    var cells: PackCells
    var upload_part_size: UInt64
    var shared: Bool


trait PackSource:
    """Where `sidecar_from_v2` gets what it needs of each pack, by key."""

    def pack(mut self, key: String) -> Optional[PackInfo]:
        """The pack `key`; none when there is no such pack."""
        ...


def _v2_fault(refusal: TstreeRefusal, fault: String) -> TstreeError:
    return TstreeError(refusal, -1, "version 2 list: " + fault)


def _layout_fault() -> TstreeError:
    return _v2_fault(
        TstreeRefusal.V2_LAYOUT,
        "sections not where the version 2 writer puts them",
    )


def _keys_fault() -> TstreeError:
    return _v2_fault(TstreeRefusal.V2_KEYS, "bad keys")


@fieldwise_init
struct _Interval(_Ordered):
    """The bytes `start..end` of a pack."""

    var start: UInt64
    var end: UInt64

    def _before(self, other: Self) -> Bool:
        if self.start != other.start:
            return self.start < other.start
        return self.end < other.end


def _covers(spans: List[_Interval], size: UInt64) -> Bool:
    """Whether `spans` cover `0..size` with no gap."""
    var order = _stable_order(spans)
    var covered = UInt64(0)
    for i in range(len(order)):
        ref span = spans[order[i]]
        if span.start > covered:
            return False
        covered = max(covered, span.end)
    return covered == size


def sidecar_from_v2[
    P: PackSource
](v2: Span[UInt8, _], mut packs: P) raises TstreeError -> List[UInt8]:
    """The L2 sidecar of the version 2 list `v2`, as tierstore's writer of the
    same version makes it: the list's sections as they are, and for each key
    the pack `packs` gives, asked once each, in key order. A pack's flags
    have `PACK_FULLY_COVERED` when the list's files cover it with no gap,
    and `PACK_SHARED` when `packs` says it is shared. Refused: bytes not as
    the version 2 writer lays them out (`V2_*`), a pack `packs` does not
    give, an empty one, cells that are not those of its size, and a file or
    range past the end of its pack."""
    return _sidecar(v2.as_imm(), packs)


def _sidecar[
    o: ImmOrigin, P: PackSource
](v2: Span[UInt8, o], mut packs: P) raises TstreeError -> List[UInt8]:
    """`sidecar_from_v2` over an immutable span, whose sections may be read
    side by side."""
    if len(v2) < _V2_HEADER_LEN or not is_tree_list_v2(v2):
        raise _v2_fault(TstreeRefusal.V2_NOT_V2, "not a version 2 list")
    if _le_u16(v2, 8) != 1 or _le_u16(v2, 10) != 0 or _le_u32(v2, 12) != 0:
        raise _v2_fault(
            TstreeRefusal.V2_VERSION, "not major 1, minor 0, no flags"
        )
    var starts = List[Int](capacity=6)
    var ends = List[Int](capacity=6)
    var counts = List[Int](capacity=6)
    var at = _V2_HEADER_LEN
    for index in range(6):
        var offset = Int(_le_u32(v2, 16 + 8 * index))
        var count = Int(_le_u32(v2, 20 + 8 * index))
        var length = count
        if index < 2:
            length = count * _RECORD_LEN
        elif index == 2:
            length = (count + 1) * 4
        elif index == 5:
            length = count * _RANGE_LEN
        if offset != _align8(at) or offset + length > len(v2):
            raise _layout_fault()
        for i in range(at, offset):
            if v2[i] != 0:
                raise _layout_fault()
        starts.append(offset)
        ends.append(offset + length)
        counts.append(count)
        at = offset + length
    if at != len(v2):
        raise _layout_fault()
    if counts[0] == 0 or counts[1] != counts[0]:
        raise _v2_fault(
            TstreeRefusal.V2_COUNTS, "bad entry or digest count"
        )
    var entries = v2[starts[0] : ends[0]]
    var offsets = v2[starts[2] : ends[2]]
    var key_blob = v2[starts[3] : ends[3]]
    var ranges = v2[starts[5] : ends[5]]
    var keys = _keys(offsets, key_blob, counts[2])

    var infos = List[PackInfo](capacity=len(keys))
    for i in range(len(keys)):
        var info = packs.pack(keys[i])
        if not info:
            raise TstreeError(
                TstreeRefusal.UNKNOWN_PACK,
                -1,
                "no cells of pack " + _quoted(keys[i]),
            )
        var size = info.value().cells.size
        if size == 0:
            raise TstreeError(
                TstreeRefusal.EMPTY_PACK,
                -1,
                "pack " + _quoted(keys[i]) + " has size 0",
            )
        var expected = _cells_of(size)
        var found = UInt64(len(info.value().cells.digests))
        if found != expected:
            raise TstreeError(
                TstreeRefusal.CELL_COUNT,
                -1,
                "pack "
                + _quoted(keys[i])
                + ": "
                + String(found)
                + " cell digests, its size has "
                + String(expected),
            )
        infos.append(info.value().copy())

    var spans = List[List[_Interval]](length=len(infos), fill=List[_Interval]())
    for index in range(counts[0]):
        var record = _Record.of(entries, index * _RECORD_LEN)
        if record.kind == _KIND_FILE and record.b > 0:
            var key = Int(record.x)
            _within(infos, keys, key, record.a, record.b)
            spans[key].append(_Interval(record.a, record.a + record.b))
    for index in range(counts[5]):
        var range_at = index * _RANGE_LEN
        var length = _le_u64(ranges, range_at + 16)
        if length == 0:
            raise _v2_fault(TstreeRefusal.V2_EMPTY_RANGE, "an empty range")
        _within(
            infos,
            keys,
            Int(_le_u32(ranges, range_at)),
            _le_u64(ranges, range_at + 8),
            length,
        )

    var pack_bytes = List[UInt8](capacity=len(infos) * 48)
    var cells = List[UInt8]()
    var key_off = UInt32(0)
    var cell_first = UInt64(0)
    for i in range(len(infos)):
        ref info = infos[i]
        var flags = UInt8(0)
        if _covers(spans[i], info.cells.size):
            flags |= PACK_FULLY_COVERED
        if info.shared:
            flags |= PACK_SHARED
        var count = UInt64(len(info.cells.digests))
        var key_len = UInt32(len(keys[i].as_bytes()))
        _put_u32(pack_bytes, key_off)
        _put_u32(pack_bytes, key_len)
        _put_u64(pack_bytes, info.cells.size)
        _put_u64(pack_bytes, cell_first)
        # At most 2^44 cells of a pack below 2^64 bytes; a count past 32
        # bits is refused by every reader, as the size is.
        _put_u32(pack_bytes, UInt32(count & 0xFFFFFFFF))
        pack_bytes.append(CELL_SHIFT)
        pack_bytes.append(flags)
        pack_bytes.append(0)
        pack_bytes.append(0)
        _put_u64(pack_bytes, info.upload_part_size)
        _put_u64(pack_bytes, 0)
        for d in range(len(info.cells.digests)):
            cells.extend(Span(info.cells.digests[d].to_bytes()))
        key_off += key_len
        cell_first += count
    return _assemble(
        v2, starts, ends, counts, pack_bytes, cells, len(infos), cell_first
    )


def _keys[
    o: ImmOrigin
](offsets: Span[UInt8, o], blob: Span[UInt8, o], count: Int) raises TstreeError -> List[
    String
]:
    """The keys: each 1 to 1024 bytes of UTF-8 within the blob, the first
    at 0, each after the one before it, the last ending at the blob's
    end."""
    if _le_u32(offsets, 0) != 0:
        raise _keys_fault()
    var keys = List[String](capacity=count)
    var start = 0
    var previous_at = 0
    var previous_len = 0
    for index in range(count):
        var end = Int(_le_u32(offsets, 4 * (index + 1)))
        if end <= start or end - start > MAX_KEY_BYTES or end > len(blob):
            raise _keys_fault()
        var key = blob[start:end]
        if not _is_utf8(key):
            raise _keys_fault()
        var before = blob[previous_at : previous_at + previous_len]
        if index > 0 and _compare(before, key) >= 0:
            raise _keys_fault()
        keys.append(_text(key))
        previous_at = start
        previous_len = end - start
        start = end
    if start != len(blob):
        raise _keys_fault()
    return keys^


def _within(
    infos: List[PackInfo],
    keys: List[String],
    key: Int,
    start: UInt64,
    length: UInt64,
) raises TstreeError:
    """Refuses a key number past the keys, and bytes past the end of their
    pack."""
    if key >= len(infos):
        raise _v2_fault(
            TstreeRefusal.V2_KEY_NUMBER, "a key number past the keys"
        )
    if start > UInt64.MAX - length or start + length > infos[key].cells.size:
        raise TstreeError(
            TstreeRefusal.FILE_PAST_PACK,
            -1,
            "pack " + _quoted(keys[key]) + ": a file or range past its end",
        )


def _assemble(
    v2: Span[UInt8, _],
    starts: List[Int],
    ends: List[Int],
    counts: List[Int],
    pack_bytes: List[UInt8],
    cells: List[UInt8],
    pack_count: Int,
    cell_count: UInt64,
) -> List[UInt8]:
    """The header and the eight sections, each at the next multiple of 8,
    zero between them."""
    # entries, sha256 and names and ranges are the version 2 list's own;
    # PACKS, CELLS and the keys are made here; no extension.
    var lengths: List[Int] = [
        ends[0] - starts[0],
        ends[1] - starts[1],
        len(pack_bytes),
        len(cells),
        ends[3] - starts[3],
        ends[4] - starts[4],
        ends[5] - starts[5],
        0,
    ]
    var section_counts: List[UInt64] = [
        UInt64(counts[0]),
        UInt64(counts[1]),
        UInt64(pack_count),
        cell_count,
        UInt64(ends[3] - starts[3]),
        UInt64(ends[4] - starts[4]),
        UInt64(counts[5]),
        0,
    ]
    var header = List[UInt8](length=L2_HEADER_LEN, fill=0)
    var magic = L2_MAGIC.as_bytes()
    for i in range(8):
        header[i] = magic[i]
    header[8] = 1
    _set_u32(header, 16, UInt32(L2_HEADER_LEN))
    header[20] = CELL_DIGEST_SHA256
    header[21] = CELL_SHIFT
    var tree_id = TreeDigest.of(v2).to_bytes()
    for i in range(32):
        header[24 + i] = tree_id[i]
    var places = List[Int](capacity=8)
    var at = L2_HEADER_LEN
    for index in range(8):
        places.append(_align8(at))
        at = places[index] + lengths[index]
        _set_u64(header, 56 + 16 * index, UInt64(places[index]))
        _set_u64(header, 64 + 16 * index, section_counts[index])
    _set_u32(header, _CRC_AT, _header_crc(Span(header)))
    var out = header^
    out.reserve(at)
    for index in range(7):
        while len(out) < places[index]:
            out.append(0)
        if index == 2:
            out.extend(Span(pack_bytes))
        elif index == 3:
            out.extend(Span(cells))
        else:
            # The version 2 sections in the L2 order: entries, sha256, key,
            # name, range.
            var v2_index = index if index < 2 else index - 1
            out.extend(v2[starts[v2_index] : ends[v2_index]])
    return out^

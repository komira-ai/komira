# =============================================================================
# tstree_codec/tests/test_l2_write_refusals.mojo — what `sidecar_from_v2`
# refuses, and the `pack_flags` it writes.
# =============================================================================
#
# The cell hasher, the keys and the round trip are in test_l2_write.mojo. Each
# test holds one behaviour:
#   * a list that is not what the version 2 writer writes is refused by name,
#     with the full message and no index, before any pack is asked for:
#     V2_NOT_V2, V2_VERSION, V2_LAYOUT (a padding byte, a byte after the last
#     section, a section moved or overlapping), V2_COUNTS, V2_KEYS (each
#     form; 1024 bytes written, 1025 refused);
#   * a key number past the keys (V2_KEY_NUMBER) and an empty range
#     (V2_EMPTY_RANGE) are refused by name after every pack is asked for
#     once, as tierstore's writer checks them against what the packs give;
#   * what the packs say is refused by name: UNKNOWN_PACK (the key quoted as
#     Rust quotes it, the first missing key ends the asking), EMPTY_PACK,
#     CELL_COUNT (too few, too many, at the edge of a cell), FILE_PAST_PACK (a
#     file, a range, a sum past 2^64, the exact end written);
#   * `pack_flags` bit 0 is set exactly where the files cover [0, size) with
#     no gap (adjacent, overlapping and same-offset files, in any order),
#     bit 1 where the source says the pack is shared.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import TreeDigest
from tstree_codec import (
    PackCells,
    PackInfo,
    PackSource,
    TstreeError,
    sidecar_from_v2,
)


comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime L2_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2.bin"
comptime KEY_0 = (
    "cas/l/3333333333333333333333333333333333333333333333333333333333333333"
)
comptime KEY_1 = "out/a1/0"
comptime MIB = 1048576
comptime PACK_1_LEN = 1572964
comptime MESSAGE_NOT_V2 = "version 2 list: not a version 2 list"
comptime MESSAGE_VERSION = "version 2 list: not major 1, minor 0, no flags"
comptime MESSAGE_LAYOUT = (
    "version 2 list: sections not where the version 2 writer puts them"
)
comptime MESSAGE_COUNTS = "version 2 list: bad entry or digest count"
comptime MESSAGE_KEYS = "version 2 list: bad keys"
comptime MESSAGE_KEY_NUMBER = "version 2 list: a key number past the keys"
comptime MESSAGE_EMPTY_RANGE = "version 2 list: an empty range"


# ---------------------------------------------------------------------------
# Byte helpers
# ---------------------------------------------------------------------------


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _u16(b: List[UInt8], at: Int) -> Int:
    return Int(b[at]) | (Int(b[at + 1]) << 8)


def _u32(b: List[UInt8], at: Int) -> Int:
    return _u16(b, at) | (_u16(b, at + 2) << 16)


def _u64(b: List[UInt8], at: Int) -> UInt64:
    var out = UInt64(0)
    for i in range(8):
        out |= UInt64(b[at + i]) << UInt64(8 * i)
    return out


def _put(mut b: List[UInt8], at: Int, value: UInt64, width: Int):
    for i in range(width):
        b[at + i] = UInt8((value >> UInt64(8 * i)) & 255)


def put_u16(mut b: List[UInt8], at: Int, value: UInt64):
    _put(b, at, value, 2)


def put_u32(mut b: List[UInt8], at: Int, value: UInt64):
    _put(b, at, value, 4)


def put_u64(mut b: List[UInt8], at: Int, value: UInt64):
    _put(b, at, value, 8)


def _push(mut b: List[UInt8], value: UInt64, width: Int):
    """Appends `value` as `width` little-endian bytes."""
    for i in range(width):
        b.append(UInt8((value >> UInt64(8 * i)) & 255))


def _pattern(seed: Int, n: Int) -> List[UInt8]:
    """`n` bytes that differ for each `seed` and at each offset."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 131 + seed * 17 + 7) & 255))
    return out^


def _filled(value: Int) -> TreeDigest:
    var raw = List[UInt8]()
    for _ in range(32):
        raw.append(UInt8(value))
    return TreeDigest.from_bytes(Span(raw)).value()


def _slice(data: List[UInt8], start: Int, end: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(start, end):
        out.append(data[i])
    return out^


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


# ---------------------------------------------------------------------------
# Test sources of packs and hand-made version 2 lists
# ---------------------------------------------------------------------------


struct TablePacks(Movable, PackSource):
    """The packs a test names, by key, and the keys asked, in order."""

    var keys: List[String]
    var infos: List[PackInfo]
    var asked: List[String]

    def __init__(out self):
        self.keys = List[String]()
        self.infos = List[PackInfo]()
        self.asked = List[String]()

    def add(mut self, key: String, var info: PackInfo):
        self.keys.append(key)
        self.infos.append(info^)

    def pack(mut self, key: String) -> Optional[PackInfo]:
        self.asked.append(key)
        for i in range(len(self.keys)):
            if self.keys[i] == key:
                return self.infos[i].copy()
        return None


def _info(bytes: List[UInt8], part: UInt64 = 0, shared: Bool = False) -> PackInfo:
    return PackInfo(PackCells.of(Span(bytes)), part, shared)


def _golden_packs(pack_1_len: Int = PACK_1_LEN) -> TablePacks:
    """The two packs of the version 2 golden: "hello, world", and 1 572 964
    bytes (or `pack_1_len`) of the pattern the L2 golden states."""
    var one = List[UInt8]()
    for b in "hello, world".as_bytes():
        one.append(b)
    var two = List[UInt8](capacity=pack_1_len)
    for i in range(pack_1_len):
        two.append(UInt8((i * 131 + 7) & 255))
    var packs = TablePacks()
    packs.add(String(KEY_0), _info(one, 0, True))
    packs.add(String(KEY_1), _info(two, UInt64(8 << 20), False))
    return packs^


def _one_pack(size: Int) -> TablePacks:
    """The pack `out/p` of `size` bytes."""
    var packs = TablePacks()
    packs.add("out/p", _info(_pattern(1, size)))
    return packs^


struct Parts(Copyable, Movable):
    """The sections of a version 2 list written by hand: the counts are those
    of the bytes. The default is the root record, its digest, and no keys,
    names or ranges."""

    var entries: List[UInt8]
    var digests: List[UInt8]
    var offsets: List[Int]
    var keys: List[UInt8]
    var names: List[UInt8]
    var ranges: List[UInt8]

    def __init__(out self):
        self.entries = List[UInt8](length=32, fill=0)
        self.digests = List[UInt8](length=32, fill=0)
        self.offsets = [0]
        self.keys = List[UInt8]()
        self.names = List[UInt8]()
        self.ranges = List[UInt8]()

    def add_key(mut self, key: String):
        for b in key.as_bytes():
            self.keys.append(b)
        self.offsets.append(len(self.keys))

    def add_record(
        mut self,
        parent: Int,
        name_off: Int,
        x: Int,
        kind_mode: Int,
        name_len: Int,
        a: UInt64,
        b: UInt64,
    ):
        _push(self.entries, UInt64(parent), 4)
        _push(self.entries, UInt64(name_off), 4)
        _push(self.entries, UInt64(x), 4)
        _push(self.entries, UInt64(kind_mode), 2)
        self.entries.append(UInt8(name_len))
        self.entries.append(0)
        _push(self.entries, a, 8)
        _push(self.entries, b, 8)

    def add_range(mut self, key: Int, offset: UInt64, length: UInt64):
        _push(self.ranges, UInt64(key), 4)
        _push(self.ranges, 0, 4)
        _push(self.ranges, offset, 8)
        _push(self.ranges, length, 8)

    def build(self) -> List[UInt8]:
        """The list: its header, then each section at the next multiple of 8,
        zero between."""
        var offsets = List[UInt8]()
        for o in self.offsets:
            _push(offsets, UInt64(o), 4)
        var out = List[UInt8](length=64, fill=0)
        for i, b in enumerate("TSTREE".as_bytes()):
            out[i] = b
        put_u16(out, 8, 1)
        var bodies = List[List[UInt8]]()
        bodies.append(self.entries.copy())
        bodies.append(self.digests.copy())
        bodies.append(offsets^)
        bodies.append(self.keys.copy())
        bodies.append(self.names.copy())
        bodies.append(self.ranges.copy())
        var counts: List[Int] = [
            len(self.entries) // 32,
            len(self.digests) // 32,
            len(self.offsets) - 1,
            len(self.keys),
            len(self.names),
            len(self.ranges) // 24,
        ]
        for i in range(6):
            while len(out) % 8 != 0:
                out.append(0)
            put_u32(out, 16 + 8 * i, UInt64(len(out)))
            put_u32(out, 20 + 8 * i, UInt64(counts[i]))
            out.extend(Span(bodies[i]))
        return out^


def _with_keys(keys: List[String]) -> Parts:
    var parts = Parts()
    for k in keys:
        parts.add_key(k)
    return parts^


def _file_parts(spans: List[Int]) -> Parts:
    """A root and one file `f<i>` per (offset, length) pair of `spans`, all in
    the pack `out/p`, each a range of its own; a file of length 0 has none."""
    var parts = Parts()
    parts.entries = List[UInt8]()
    parts.digests = List[UInt8]()
    var n = len(spans) // 2
    parts.add_record(0, 0, 1, 0x1000 | 0o755, 0, UInt64(n), 0)
    parts.digests.extend(List[UInt8](length=32, fill=0x11))
    for i in range(n):
        var offset = UInt64(spans[2 * i])
        var length = UInt64(spans[2 * i + 1])
        parts.add_record(0, 2 * i, 0, 0o644, 2, offset, length)
        parts.digests.extend(List[UInt8](length=32, fill=0x11))
        parts.names.append(UInt8(ord("f")))
        parts.names.append(UInt8(ord("0") + i))
        if length > 0:
            parts.add_range(0, offset, length)
    parts.add_key("out/p")
    return parts^


def _one_file() -> List[UInt8]:
    """A root, the file `f0` of 50 bytes at the start of the pack `out/p`."""
    return _file_parts([0, 50]).build()


def _v2_section(v2: List[UInt8], index: Int) -> Tuple[Int, Int]:
    """Where section `index` of a version 2 list (0 entries, 1 sha256, 2 key
    offsets, 3 keys, 4 names, 5 ranges) begins, and its length in bytes."""
    var offset = _u32(v2, 16 + 8 * index)
    var count = _u32(v2, 20 + 8 * index)
    if index <= 1:
        return (offset, count * 32)
    if index == 2:
        return (offset, (count + 1) * 4)
    if index == 5:
        return (offset, count * 24)
    return (offset, count)


def _insert_gap(v2: List[UInt8], index: Int, n: Int) -> List[UInt8]:
    """`v2` with `n` zero bytes inserted before section `index`, the offsets
    of that section and of those after it moved by `n`."""
    var at = _v2_section(v2, index)[0]
    var out = _slice(v2, 0, at)
    out.extend(List[UInt8](length=n, fill=0))
    out.extend(_slice(v2, at, len(v2)))
    for later in range(index, 6):
        put_u32(out, 16 + 8 * later, UInt64(_u32(v2, 16 + 8 * later) + n))
    return out^


# ---------------------------------------------------------------------------
# What a write raised
# ---------------------------------------------------------------------------


def _write[P: PackSource](v2: List[UInt8], mut packs: P) raises TstreeError -> List[UInt8]:
    return sidecar_from_v2(Span(v2), packs)


def _write_error[
    P: PackSource
](v2: List[UInt8], mut packs: P) raises -> TstreeError:
    """The error `sidecar_from_v2` raises; fails when it writes."""
    try:
        _ = _write(v2, packs)
    except e:
        return e.copy()
    raise Error("test: the list was written")


def _assert_refused[
    P: PackSource
](
    v2: List[UInt8],
    mut packs: P,
    refusal: StaticString,
    message: String,
) raises:
    var err = _write_error(v2, packs)
    assert_equal(String(err.refusal), String(refusal))
    assert_equal(err.message, message)
    assert_equal(String(err), message)
    assert_equal(err.index, -1)
    assert_false(err.unsupported())


def _assert_v2_fault(
    v2: List[UInt8], refusal: StaticString, message: String
) raises:
    """The list is refused with `refusal` before any pack is asked for."""
    var packs = _one_pack(100)
    _assert_refused(v2, packs, refusal, message)
    assert_equal(len(packs.asked), 0)


def _assert_written(v2: List[UInt8], size: Int = 100) raises:
    var packs = _one_pack(size)
    var made = _write(v2, packs)
    assert_true(len(made) > 192)


def _l2_flags(l2: List[UInt8], pack: Int) -> Int:
    """The `pack_flags` of PACKS record `pack`: the packs section's offset is
    at 88, a record is 48 bytes and its flags byte is at 29."""
    return Int(l2[Int(_u64(l2, 88)) + 48 * pack + 29])


# ---------------------------------------------------------------------------
# sidecar_from_v2: lists that are not what the version 2 writer writes
# ---------------------------------------------------------------------------


def test_v2_not_v2_empty_input() raises:
    _assert_v2_fault(List[UInt8](), "V2_NOT_V2", MESSAGE_NOT_V2)


def test_v2_not_v2_shorter_than_the_64_byte_header() raises:
    var v2 = _read(V2_PATH)
    _assert_v2_fault(_slice(v2, 0, 63), "V2_NOT_V2", MESSAGE_NOT_V2)
    _assert_v2_fault(_slice(v2, 0, 8), "V2_NOT_V2", MESSAGE_NOT_V2)
    _assert_v2_fault(_slice(v2, 0, 64), "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_not_v2_wrong_magic() raises:
    var first = _read(V2_PATH)
    first[0] = UInt8(ord("X"))
    _assert_v2_fault(first, "V2_NOT_V2", MESSAGE_NOT_V2)
    var last = _read(V2_PATH)
    last[7] = 1
    _assert_v2_fault(last, "V2_NOT_V2", MESSAGE_NOT_V2)


def test_v2_not_v2_an_l2_list_given_as_input() raises:
    _assert_v2_fault(_read(L2_PATH), "V2_NOT_V2", MESSAGE_NOT_V2)


def test_v2_not_v2_a_version_1_list() raises:
    var v1 = _read("src/tstree_codec/tests/fixtures/tree_list_v1.jsonl")
    _assert_v2_fault(v1, "V2_NOT_V2", MESSAGE_NOT_V2)


def test_v2_version_minor_1() raises:
    var v2 = _read(V2_PATH)
    put_u16(v2, 10, 1)
    _assert_v2_fault(v2, "V2_VERSION", MESSAGE_VERSION)


def test_v2_version_major_2_and_major_0() raises:
    var two = _read(V2_PATH)
    put_u16(two, 8, 2)
    _assert_v2_fault(two, "V2_VERSION", MESSAGE_VERSION)
    var zero = _read(V2_PATH)
    put_u16(zero, 8, 0)
    _assert_v2_fault(zero, "V2_VERSION", MESSAGE_VERSION)


def test_v2_version_a_flag_set() raises:
    var low = _read(V2_PATH)
    put_u32(low, 12, 1)
    _assert_v2_fault(low, "V2_VERSION", MESSAGE_VERSION)
    var high = _read(V2_PATH)
    put_u32(high, 12, 0x80000000)
    _assert_v2_fault(high, "V2_VERSION", MESSAGE_VERSION)


def test_v2_layout_section_one_byte_later_than_the_next_multiple_of_8() raises:
    _assert_v2_fault(
        _insert_gap(_read(V2_PATH), 4, 1), "V2_LAYOUT", MESSAGE_LAYOUT
    )


def test_v2_layout_section_8_bytes_later_than_the_next_multiple_of_8() raises:
    _assert_v2_fault(
        _insert_gap(_read(V2_PATH), 1, 8), "V2_LAYOUT", MESSAGE_LAYOUT
    )


def test_v2_layout_first_section_not_at_64() raises:
    _assert_v2_fault(
        _insert_gap(_read(V2_PATH), 0, 8), "V2_LAYOUT", MESSAGE_LAYOUT
    )


def test_v2_layout_section_overlapping_the_one_before() raises:
    var v2 = _read(V2_PATH)
    put_u32(v2, 16 + 8, 64)  # the sha256 section begins where the entries do
    _assert_v2_fault(v2, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_a_section_offset_moved_without_moving_its_bytes() raises:
    var v2 = _read(V2_PATH)
    put_u32(v2, 16 + 8 * 5, UInt64(_v2_section(v2, 5)[0] + 8))  # ranges
    _assert_v2_fault(v2, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_a_padding_byte_that_is_not_zero() raises:
    var v2 = _read(V2_PATH)
    # Two keys: the key offsets are 12 bytes, so 4 padding bytes lie before
    # the keys; the keys are 78 bytes, so 2 lie before the names.
    var offsets = _v2_section(v2, 2)
    var keys = _v2_section(v2, 3)
    assert_equal(offsets[0] + offsets[1] + 4, keys[0])
    assert_equal(keys[0] + keys[1] + 2, _v2_section(v2, 4)[0])
    for at in range(offsets[0] + offsets[1], keys[0]):
        var bad = v2.copy()
        bad[at] = 1
        _assert_v2_fault(bad, "V2_LAYOUT", MESSAGE_LAYOUT)
    for at in range(keys[0] + keys[1], _v2_section(v2, 4)[0]):
        var bad = v2.copy()
        bad[at] = 1
        _assert_v2_fault(bad, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_the_last_section_cut_short() raises:
    var v2 = _read(V2_PATH)
    _assert_v2_fault(_slice(v2, 0, len(v2) - 1), "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_a_count_that_runs_past_the_end() raises:
    var v2 = _read(V2_PATH)
    put_u32(v2, 20 + 8 * 4, 0xFFFFFFFF)  # the names
    _assert_v2_fault(v2, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_a_section_that_begins_past_the_end() raises:
    var v2 = _read(V2_PATH)
    put_u32(v2, 16 + 8 * 5, UInt64(len(v2) + 8))
    _assert_v2_fault(v2, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_bytes_after_the_last_section() raises:
    var one = _read(V2_PATH)
    one.append(0)
    _assert_v2_fault(one, "V2_LAYOUT", MESSAGE_LAYOUT)
    var eight = _read(V2_PATH)
    eight.extend(List[UInt8](length=8, fill=0))
    _assert_v2_fault(eight, "V2_LAYOUT", MESSAGE_LAYOUT)


def test_v2_layout_a_hand_built_list_laid_out_as_the_writer_does_is_written() raises:
    _assert_written(_with_keys(["out/p"]).build())
    _assert_written(_one_file())


def test_v2_counts_no_entries_and_no_digests() raises:
    var parts = Parts()
    parts.entries = List[UInt8]()
    parts.digests = List[UInt8]()
    _assert_v2_fault(parts.build(), "V2_COUNTS", MESSAGE_COUNTS)


def test_v2_counts_fewer_digests_than_entries() raises:
    var parts = Parts()
    parts.digests = List[UInt8]()
    _assert_v2_fault(parts.build(), "V2_COUNTS", MESSAGE_COUNTS)


def test_v2_counts_more_digests_than_entries() raises:
    var parts = Parts()
    parts.digests = List[UInt8](length=64, fill=0)
    _assert_v2_fault(parts.build(), "V2_COUNTS", MESSAGE_COUNTS)


def test_v2_counts_digests_for_no_entries() raises:
    var parts = Parts()
    parts.entries = List[UInt8]()
    _assert_v2_fault(parts.build(), "V2_COUNTS", MESSAGE_COUNTS)


def test_v2_keys_first_offset_not_zero() raises:
    var parts = _with_keys(["abc"])
    parts.offsets[0] = 1
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_an_empty_key() raises:
    var parts = _with_keys(["abc"])
    parts.offsets = [0, 0, 3]
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)
    var last = _with_keys(["abc"])
    last.offsets = [0, 3, 3]
    _assert_v2_fault(last.build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_a_key_of_1025_bytes_is_refused_and_1024_is_written() raises:
    _assert_v2_fault(
        _with_keys([_repeat("a", 1025)]).build(), "V2_KEYS", MESSAGE_KEYS
    )
    var packs = TablePacks()
    packs.add(_repeat("a", 1024), _info(_pattern(1, 100)))
    var l2 = _write(_with_keys([_repeat("a", 1024)]).build(), packs)
    # The packs section has one record: the key at offset 0, 1024 bytes.
    assert_equal(Int(_u64(l2, 96)), 1)
    var record = Int(_u64(l2, 88))
    assert_equal(_u32(l2, record), 0)
    assert_equal(_u32(l2, record + 4), 1024)
    assert_equal(len(packs.asked), 1)


def test_v2_keys_a_key_that_is_not_utf8() raises:
    var parts = _with_keys(["ab"])
    parts.keys = [0xFF, 0xFE]
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_out_of_order_and_duplicate_keys() raises:
    _assert_v2_fault(_with_keys(["b", "a"]).build(), "V2_KEYS", MESSAGE_KEYS)
    _assert_v2_fault(
        _with_keys(["a", "c", "b"]).build(), "V2_KEYS", MESSAGE_KEYS
    )
    _assert_v2_fault(_with_keys(["a", "a"]).build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_sorted_distinct_keys_are_written_one_pack_each() raises:
    var packs = TablePacks()
    for key in ["a", "a/b", "b"]:
        packs.add(String(key), _info(_pattern(1, 100)))
    var l2 = _write(_with_keys(["a", "a/b", "b"]).build(), packs)
    assert_equal(Int(_u64(l2, 96)), 3)
    assert_equal(len(packs.asked), 3)
    assert_equal(packs.asked[0], "a")
    assert_equal(packs.asked[1], "a/b")
    assert_equal(packs.asked[2], "b")


def test_v2_keys_last_offset_not_at_the_end_of_the_blob() raises:
    var parts = _with_keys(["a"])
    parts.keys = [UInt8(ord("a")), UInt8(ord("b"))]
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_an_end_offset_past_the_blob() raises:
    var parts = _with_keys(["ab"])
    parts.offsets = [0, 5]
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)


def test_v2_keys_offsets_that_go_backwards() raises:
    var parts = _with_keys(["abcd"])
    parts.offsets = [0, 3, 2]
    _assert_v2_fault(parts.build(), "V2_KEYS", MESSAGE_KEYS)


def _assert_fault_after_packs(
    v2: List[UInt8], refusal: StaticString, message: String
) raises:
    """The list of one key is refused with `refusal` after its one pack is
    asked for, once."""
    var packs = _one_pack(100)
    _assert_refused(v2, packs, refusal, message)
    assert_equal(len(packs.asked), 1)


def test_v2_key_number_a_file_entry_naming_a_key_past_the_keys() raises:
    var v2 = _one_file()
    var entries = _v2_section(v2, 0)[0]
    put_u32(v2, entries + 32 + 8, 1)  # one key, number 0: the file names 1
    _assert_fault_after_packs(v2, "V2_KEY_NUMBER", MESSAGE_KEY_NUMBER)
    put_u32(v2, entries + 32 + 8, 0xFFFFFFFF)
    _assert_fault_after_packs(v2, "V2_KEY_NUMBER", MESSAGE_KEY_NUMBER)


def test_v2_key_number_a_range_naming_a_key_past_the_keys() raises:
    var v2 = _one_file()
    put_u32(v2, _v2_section(v2, 5)[0], 9)
    _assert_fault_after_packs(v2, "V2_KEY_NUMBER", MESSAGE_KEY_NUMBER)
    put_u32(v2, _v2_section(v2, 5)[0], 1)
    _assert_fault_after_packs(v2, "V2_KEY_NUMBER", MESSAGE_KEY_NUMBER)


def test_v2_key_number_of_a_file_of_size_zero_is_not_read() raises:
    var v2 = _file_parts([0, 10, 0, 0]).build()
    var entries = _v2_section(v2, 0)[0]
    put_u32(v2, entries + 64 + 8, 77)  # f1, the empty file: key 77
    _assert_written(v2)


def test_v2_empty_range_is_refused() raises:
    var v2 = _one_file()
    put_u64(v2, _v2_section(v2, 5)[0] + 16, 0)
    _assert_fault_after_packs(v2, "V2_EMPTY_RANGE", MESSAGE_EMPTY_RANGE)


# ---------------------------------------------------------------------------
# sidecar_from_v2: what the packs say
# ---------------------------------------------------------------------------


def test_unknown_pack_names_the_key_the_source_had_no_cells_for() raises:
    var v2 = _read(V2_PATH)
    var packs = _golden_packs()
    packs.keys[1] = "out/a1/1"
    _assert_refused(v2, packs, "UNKNOWN_PACK", 'no cells of pack "out/a1/0"')
    assert_equal(len(packs.asked), 2)
    assert_equal(packs.asked[0], KEY_0)
    assert_equal(packs.asked[1], KEY_1)


def test_unknown_pack_for_the_first_key_stops_the_asking() raises:
    var packs = TablePacks()
    _assert_refused(
        _read(V2_PATH),
        packs,
        "UNKNOWN_PACK",
        'no cells of pack "' + String(KEY_0) + '"',
    )
    assert_equal(len(packs.asked), 1)


def test_unknown_pack_quotes_the_key_as_rust_quotes_it() raises:
    var quote = TablePacks()
    _assert_refused(
        _with_keys(['a"b\\c']).build(),
        quote,
        "UNKNOWN_PACK",
        'no cells of pack "a\\"b\\\\c"',
    )
    var control = TablePacks()
    var key = String("a") + chr(9) + chr(10) + chr(13) + chr(0) + chr(1) + chr(127)
    _assert_refused(
        _with_keys([key]).build(),
        control,
        "UNKNOWN_PACK",
        'no cells of pack "a\\t\\n\\r\\0\\u{1}\\u{7f}"',
    )


def test_empty_pack_is_a_pack_of_size_zero() raises:
    var none = List[UInt8]()
    var packs = TablePacks()
    packs.add("out/p", PackInfo(PackCells.of(Span(none)), 0, False))
    _assert_refused(_one_file(), packs, "EMPTY_PACK", 'pack "out/p" has size 0')


def test_empty_pack_with_a_digest_given_is_still_empty() raises:
    var digests = List[TreeDigest]()
    digests.append(_filled(1))
    var packs = TablePacks()
    packs.add("out/p", PackInfo(PackCells(UInt64(0), digests^), 0, False))
    _assert_refused(_one_file(), packs, "EMPTY_PACK", 'pack "out/p" has size 0')


def test_cell_count_too_few_digests_for_the_size() raises:
    var v2 = _read(V2_PATH)
    var packs = _golden_packs()
    var digests = List[TreeDigest]()
    digests.append(_filled(1))
    packs.infos[1] = PackInfo(PackCells(UInt64(PACK_1_LEN), digests^), 0, False)
    _assert_refused(
        v2,
        packs,
        "CELL_COUNT",
        'pack "out/a1/0": 1 cell digests, its size has 2',
    )


def test_cell_count_too_many_digests_for_the_size() raises:
    var v2 = _read(V2_PATH)
    var packs = _golden_packs()
    var digests = List[TreeDigest]()
    for i in range(3):
        digests.append(_filled(i))
    packs.infos[1] = PackInfo(PackCells(UInt64(PACK_1_LEN), digests^), 0, False)
    _assert_refused(
        v2,
        packs,
        "CELL_COUNT",
        'pack "out/a1/0": 3 cell digests, its size has 2',
    )


def test_cell_count_of_a_size_one_byte_past_a_cell_needs_two_digests() raises:
    var digests = List[TreeDigest]()
    digests.append(_filled(1))
    var packs = TablePacks()
    packs.add("out/p", PackInfo(PackCells(UInt64(MIB + 1), digests^), 0, False))
    _assert_refused(
        _one_file(),
        packs,
        "CELL_COUNT",
        'pack "out/p": 1 cell digests, its size has 2',
    )


def test_cell_count_matching_the_size_at_a_cell_edge_is_written() raises:
    _assert_written(_one_file(), MIB)
    _assert_written(_one_file(), MIB + 1)
    _assert_written(_one_file(), MIB - 1)
    _assert_written(_one_file(), 2 * MIB)


def test_file_past_pack_the_cells_end_before_the_file() raises:
    var packs = _one_pack(49)
    _assert_refused(
        _one_file(),
        packs,
        "FILE_PAST_PACK",
        'pack "out/p": a file or range past its end',
    )
    _assert_written(_one_file(), 50)


def test_file_past_pack_of_the_fixture_list_one_byte_short_of_its_file() raises:
    var v2 = _read(V2_PATH)
    # The file bin/cc ends at 1 572 864: a pack of one byte less is past it.
    var packs = _golden_packs(1572863)
    _assert_refused(
        v2,
        packs,
        "FILE_PAST_PACK",
        'pack "out/a1/0": a file or range past its end',
    )
    var exact = _golden_packs(1572864)
    var made = _write(v2, exact)
    assert_equal(Int(_u64(made, 96)), 2)


def test_file_past_pack_a_range_ending_past_the_pack() raises:
    var v2 = _one_file()
    var range_at = _v2_section(v2, 5)[0]
    put_u64(v2, range_at + 16, 101)  # the file's 50 bytes still fit
    var packs = _one_pack(100)
    _assert_refused(
        v2,
        packs,
        "FILE_PAST_PACK",
        'pack "out/p": a file or range past its end',
    )


def test_file_past_pack_a_range_ending_exactly_at_the_end_is_written() raises:
    var v2 = _one_file()
    var range_at = _v2_section(v2, 5)[0]
    put_u64(v2, range_at + 8, 50)
    put_u64(v2, range_at + 16, 50)
    _assert_written(v2)


def test_file_past_pack_a_range_starting_at_the_end() raises:
    var v2 = _one_file()
    var range_at = _v2_section(v2, 5)[0]
    put_u64(v2, range_at + 8, 100)
    put_u64(v2, range_at + 16, 1)
    var packs = _one_pack(100)
    _assert_refused(
        v2,
        packs,
        "FILE_PAST_PACK",
        'pack "out/p": a file or range past its end',
    )


def test_file_past_pack_a_range_whose_end_is_past_2_pow_64() raises:
    var v2 = _one_file()
    var range_at = _v2_section(v2, 5)[0]
    put_u64(v2, range_at + 8, 0xFFFFFFFFFFFFFFFF)
    put_u64(v2, range_at + 16, 2)
    var packs = _one_pack(100)
    _assert_refused(
        v2,
        packs,
        "FILE_PAST_PACK",
        'pack "out/p": a file or range past its end',
    )


def test_file_past_pack_a_file_whose_offset_and_size_pass_2_pow_64() raises:
    var v2 = _one_file()
    put_u64(v2, _v2_section(v2, 0)[0] + 32 + 16, 0xFFFFFFFFFFFFFFFF)
    var packs = _one_pack(100)
    _assert_refused(
        v2,
        packs,
        "FILE_PAST_PACK",
        'pack "out/p": a file or range past its end',
    )


def test_file_past_pack_names_the_pack_the_file_is_in() raises:
    var parts = Parts()
    parts.entries = List[UInt8]()
    parts.digests = List[UInt8]()
    parts.add_record(0, 0, 1, 0x1000 | 0o755, 0, 1, 0)
    parts.add_record(0, 0, 1, 0o644, 1, 60, 40)  # a file in the key out/b
    for _ in range(2):
        parts.digests.extend(List[UInt8](length=32, fill=0x11))
    parts.names = [UInt8(ord("f"))]
    parts.add_key("out/a")
    parts.add_key("out/b")
    parts.add_range(1, 60, 40)
    var packs = TablePacks()
    packs.add("out/a", _info(_pattern(1, 100)))
    packs.add("out/b", _info(_pattern(2, 99)))
    _assert_refused(
        parts.build(),
        packs,
        "FILE_PAST_PACK",
        'pack "out/b": a file or range past its end',
    )


# ---------------------------------------------------------------------------
# pack_flags
# ---------------------------------------------------------------------------


def _flags_of(spans: List[Int], shared: Bool = False) raises -> Int:
    """The `pack_flags` of the one pack (100 bytes) a list of files over
    `spans` (offset, length pairs) is written with."""
    var packs = TablePacks()
    packs.add("out/p", _info(_pattern(9, 100), 0, shared))
    return _l2_flags(_write(_file_parts(spans).build(), packs), 0)


def test_pack_flags_a_file_over_the_whole_pack_sets_bit_0() raises:
    assert_equal(_flags_of([0, 100]), 1)


def test_pack_flags_adjacent_files_covering_the_pack_set_bit_0() raises:
    assert_equal(_flags_of([0, 50, 50, 50]), 1)


def test_pack_flags_overlapping_files_covering_the_pack_set_bit_0() raises:
    assert_equal(_flags_of([0, 60, 40, 60]), 1)


def test_pack_flags_files_in_any_order_covering_the_pack_set_bit_0() raises:
    assert_equal(_flags_of([50, 50, 0, 50]), 1)


def test_pack_flags_files_that_begin_at_the_same_offset_cover_to_the_longest() raises:
    assert_equal(_flags_of([0, 30, 0, 100]), 1)
    assert_equal(_flags_of([0, 100, 0, 30]), 1)
    assert_equal(_flags_of([0, 30, 0, 60]), 0)


def test_pack_flags_a_file_of_size_zero_does_not_change_the_cover() raises:
    assert_equal(_flags_of([0, 100, 0, 0]), 1)
    assert_equal(_flags_of([0, 99, 0, 0]), 0)


def test_pack_flags_a_gap_between_files_leaves_bit_0_clear() raises:
    assert_equal(_flags_of([0, 50, 51, 49]), 0)


def test_pack_flags_a_pack_not_covered_at_either_end_leaves_bit_0_clear() raises:
    assert_equal(_flags_of([0, 99]), 0)
    assert_equal(_flags_of([1, 99]), 0)
    assert_equal(_flags_of([10, 80]), 0)


def test_pack_flags_a_shared_pack_has_bit_1_whether_or_not_it_is_covered() raises:
    assert_equal(_flags_of([0, 100], True), 3)
    assert_equal(_flags_of([0, 50], True), 2)
    assert_equal(_flags_of([0, 50], False), 0)


def test_pack_flags_are_set_per_pack_in_the_fixture_list() raises:
    var packs = _golden_packs()
    var l2 = _write(_read(V2_PATH), packs)
    assert_equal(_l2_flags(l2, 0), 3)  # covered whole by doc.txt, shared
    assert_equal(_l2_flags(l2, 1), 0)  # a file over 524 288.. only


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

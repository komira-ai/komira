# =============================================================================
# tstree_codec/tests/test_l2_pack_refusals.mojo -- every way `TreeListL2`
# refuses the packs, the keys and cells, the ranges and the extension records
# of an L2 tree list, by refusal name, index and whole message, and the order
# in which the checks run. The refusals of the magic, the header and the
# places of the sections are in test_l2_refusals.mojo, those of the entries,
# the tree id and the projection in test_l2_entry_refusals.mojo.
# =============================================================================
#
# Each test copies tierstore's L2 fixture (tests/fixtures/tree_list_l2.bin: a
# 192-byte header, nine entries, two packs of three cells in all, two ranges,
# no extension records) into a `List[UInt8]`, edits named little-endian fields
# in place (the comment of each test says which), sets the header's CRC-32C
# again where a header field changed, and opens the copy.
#
#   packs, keys and cells
#   * a pack's key not beginning where the one before it ends, of 0, 1024 or
#     1025 bytes (and 2^32 - 1), past the end of the keys, not UTF-8, equal
#     to, descending from, or a prefix of the one before it
#   * a pack of size 0, a pack cell shift other than 20, a cell count that is
#     not that of the size (at the cell boundary, and for a size of 2^64 - 1),
#     a first cell that is not where the packs before it end
#   * keys that run on past the last pack's, a cell total that is not the
#     packs', a list with no packs
#   ranges
#   * a range naming no pack, an empty one, one past the end of its pack, one
#     whose offset plus length overflows, one judged against its own pack,
#     reported with its number; one ending at its pack's end is not refused
#   extension records
#   * a record longer than the section, one whose padding runs past it, a
#     second one cut short (at its byte offset), a required tag (with the
#     tag, at its offset after skipped records), a required record that is
#     also truncated; records that fit and are not required are skipped
#   order
#   * a header fault before a pack fault; packs, ranges, extensions, entries
# =============================================================================


from std.testing import TestSuite, assert_equal, assert_true

from hashing import crc32c
from tstree_codec import TreeListL2, TstreeError


comptime L2_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2.bin"
comptime L2_NEWER_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2_newer.bin"
comptime V1_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"

comptime PREFIX = "tree list L2: "
comptime HEADER = "tree list L2: header: "
comptime LEN_AT = 16
comptime CRC_AT = 188
comptime SECTIONS_AT = 56
# Where the fixture's records are (checked by test_fixture_layout).
comptime OBJECT_LEN = 1128
comptime ENTRIES_AT = 192
comptime PACKS_AT = 768
comptime KEYS_AT = 960
comptime NAMES_AT = 1040
comptime RANGES_AT = 1080
comptime EXT_AT = 1128
comptime U32_MAX: UInt64 = 0xFFFFFFFF
comptime U64_MAX: UInt64 = 0xFFFFFFFFFFFFFFFF


# ---- helpers ----------------------------------------------------------------


def read_file(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def l2() raises -> List[UInt8]:
    return read_file(L2_PATH)


def text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in s.as_bytes():
        out.append(b)
    return out^


def filled(n: Int, value: UInt8) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(n):
        out.append(value)
    return out^


def extend(mut out: List[UInt8], more: List[UInt8]):
    for i in range(len(more)):
        out.append(more[i])


def get_le(b: List[UInt8], at: Int, width: Int) -> UInt64:
    var v = UInt64(0)
    for i in range(width):
        v |= UInt64(b[at + i]) << UInt64(8 * i)
    return v


def put_le(mut b: List[UInt8], at: Int, value: UInt64, width: Int):
    for i in range(width):
        b[at + i] = UInt8((value >> UInt64(8 * i)) & 0xFF)


def put_u16(mut b: List[UInt8], at: Int, value: UInt64):
    put_le(b, at, value, 2)


def put_u32(mut b: List[UInt8], at: Int, value: UInt64):
    put_le(b, at, value, 4)


def put_u64(mut b: List[UInt8], at: Int, value: UInt64):
    put_le(b, at, value, 8)


def put_text(mut b: List[UInt8], at: Int, s: String):
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        b[at + i] = bytes[i]


def hex_of(value: UInt64, width: Int) -> String:
    """Lowercase hex of `value`, at least `width` digits."""
    var out = String()
    var started = False
    for k in range(16):
        var d = Int((value >> UInt64(60 - 4 * k)) & 15)
        if d != 0 or started or 16 - k <= width:
            out += chr(48 + d) if d < 10 else chr(87 + d)
            started = True
    return out^


def header_crc(b: List[UInt8], length: Int) -> UInt32:
    """The CRC-32C of the first `length` bytes with the CRC field read as 0."""
    var copy = b.copy()
    put_u32(copy, CRC_AT, 0)
    return crc32c(Span(copy)[0:length])


def recrc(mut b: List[UInt8]):
    """Sets the CRC field to the CRC of the header the length field names."""
    var crc = header_crc(b, Int(get_le(b, LEN_AT, 4)))
    put_u32(b, CRC_AT, UInt64(crc))


def sec_off(b: List[UInt8], i: Int) -> Int:
    return Int(get_le(b, SECTIONS_AT + 16 * i, 8))


def sec_count(b: List[UInt8], i: Int) -> Int:
    return Int(get_le(b, SECTIONS_AT + 16 * i + 8, 8))


def set_section(mut b: List[UInt8], i: Int, offset: UInt64, count: UInt64):
    put_u64(b, SECTIONS_AT + 16 * i, offset)
    put_u64(b, SECTIONS_AT + 16 * i + 8, count)


def set_count(mut b: List[UInt8], i: Int, count: UInt64):
    put_u64(b, SECTIONS_AT + 16 * i + 8, count)


def section_name(i: Int) -> String:
    var names: List[String] = [
        "entry", "sha256", "pack", "cell", "key", "name", "range", "extension"
    ]
    return names[i]


def pack_at(i: Int) -> Int:
    return PACKS_AT + 48 * i


def range_at(i: Int) -> Int:
    return RANGES_AT + 24 * i


def record(tag: UInt64, length: UInt64, payload: List[UInt8]) -> List[UInt8]:
    """One extension record: tag, length field, the payload padded with zeros
    to a multiple of 8."""
    var out = List[UInt8]()
    for i in range(4):
        out.append(UInt8((tag >> UInt64(8 * i)) & 0xFF))
    for i in range(4):
        out.append(UInt8((length >> UInt64(8 * i)) & 0xFF))
    extend(out, payload)
    while len(out) % 8 != 0:
        out.append(0)
    return out^


def append_ext(mut b: List[UInt8], payload: List[UInt8]):
    """Appends `payload` as the extension section (the last of the object)
    and sets its count and the header's CRC."""
    extend(b, payload)
    set_count(b, 7, UInt64(len(payload)))
    recrc(b)


def with_ext(payload: List[UInt8]) raises -> List[UInt8]:
    var b = l2()
    append_ext(b, payload)
    return b^


def open_refusal(bytes: List[UInt8]) raises -> TstreeError:
    """The error `TreeListL2` raises for `bytes`; fails the test if it opens."""
    try:
        _ = TreeListL2.open(Span(bytes))
    except e:
        return e.copy()
    raise Error("test: the list was opened")


def check(
    err: TstreeError,
    refusal: StaticString,
    index: Int,
    message: String,
    unsupported: Bool = False,
) raises:
    assert_equal(String(err.refusal), String(refusal), message)
    assert_equal(err.index, index, message)
    assert_equal(err.message, message)
    assert_equal(String(err), message)
    assert_equal(err.unsupported(), unsupported, message)


def expect(
    bytes: List[UInt8], refusal: StaticString, index: Int, message: String
) raises:
    check(open_refusal(bytes), refusal, index, message)


def expect_unsupported(
    bytes: List[UInt8], refusal: StaticString, message: String
) raises:
    check(open_refusal(bytes), refusal, -1, message, True)


def opens(bytes: List[UInt8]) raises:
    var list = TreeListL2.open(Span(bytes))
    assert_equal(list.len(), 9)


# ---- packs, the keys and the cells -----------------------------------------------


def pack_fault(i: Int, what: String) -> String:
    return PREFIX + "pack " + String(i) + ": " + what


def test_key_that_does_not_begin_where_the_one_before_ends_is_pack_key_start() raises:
    # Edited: the u32 key offset (pack record + 0) of pack 1 (0, then 8) and
    # of pack 0 (1).
    var want = "its key does not begin where the one before it ends"
    var b = l2()
    put_u32(b, pack_at(1), 0)
    expect(b, "PACK_KEY_START", 1, pack_fault(1, want))
    var c = l2()
    put_u32(c, pack_at(1), 8)
    expect(c, "PACK_KEY_START", 1, pack_fault(1, want))
    var d = l2()
    put_u32(d, pack_at(0), 1)
    expect(d, "PACK_KEY_START", 0, pack_fault(0, want))


def test_key_of_0_or_1025_bytes_is_pack_key_length_with_the_length() raises:
    # Edited: the u32 key length (pack record + 4) of pack 0.
    var lengths: List[UInt64] = [0, 1025, 4096, U32_MAX]
    for i in range(len(lengths)):
        var b = l2()
        put_u32(b, pack_at(0) + 4, lengths[i])
        expect(
            b,
            "PACK_KEY_LENGTH",
            0,
            pack_fault(
                0, "a key of " + String(lengths[i]) + " bytes, not 1 to 1024"
            ),
        )


def test_key_of_1024_bytes_passes_the_length_check_and_fails_the_bounds() raises:
    # Edited: the key length of pack 0, 1024 (the keys are 78 bytes).
    var b = l2()
    put_u32(b, pack_at(0) + 4, 1024)
    expect(
        b,
        "PACK_KEY_BOUNDS",
        0,
        pack_fault(0, "its key is past the end of the keys"),
    )


def test_key_one_byte_past_the_end_of_the_keys_is_pack_key_bounds() raises:
    # Edited: the key length of pack 1, 9 (its key is 8 bytes, at 70 of 78).
    var b = l2()
    put_u32(b, pack_at(1) + 4, 9)
    expect(
        b,
        "PACK_KEY_BOUNDS",
        1,
        pack_fault(1, "its key is past the end of the keys"),
    )


def test_key_that_is_not_utf8_is_pack_key_not_utf8() raises:
    # Edited: the first key byte (960) to 0xff; then pack 1's key, from 1030,
    # to 0xc3 0x28.
    var want = "its key is not UTF-8"
    var b = l2()
    b[KEYS_AT] = 0xFF
    expect(b, "PACK_KEY_NOT_UTF8", 0, pack_fault(0, want))
    var c = l2()
    c[KEYS_AT + 70] = 0xC3
    c[KEYS_AT + 71] = 0x28
    expect(c, "PACK_KEY_NOT_UTF8", 1, pack_fault(1, want))


def test_keys_that_are_equal_are_not_ascending() raises:
    # Edited: pack 0's key length 8 ("cas/l/33"), pack 1's key offset 8 and
    # the key bytes from 968 to the same text: two equal keys.
    var b = l2()
    put_u32(b, pack_at(0) + 4, 8)
    put_u32(b, pack_at(1), 8)
    put_text(b, KEYS_AT + 8, "cas/l/33")
    expect(
        b,
        "PACK_KEY_NOT_ASCENDING",
        1,
        pack_fault(1, "its key does not sort after the one before it"),
    )


def test_keys_that_descend_are_not_ascending() raises:
    # Edited: pack 0's key length 8 ("cas/l/33") and pack 1's key offset 8,
    # whose key is then "33333333", which sorts before "cas/l/33".
    var b = l2()
    put_u32(b, pack_at(0) + 4, 8)
    put_u32(b, pack_at(1), 8)
    expect(
        b,
        "PACK_KEY_NOT_ASCENDING",
        1,
        pack_fault(1, "its key does not sort after the one before it"),
    )


def test_key_that_is_a_prefix_of_the_one_before_is_not_ascending() raises:
    # Edited: as above with pack 1's key 7 bytes, "cas/l/3", a prefix of
    # pack 0's "cas/l/33".
    var b = l2()
    put_u32(b, pack_at(0) + 4, 8)
    put_u32(b, pack_at(1), 8)
    put_u32(b, pack_at(1) + 4, 7)
    put_text(b, KEYS_AT + 8, "cas/l/3")
    expect(
        b,
        "PACK_KEY_NOT_ASCENDING",
        1,
        pack_fault(1, "its key does not sort after the one before it"),
    )


def test_pack_of_size_0_is_pack_empty() raises:
    # Edited: the u64 size (pack record + 8) of pack 0.
    var b = l2()
    put_u64(b, pack_at(0) + 8, 0)
    expect(b, "PACK_EMPTY", 0, pack_fault(0, "size 0"))


def test_pack_cell_shift_other_than_20_is_refused_with_the_shift() raises:
    # Edited: the cell shift byte (pack record + 28) of pack 1.
    var shifts: List[UInt8] = [0, 19, 21]
    for i in range(len(shifts)):
        var b = l2()
        b[pack_at(1) + 28] = shifts[i]
        expect(
            b,
            "PACK_CELL_SHIFT",
            1,
            pack_fault(1, "cell shift " + String(shifts[i]) + ", not 20"),
        )


def test_cell_count_that_is_not_that_of_the_size_is_refused_with_both() raises:
    # Edited: the u32 cell count (pack record + 24) of pack 0 (12 bytes, one
    # cell): 2, then 0.
    var counts: List[UInt64] = [2, 0]
    for i in range(len(counts)):
        var b = l2()
        put_u32(b, pack_at(0) + 24, counts[i])
        expect(
            b,
            "PACK_CELL_COUNT",
            0,
            pack_fault(0, String(counts[i]) + " cells, its size has 1"),
        )


def test_size_at_a_cell_boundary_has_the_cells_below_it_and_one_more_above() raises:
    # Edited: the u64 size of pack 1 (two cells): 2 MiB is two cells and is
    # opened; 2 MiB + 1 is three; 1 MiB and 1 are one cell.
    var b = l2()
    put_u64(b, pack_at(1) + 8, 2 << 20)
    opens(b)
    var sizes: List[UInt64] = [(2 << 20) + 1, 1 << 20, 1]
    var expected: List[Int] = [3, 1, 1]
    for i in range(len(sizes)):
        var c = l2()
        put_u64(c, pack_at(1) + 8, sizes[i])
        expect(
            c,
            "PACK_CELL_COUNT",
            1,
            pack_fault(
                1, "2 cells, its size has " + String(expected[i])
            ),
        )
    # Pack 0 (one cell): 1 MiB is one cell, 1 MiB + 1 is two.
    var d = l2()
    put_u64(d, pack_at(0) + 8, 1 << 20)
    opens(d)
    var e = l2()
    put_u64(e, pack_at(0) + 8, (1 << 20) + 1)
    expect(
        e, "PACK_CELL_COUNT", 0, pack_fault(0, "1 cells, its size has 2")
    )


def test_size_of_2_to_the_64_minus_1_has_2_to_the_44_cells() raises:
    # Edited: the u64 size of pack 1.
    var b = l2()
    put_u64(b, pack_at(1) + 8, U64_MAX)
    expect(
        b,
        "PACK_CELL_COUNT",
        1,
        pack_fault(1, "2 cells, its size has 17592186044416"),
    )


def test_first_cell_that_is_not_where_the_packs_before_end_is_refused() raises:
    # Edited: the u64 first cell (pack record + 16) of pack 1 (0; the packs
    # before it end at 1) and of pack 0 (1; nothing is before it).
    var b = l2()
    put_u64(b, pack_at(1) + 16, 0)
    expect(
        b,
        "PACK_CELL_FIRST",
        1,
        pack_fault(1, "first cell 0, the packs before it end at 1"),
    )
    var c = l2()
    put_u64(c, pack_at(0) + 16, 1)
    expect(
        c,
        "PACK_CELL_FIRST",
        0,
        pack_fault(0, "first cell 1, the packs before it end at 0"),
    )


def test_keys_that_run_on_past_the_last_pack_are_keys_length() raises:
    # Edited: the key byte count (section 4), 79 (it still fits before the
    # names, at 1040).
    var b = l2()
    set_count(b, 4, 79)
    recrc(b)
    expect(
        b,
        "KEYS_LENGTH",
        -1,
        PREFIX + "the keys do not end where the last pack's key ends",
    )


def test_cells_that_are_not_the_packs_cells_together_are_cell_total() raises:
    # Edited: the cell count (section 3), 2 and 0; the packs have 3.
    var counts: List[UInt64] = [2, 0]
    for i in range(len(counts)):
        var b = l2()
        set_count(b, 3, counts[i])
        recrc(b)
        expect(
            b,
            "CELL_TOTAL",
            -1,
            PREFIX + String(counts[i]) + " cells for packs of 3",
        )


def test_list_with_no_packs_has_keys_that_end_nowhere() raises:
    # Edited: the pack count (section 2), 0.
    var b = l2()
    set_count(b, 2, 0)
    recrc(b)
    expect(
        b,
        "KEYS_LENGTH",
        -1,
        PREFIX + "the keys do not end where the last pack's key ends",
    )


def test_list_with_no_packs_and_no_keys_has_cells_no_pack_owns() raises:
    # Edited: the pack count (section 2) and the key byte count (section 4),
    # both 0; the three cells are no pack's.
    var b = l2()
    set_count(b, 2, 0)
    set_count(b, 4, 0)
    recrc(b)
    expect(b, "CELL_TOTAL", -1, PREFIX + "3 cells for packs of 0")


# ---- ranges ---------------------------------------------------------------------


def range_fault(i: Int) -> String:
    return (
        PREFIX
        + "range "
        + String(i)
        + ": no such pack, empty, or past the end of its pack"
    )


def test_range_naming_no_pack_is_a_range_fault() raises:
    # Edited: the u32 pack (range record + 0) of range 0: 2, 3, 2^32 - 1.
    var packs: List[UInt64] = [2, 3, U32_MAX]
    for i in range(len(packs)):
        var b = l2()
        put_u32(b, range_at(0), packs[i])
        expect(b, "RANGE", 0, range_fault(0))


def test_empty_range_is_a_range_fault() raises:
    # Edited: the u64 length (range record + 16) of range 0.
    var b = l2()
    put_u64(b, range_at(0) + 16, 0)
    expect(b, "RANGE", 0, range_fault(0))


def test_range_past_the_end_of_its_pack_is_a_range_fault() raises:
    # Edited: range 0 (pack 0, 12 bytes): offset 0 and length 13; then
    # offset 12 and length 1.
    var b = l2()
    put_u64(b, range_at(0) + 8, 0)
    put_u64(b, range_at(0) + 16, 13)
    expect(b, "RANGE", 0, range_fault(0))
    var c = l2()
    put_u64(c, range_at(0) + 8, 12)
    put_u64(c, range_at(0) + 16, 1)
    expect(c, "RANGE", 0, range_fault(0))


def test_range_ending_exactly_at_the_end_of_its_pack_is_not_refused() raises:
    # Edited: range 0: offset 11, length 1 (pack 0 is 12 bytes).
    var b = l2()
    put_u64(b, range_at(0) + 8, 11)
    put_u64(b, range_at(0) + 16, 1)
    opens(b)


def test_range_whose_offset_plus_length_overflows_is_a_range_fault() raises:
    # Edited: range 0: offset 2^64 - 1, length 2.
    var b = l2()
    put_u64(b, range_at(0) + 8, U64_MAX)
    put_u64(b, range_at(0) + 16, 2)
    expect(b, "RANGE", 0, range_fault(0))


def test_bad_range_is_reported_with_its_number() raises:
    # Edited: the length of range 1 (the last), 0.
    var b = l2()
    put_u64(b, range_at(1) + 16, 0)
    expect(b, "RANGE", 1, range_fault(1))


def test_range_is_judged_against_its_own_pack() raises:
    # Edited: range 1 (offset 512 KiB, 1 MiB) names pack 0, 12 bytes.
    var b = l2()
    put_u32(b, range_at(1), 0)
    expect(b, "RANGE", 1, range_fault(1))


# ---- extension records -----------------------------------------------------------


def ext_fault(at: Int, what: String) -> String:
    return PREFIX + "extension at byte " + String(at) + ": " + what


def test_extension_record_longer_than_the_section_is_truncated() raises:
    # Appended: one record of tag 1 and length 100, then of length 2^32 - 1,
    # with no payload.
    var lengths: List[UInt64] = [100, U32_MAX]
    for i in range(len(lengths)):
        var b = with_ext(record(1, lengths[i], List[UInt8]()))
        expect(b, "EXTENSION_TRUNCATED", 0, ext_fault(0, "truncated"))


def test_extension_record_whose_padding_runs_past_the_section_is_truncated() raises:
    # Appended: tag 1, length 9, 8 payload bytes: 9 pad to 16, the record is
    # 24 bytes and the section 16.
    var b = with_ext(record(1, 9, filled(8, 1)))
    expect(b, "EXTENSION_TRUNCATED", 0, ext_fault(0, "truncated"))


def test_second_extension_record_cut_short_is_truncated_at_its_offset() raises:
    # Appended: a record of 16 bytes (tag 1, length 3), then tag 2 with
    # length 9 and no payload.
    var payload = record(1, 3, filled(3, 1))
    assert_equal(len(payload), 16)
    extend(payload, record(2, 9, List[UInt8]()))
    var b = with_ext(payload)
    expect(b, "EXTENSION_TRUNCATED", 16, ext_fault(16, "truncated"))


def test_extension_records_that_fit_and_are_not_required_are_skipped() raises:
    # Appended: tag 1 (8 bytes of payload), tag 0x7fffffff (3 bytes, padded)
    # and tag 5 (none).
    var payload = record(1, 8, filled(8, 9))
    extend(payload, record(0x7FFFFFFF, 3, filled(3, 1)))
    extend(payload, record(5, 0, List[UInt8]()))
    opens(with_ext(payload))


def test_required_extension_tag_is_refused_with_the_tag() raises:
    # Appended: one record, tag 0x80000000, 0x80000001, 0xffffffff.
    var tags: List[UInt64] = [0x80000000, 0x80000001, U32_MAX]
    for i in range(len(tags)):
        var b = with_ext(record(tags[i], 0, List[UInt8]()))
        expect(
            b,
            "EXTENSION_REQUIRED",
            0,
            ext_fault(0, "unknown required tag 0x" + hex_of(tags[i], 1)),
        )


def test_required_tag_after_skipped_records_is_refused_at_its_offset() raises:
    # Appended: tag 1 (16 bytes), tag 2 (8 bytes), then tag 0x80000007.
    var payload = record(1, 3, filled(3, 1))
    extend(payload, record(2, 0, List[UInt8]()))
    extend(payload, record(0x80000007, 4, filled(4, 1)))
    expect(
        with_ext(payload),
        "EXTENSION_REQUIRED",
        24,
        ext_fault(24, "unknown required tag 0x80000007"),
    )


def test_required_record_that_is_also_truncated_is_truncated() raises:
    # Appended: tag 0x80000001 with length 100 and no payload.
    var b = with_ext(record(0x80000001, 100, List[UInt8]()))
    expect(b, "EXTENSION_TRUNCATED", 0, ext_fault(0, "truncated"))


# ---- the order of the checks ------------------------------------------------------


def test_packs_ranges_extensions_and_entries_are_judged_in_that_order() raises:
    # Edited: the root entry's kind and mode (u16 at 192 + 12) to 0, a
    # broken entry.
    var root = PREFIX + "entry 0: the root is not a directory with no name and parent 0"
    var b = l2()
    put_u16(b, ENTRIES_AT + 12, 0)
    expect(b, "ROOT", 0, root)
    # Appended: a required extension record: the extension is reported.
    var c = l2()
    put_u16(c, ENTRIES_AT + 12, 0)
    append_ext(c, record(0x80000000, 0, List[UInt8]()))
    expect(
        c,
        "EXTENSION_REQUIRED",
        0,
        ext_fault(0, "unknown required tag 0x80000000"),
    )
    # Edited: range 0 empty: the range is reported.
    put_u64(c, range_at(0) + 16, 0)
    expect(c, "RANGE", 0, range_fault(0))
    # Edited: pack 0 of size 0: the pack is reported.
    put_u64(c, pack_at(0) + 8, 0)
    expect(c, "PACK_EMPTY", 0, pack_fault(0, "size 0"))


def test_header_fault_is_reported_before_any_pack_fault() raises:
    # Edited: the cell shift byte at 21 (19) and pack 0's size (0).
    var b = l2()
    b[21] = 19
    put_u64(b, pack_at(0) + 8, 0)
    recrc(b)
    expect(b, "CELL_SHIFT", -1, HEADER + "default cell shift 19, not 20")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

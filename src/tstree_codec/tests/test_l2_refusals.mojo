# =============================================================================
# tstree_codec/tests/test_l2_refusals.mojo -- every way `TreeListL2` refuses
# an L2 tree list before its packs: the magic, the header and the places of
# the sections, each by refusal name, index and whole message.
# =============================================================================
#
# Each test copies tierstore's L2 fixture (tests/fixtures/tree_list_l2.bin: a
# 192-byte header, nine entries, two packs of three cells in all, two ranges,
# no extension records) into a `List[UInt8]`, edits named little-endian fields
# in place (the comment of each test says which), sets the header's CRC-32C
# again where the test aims at a later check, and opens the copy.
#
#   magic and lists of other releases
#   * a version 1 list, a version 2 list, a lone `{` and a lone version 2
#     magic are refused `V1_LIST`, unsupported; a prefix of the version 2
#     magic that is not the magic, a cut or wrong L2 magic, an empty object,
#     zeros and text are `BAD_MAGIC`; the magic alone is `HEADER_TRUNCATED`
#   * the newer fixture (longer header, an extension record) opens to the
#     tree of the first; a minor version above 0 is ignored
#   header
#   * a header cut before 192 bytes is `HEADER_TRUNCATED`; a full header with
#     nothing behind it has its entry section past the end
#   * a major version other than 1 is `UNKNOWN_LIST_VERSION`, judged before
#     the header length and the CRC
#   * a header length below 192, not a multiple of 8, or past the object is
#     `HEADER_LENGTH` with the length; one equal to the object is not; a
#     longer valid header puts the entry section inside it
#   * a flipped header byte, or CRC byte, is `CRC` with the computed and the
#     stored value, over as many bytes as the length field says
#   * flags are `REQUIRED_FLAGS` (after the CRC); a cell digest other than 1
#     is `UNKNOWN_CELL_DIGEST` (after the flags); a default cell shift other
#     than 20 is `CELL_SHIFT` (after the cell digest)
#   sections
#   * a misaligned section, one that begins before the end of the one before
#     it, one of 2^32 or more records, one past the end, one whose end
#     overflows: `MISALIGNED`, `OVERLAP`, `TOO_MANY`, `PAST_END` with the
#     section number and name, for each of the eight sections, and the edge
#     of a range section that just fits
#   * no entries, a digest count that is not the entry count, an extension
#     section that is not a multiple of 8 bytes
# The refusals of the packs, ranges and extension records are in
# test_l2_pack_refusals.mojo, those of the entries, the tree id and the
# projection in test_l2_entry_refusals.mojo.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from hashing import crc32c
from tstree_codec import TreeListL2, TstreeError
from tstr_codec import TreeDigest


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


# ---- the fixture ---------------------------------------------------------------


def test_fixture_layout_is_the_one_these_tests_edit() raises:
    var b = l2()
    assert_equal(len(b), OBJECT_LEN)
    assert_equal(Int(get_le(b, LEN_AT, 4)), 192)
    assert_equal(Int(get_le(b, CRC_AT, 4)), 0xB2933A67)
    assert_equal(header_crc(b, 192), UInt32(0xB2933A67))
    var offsets: List[Int] = [192, 480, 768, 864, 960, 1040, 1080, 1128]
    var counts: List[Int] = [9, 9, 2, 3, 78, 40, 2, 0]
    for i in range(8):
        assert_equal(sec_off(b, i), offsets[i])
        assert_equal(sec_count(b, i), counts[i])
    assert_equal(ENTRIES_AT, offsets[0])
    assert_equal(PACKS_AT, offsets[2])
    assert_equal(KEYS_AT, offsets[4])
    assert_equal(NAMES_AT, offsets[5])
    assert_equal(RANGES_AT, offsets[6])
    assert_equal(EXT_AT, offsets[7])
    opens(b)


def test_fixture_header_names_the_tree_the_version_2_list_hashes_to() raises:
    var b = l2()
    var v2 = read_file(V2_PATH)
    var id = TreeDigest.from_bytes(Span(b)[24:56]).value()
    assert_equal(id, TreeDigest.of(Span(v2)))


def test_newer_fixture_opens_with_its_longer_header_and_extension() raises:
    var newer = read_file(L2_NEWER_PATH)
    assert_equal(Int(get_le(newer, LEN_AT, 4)), 200)
    var list = TreeListL2.open(Span(newer))
    var base = l2()
    var id = TreeDigest.from_bytes(Span(base)[24:56]).value()
    assert_equal(list.tree_id(), id)
    assert_equal(list.len(), 9)


def test_minor_version_above_0_is_ignored() raises:
    # Edited: the u16 minor version at 10.
    var base = l2()
    var id = TreeDigest.from_bytes(Span(base)[24:56]).value()
    var minors: List[UInt64] = [1, 7, 0xFFFF]
    for i in range(len(minors)):
        var b = l2()
        put_u16(b, 10, minors[i])
        recrc(b)
        var list = TreeListL2.open(Span(b))
        assert_equal(list.tree_id(), id)
        assert_equal(list.len(), 9)


# ---- the magic and the lists of other releases ---------------------------------


def test_version_1_json_list_is_refused_as_v1_list() raises:
    expect_unsupported(
        read_file(V1_PATH), "V1_LIST", "tree list not supported: v1_list"
    )


def test_version_2_tstree_list_is_refused_as_v1_list() raises:
    expect_unsupported(
        read_file(V2_PATH), "V1_LIST", "tree list not supported: v1_list"
    )


def test_lone_brace_and_lone_version_2_magic_are_refused_as_v1_list() raises:
    var cases: List[String] = ["{", "TSTREE\0\0"]
    for i in range(len(cases)):
        expect_unsupported(
            text(cases[i]), "V1_LIST", "tree list not supported: v1_list"
        )


def test_tstree_prefix_that_is_not_the_version_2_magic_is_bad_magic() raises:
    var cases: List[String] = [
        "TSTREE",
        "TSTREE\0",
        "TSTREE\0\x01",
        "TSTREE\x01\0",
        "TSTREF\0\0",
        "tstree\0\0",
        " TSTREE\0\0",
        "XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX",
    ]
    for i in range(len(cases)):
        expect(text(cases[i]), "BAD_MAGIC", -1, PREFIX + "bad magic")


def test_l2_magic_wrong_or_cut_short_is_bad_magic() raises:
    var cases: List[String] = ["TSL2TREF", "TSL2TRE", "tsl2tree", "XSL2TREE", "TSL2"]
    for i in range(len(cases)):
        expect(text(cases[i]), "BAD_MAGIC", -1, PREFIX + "bad magic")


def test_empty_object_is_bad_magic() raises:
    expect(List[UInt8](), "BAD_MAGIC", -1, PREFIX + "bad magic")


def test_zeros_ones_and_text_are_bad_magic() raises:
    expect(filled(4096, 0), "BAD_MAGIC", -1, PREFIX + "bad magic")
    expect(filled(192, 0xFF), "BAD_MAGIC", -1, PREFIX + "bad magic")
    expect(text("hello, not a list"), "BAD_MAGIC", -1, PREFIX + "bad magic")


def test_l2_magic_alone_is_header_truncated_not_bad_magic() raises:
    expect(text("TSL2TREE"), "HEADER_TRUNCATED", -1, HEADER + "truncated")


# ---- the header -----------------------------------------------------------------


def test_header_cut_before_192_bytes_is_truncated() raises:
    var b = l2()
    var lengths: List[Int] = [8, 9, 100, 191]
    for i in range(len(lengths)):
        var cut = List[UInt8]()
        for k in range(lengths[i]):
            cut.append(b[k])
        expect(cut, "HEADER_TRUNCATED", -1, HEADER + "truncated")


def test_full_header_with_nothing_behind_it_has_its_entry_section_past_the_end() raises:
    var b = l2()
    var cut = List[UInt8]()
    for k in range(192):
        cut.append(b[k])
    expect(
        cut, "PAST_END", 0, HEADER + "the entry section is past the end"
    )


def test_major_other_than_1_is_unknown_list_version() raises:
    # Edited: the u16 major version at 8.
    var majors: List[UInt64] = [0, 2, 3, 0xFFFF]
    for i in range(len(majors)):
        var b = l2()
        put_u16(b, 8, majors[i])
        recrc(b)
        expect_unsupported(
            b,
            "UNKNOWN_LIST_VERSION",
            "tree list not supported: unknown_version",
        )


def test_major_is_judged_before_the_header_length_and_the_crc() raises:
    # Edited: major 2 at 8 and the header length at 16 (3); the CRC is stale.
    var b = l2()
    put_u16(b, 8, 2)
    put_u32(b, LEN_AT, 3)
    expect_unsupported(
        b, "UNKNOWN_LIST_VERSION", "tree list not supported: unknown_version"
    )


def test_header_length_below_192_not_a_multiple_of_8_or_past_object_is_refused() raises:
    # Edited: the u32 header length at 16. The object is 1128 bytes.
    var lengths: List[UInt64] = [
        0, 8, 184, 191, 193, 196, 201, 1136, 1200, 0xFFFFFFF8, U32_MAX
    ]
    for i in range(len(lengths)):
        var b = l2()
        put_u32(b, LEN_AT, lengths[i])
        expect(
            b,
            "HEADER_LENGTH",
            -1,
            HEADER + "bad header length " + String(lengths[i]),
        )


def test_header_length_equal_to_the_object_passes_the_length_check() raises:
    # Edited: the header length at 16, 1128 (the whole object); the CRC
    # stored is that of 192 bytes, so the CRC is what is refused.
    var b = l2()
    put_u32(b, LEN_AT, 1128)
    var computed = header_crc(b, 1128)
    expect(
        b,
        "CRC",
        -1,
        HEADER
        + "crc32c 0x"
        + hex_of(UInt64(computed), 8)
        + ", the header says 0x"
        + hex_of(0xB2933A67, 8),
    )


def test_crc_covers_as_many_bytes_as_the_header_length_says() raises:
    # Edited: the header length at 16, 200: eight bytes of the first section
    # join the header, and the CRC stored is that of the first 192.
    var b = l2()
    put_u32(b, LEN_AT, 200)
    var computed = header_crc(b, 200)
    expect(
        b,
        "CRC",
        -1,
        HEADER
        + "crc32c 0x"
        + hex_of(UInt64(computed), 8)
        + ", the header says 0x"
        + hex_of(0xB2933A67, 8),
    )


def test_longer_header_with_a_valid_crc_overlaps_the_entry_section() raises:
    # Edited: the header length at 16 (200) and the CRC set again: the entry
    # section, at 192, begins inside the header.
    var b = l2()
    put_u32(b, LEN_AT, 200)
    recrc(b)
    expect(
        b, "OVERLAP", 0, HEADER + "the entry section overlaps the one before it"
    )


def test_flipped_header_byte_is_a_crc_fault_with_computed_and_stored() raises:
    # Edited: one bit of the byte at 24 (tree id), 40 (tree id), 10 (minor),
    # 22 (reserved), 56 (entry section offset), 70 (a count), 184 (reserved),
    # 20 (cell digest), 12 (flags), no CRC set again.
    var ats: List[Int] = [24, 40, 10, 22, 56, 70, 184, 20, 12]
    for i in range(len(ats)):
        var b = l2()
        b[ats[i]] ^= 0x01
        var computed = header_crc(b, 192)
        assert_true(UInt64(computed) != 0xB2933A67)
        expect(
            b,
            "CRC",
            -1,
            HEADER
            + "crc32c 0x"
            + hex_of(UInt64(computed), 8)
            + ", the header says 0x"
            + hex_of(0xB2933A67, 8),
        )


def test_flipped_crc_byte_is_a_crc_fault_stating_both_values() raises:
    # Edited: one bit of the stored CRC, the byte at 188.
    var b = l2()
    b[CRC_AT] ^= 0x10
    expect(
        b,
        "CRC",
        -1,
        HEADER
        + "crc32c 0x"
        + hex_of(0xB2933A67, 8)
        + ", the header says 0x"
        + hex_of(0xB2933A67 ^ 0x10, 8),
    )


def test_required_flags_are_refused_with_the_flags() raises:
    # Edited: the u32 flags at 12.
    var flags: List[UInt64] = [1, 2, 0x80000000, U32_MAX]
    for i in range(len(flags)):
        var b = l2()
        put_u32(b, 12, flags[i])
        recrc(b)
        expect(
            b,
            "REQUIRED_FLAGS",
            -1,
            HEADER + "unknown required flags 0x" + hex_of(flags[i], 1),
        )


def test_crc_is_judged_before_the_flags() raises:
    # Edited: flags 1 at 12, the CRC stale.
    var b = l2()
    put_u32(b, 12, 1)
    assert_equal(String(open_refusal(b).refusal), "CRC")


def test_unknown_cell_digest_is_refused_as_unknown_cell_digest() raises:
    # Edited: the cell digest byte at 20.
    var digests: List[UInt8] = [0, 2, 3, 255]
    for i in range(len(digests)):
        var b = l2()
        b[20] = digests[i]
        recrc(b)
        expect_unsupported(
            b,
            "UNKNOWN_CELL_DIGEST",
            "tree list not supported: unknown_cell_digest",
        )


def test_flags_are_judged_before_the_cell_digest_and_it_before_the_shift() raises:
    # Edited: flags 1 at 12 and cell digest 2 at 20.
    var b = l2()
    put_u32(b, 12, 1)
    b[20] = 2
    recrc(b)
    expect(b, "REQUIRED_FLAGS", -1, HEADER + "unknown required flags 0x1")
    # Edited: cell digest 2 at 20 and cell shift 19 at 21.
    var c = l2()
    c[20] = 2
    c[21] = 19
    recrc(c)
    expect_unsupported(
        c, "UNKNOWN_CELL_DIGEST", "tree list not supported: unknown_cell_digest"
    )


def test_default_cell_shift_other_than_20_is_refused_with_the_shift() raises:
    # Edited: the cell shift byte at 21.
    var shifts: List[UInt8] = [0, 12, 19, 21, 64, 255]
    for i in range(len(shifts)):
        var b = l2()
        b[21] = shifts[i]
        recrc(b)
        expect(
            b,
            "CELL_SHIFT",
            -1,
            HEADER
            + "default cell shift "
            + String(shifts[i])
            + ", not 20",
        )


# ---- the places of the sections --------------------------------------------------


def test_misaligned_section_is_refused_with_its_number_and_name() raises:
    # Edited: the offset of section i, one more than where it is.
    for i in range(8):
        var b = l2()
        set_section(b, i, UInt64(sec_off(b, i) + 1), UInt64(sec_count(b, i)))
        recrc(b)
        expect(
            b,
            "MISALIGNED",
            i,
            HEADER + "the " + section_name(i) + " section is not 8-byte aligned",
        )


def test_section_before_the_end_of_the_one_before_is_an_overlap() raises:
    # Edited: the offset of section i: 184 for the entries (inside the
    # header), else 8 before the section before it begins.
    for i in range(8):
        var b = l2()
        var offset = 184 if i == 0 else sec_off(b, i - 1) - 8
        set_section(b, i, UInt64(offset), UInt64(sec_count(b, i)))
        recrc(b)
        expect(
            b,
            "OVERLAP",
            i,
            HEADER
            + "the "
            + section_name(i)
            + " section overlaps the one before it",
        )


def test_section_beginning_inside_the_records_of_the_one_before_is_an_overlap() raises:
    # Edited: the names section offset (5) moved to the last 8 bytes of the
    # key bytes (78 bytes from 960, so from 1024).
    var b = l2()
    set_section(b, 5, 1024, UInt64(sec_count(b, 5)))
    recrc(b)
    expect(
        b, "OVERLAP", 5, HEADER + "the name section overlaps the one before it"
    )


def test_section_grown_into_the_next_is_reported_at_the_next_section() raises:
    # Edited: the entry count (section 0) 10: 320 bytes from 192 end at 512,
    # past where the sha256 section begins (480).
    var b = l2()
    set_count(b, 0, 10)
    recrc(b)
    expect(
        b, "OVERLAP", 1, HEADER + "the sha256 section overlaps the one before it"
    )


def test_count_of_2_to_the_32_or_more_is_too_many_in_every_section() raises:
    # Edited: the count of section i.
    var counts: List[UInt64] = [1 << 32, (1 << 32) + 1, U64_MAX]
    for i in range(8):
        for k in range(len(counts)):
            var b = l2()
            set_count(b, i, counts[k])
            recrc(b)
            expect(
                b,
                "TOO_MANY",
                i,
                HEADER
                + "the "
                + section_name(i)
                + " section has more than 2^32 - 1 records or bytes",
            )


def test_count_of_2_to_the_32_minus_1_is_past_the_end_in_every_section() raises:
    # Edited: the count of section i.
    for i in range(8):
        var b = l2()
        set_count(b, i, U32_MAX)
        recrc(b)
        expect(
            b,
            "PAST_END",
            i,
            HEADER + "the " + section_name(i) + " section is past the end",
        )


def test_range_section_one_record_past_the_end_is_refused_and_one_that_fits_is_not() raises:
    # Edited: the range count (section 6). Two records end at the object's end.
    var b = l2()
    set_count(b, 6, 2)
    recrc(b)
    opens(b)
    set_count(b, 6, 3)
    recrc(b)
    expect(
        b, "PAST_END", 6, HEADER + "the range section is past the end"
    )


def test_section_whose_offset_plus_size_overflows_is_past_the_end() raises:
    # Edited: section i at offset 2^64 - 8, one record.
    for i in range(8):
        var b = l2()
        set_section(b, i, U64_MAX - 7, 1)
        recrc(b)
        expect(
            b,
            "PAST_END",
            i,
            HEADER + "the " + section_name(i) + " section is past the end",
        )


def test_empty_extension_section_past_the_end_is_past_the_end() raises:
    # Edited: the extension section at 1136 (8 past the object), no bytes.
    var b = l2()
    set_section(b, 7, 1136, 0)
    recrc(b)
    expect(
        b, "PAST_END", 7, HEADER + "the extension section is past the end"
    )


def test_entry_count_0_is_refused() raises:
    # Edited: the entry count (section 0).
    var b = l2()
    set_count(b, 0, 0)
    recrc(b)
    expect(b, "ENTRY_COUNT", -1, HEADER + "no entries")


def test_digest_count_other_than_the_entry_count_is_refused_with_it() raises:
    # Edited: the digest count (section 1): 1 and 0; then the entry count
    # (section 0), 8, against 9 digests.
    var one = l2()
    set_count(one, 1, 1)
    recrc(one)
    expect(
        one,
        "DIGEST_COUNT",
        -1,
        HEADER + "1 digests for another count of entries",
    )
    var none = l2()
    set_count(none, 1, 0)
    recrc(none)
    expect(
        none,
        "DIGEST_COUNT",
        -1,
        HEADER + "0 digests for another count of entries",
    )
    var fewer = l2()
    set_count(fewer, 0, 8)
    recrc(fewer)
    expect(
        fewer,
        "DIGEST_COUNT",
        -1,
        HEADER + "9 digests for another count of entries",
    )


def test_extension_count_that_is_not_a_multiple_of_8_is_refused() raises:
    # Edited: the object grown by 16 zero bytes and the extension count
    # (section 7) set to 1, 4, 7, 9 or 15; the section fits.
    var counts: List[UInt64] = [1, 4, 7, 9, 15]
    for i in range(len(counts)):
        var b = with_ext(filled(16, 0))
        set_count(b, 7, counts[i])
        recrc(b)
        expect(
            b,
            "EXTENSION_LENGTH",
            -1,
            HEADER
            + "an extension section of "
            + String(counts[i])
            + " bytes, not a multiple of 8",
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

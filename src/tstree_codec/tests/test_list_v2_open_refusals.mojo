# =============================================================================
# tstree_codec/tests/test_list_v2_open_refusals.mojo — every refusal of
# `TreeListV2`'s open (header, sections, keys, ranges) by name, index and whole
# message, each limit at its edge, and the order the checks run in.
# =============================================================================
#
# The objects are copies of tierstore's `tree_list_v2.bin` (tests/fixtures/
# README.md names its origin) with specific little-endian fields edited, or
# objects laid out by `Parts` with the sections each at the next multiple of
# 8. The fixture's layout, which the edits rely on: the header (64 bytes);
# 9 entries at 0x40; 9 digests at 0x160; the 3 key offsets of its 2 keys at
# 0x280; 78 key bytes at 0x290; 40 name bytes at 0x2e0; 2 ranges at 0x308; the
# object ends at 0x338. Each test holds that:
#   * the fixture opens with its two keys and two ranges;
#   * an object of 256 MiB and one byte is `TOO_LARGE`, by `TreeListV2.open`
#     and by `ListImage.open`, before its magic is read; one of 256 MiB is
#     judged by its magic;
#   * a v1 list, empty bytes, 7 bytes of the magic or a changed magic byte is
#     `BAD_MAGIC`, and the magic alone, or any cut of the header below 64
#     bytes, is `HEADER_TRUNCATED` (the magic is checked before the length);
#   * major versions 0, 2 and 65535 are `UNSUPPORTED_VERSION`, and every
#     nonzero required-flags word (0x1, 0x10, 0x80000000, 0xffffffff) is
#     `REQUIRED_FLAGS`, quoted in lowercase hex;
#   * the minor version, the flags byte of every entry record and bytes after
#     the last section are ignored: the tree is the fixture's;
#   * a section whose offset is 4 past a multiple of 8 is `MISALIGNED`, one
#     that begins before the end of the section before it (the entries before
#     byte 64 too) is `OVERLAP`, and one that runs past the object is
#     `PAST_END`, each with its section number as the index and its name in
#     the message; the count that still fits is accepted (read as an overlap
#     of the next section) and the count one more is past the end, for every
#     section, and a count of 2^32 - 1 is past the end;
#   * no entries is `ENTRY_COUNT`, and a count of digests other than the
#     count of entries (8 against 9, 9 against 8) is `DIGEST_COUNT`;
#   * a first key offset other than 0 is `KEY_START`; an empty key (or one
#     whose end is before its start) is `KEY_EMPTY`; a key of 1025 bytes is
#     `KEY_TOO_LONG` and one of 1024 is accepted; 0xff, a stray continuation
#     byte, a cut sequence, an overlong form (two, three or four bytes), a
#     surrogate, a code point above U+10FFFF and a third byte that is not a
#     continuation byte are `KEY_NOT_UTF8`, while letters and the code points
#     at the edges of each form are accepted; a key end past the blob, or a
#     last offset short of the blob, is `KEYS_LENGTH` (an end of 2^32 - 1 is
#     a key over 1024 bytes first);
#   * a range of a key number past the keys, of length 0, or whose offset and
#     length add past 2^64 - 1 is `RANGE` with its own number; offset 0 with
#     length 2^64 - 1 is accepted;
#   * the checks run in the order of the format: magic, length, version,
#     flags, each section in turn (aligned, overlap, past end), entry count,
#     digest count, keys, ranges; open does not walk the entries.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import TreeDigest, TreeLimits
from tstree_codec import (
    MAX_TREE_LIST_BYTES,
    ListImage,
    ListRange,
    NoSpans,
    TreeListV2,
    TstreeError,
)


comptime FIXTURE = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime V1_FIXTURE = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime U64_MAX: UInt64 = 0xFFFFFFFFFFFFFFFF

comptime ENTRIES_AT = 0x40
comptime KEY_OFFSETS_AT = 0x280
comptime KEYS_AT = 0x290
comptime RANGES_AT = 0x308

comptime DIR_MODE = 0x11ED
comptime FILE_MODE = 0x01A4

comptime BAD_MAGIC = "not a version 2 tree list: bad magic"
comptime TRUNCATED = "tree list header: truncated"
comptime KEYS_LENGTH = "tree list header: the key offsets do not end at the end of the keys"


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _put_le(mut b: List[UInt8], at: Int, v: UInt64, width: Int):
    for i in range(width):
        b[at + i] = UInt8(Int((v >> UInt64(8 * i)) & UInt64(0xFF)))


def _append_le(mut b: List[UInt8], v: UInt64, width: Int):
    for i in range(width):
        b.append(UInt8(Int((v >> UInt64(8 * i)) & UInt64(0xFF))))


def _get_u32(b: List[UInt8], at: Int) -> Int:
    var v = 0
    for i in range(4):
        v += Int(b[at + i]) << (8 * i)
    return v


def _prefix(bytes: List[UInt8], n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(bytes[i])
    return out^


def _section_name(i: Int) -> String:
    if i == 0:
        return "entry"
    if i == 1:
        return "sha256"
    if i == 2:
        return "key offset"
    if i == 3:
        return "key"
    if i == 4:
        return "name"
    return "range"


def _fixture_end(i: Int) -> Int:
    """Where section `i` of the fixture ends."""
    if i == 0:
        return 0x160
    if i == 1:
        return 0x280
    if i == 2:
        return 0x28C
    if i == 3:
        return 0x2DE
    if i == 4:
        return 0x308
    return 0x338


def _offset_at(i: Int) -> Int:
    return 16 + 8 * i


def _count_at(i: Int) -> Int:
    return 20 + 8 * i


def _misaligned(i: Int) -> String:
    return (
        "tree list header: the "
        + _section_name(i)
        + " section is not 8-byte aligned"
    )


def _overlap(i: Int) -> String:
    return (
        "tree list header: the "
        + _section_name(i)
        + " section overlaps the one before it"
    )


def _past_end(i: Int) -> String:
    return (
        "tree list header: the " + _section_name(i) + " section is past the end"
    )


def _range_message(i: Int) -> String:
    return (
        "tree list range "
        + String(i)
        + ": no such key, empty, or past 2^64"
    )


def _open_error(bytes: List[UInt8]) -> Optional[TstreeError]:
    """The error the open of `bytes` raises, or none when it opens."""
    try:
        _ = TreeListV2.open(Span(bytes))
    except e:
        return Optional[TstreeError](e.copy())
    return None


def _expect(
    err: Optional[TstreeError],
    refusal: StaticString,
    index: Int,
    message: String,
    note: String,
) raises:
    assert_true(Bool(err), note + ": accepted")
    ref e = err.value()
    assert_equal(String(e.refusal), String(refusal), note)
    assert_equal(e.index, index, note)
    assert_equal(e.message, message, note)
    assert_equal(String(e), message, note)


def _expect_open(
    bytes: List[UInt8],
    refusal: StaticString,
    index: Int,
    message: String,
    note: String,
) raises:
    _expect(_open_error(bytes), refusal, index, message, note)


def _assert_opens(bytes: List[UInt8], note: String) raises:
    var err = _open_error(bytes)
    if err:
        assert_true(False, note + ": refused " + err.value().message)


def _root_of(bytes: List[UInt8]) raises -> TreeDigest:
    var list = TreeListV2.open(Span(bytes))
    var sink = NoSpans()
    var tree = list.build(TreeLimits(), sink)
    return tree.root


struct Parts(Movable):
    """The six sections of an object; `object` lays them out after a header,
    each at the next multiple of 8, so that a test changes one part."""

    var entries: List[UInt8]
    var digests: List[UInt8]
    var key_offsets: List[UInt8]
    var keys: List[UInt8]
    var names: List[UInt8]
    var ranges: List[UInt8]

    def __init__(out self):
        self.entries = List[UInt8]()
        self.digests = List[UInt8]()
        self.key_offsets = List[UInt8]()
        self.keys = List[UInt8]()
        self.names = List[UInt8]()
        self.ranges = List[UInt8]()

    def object(self) -> List[UInt8]:
        var header = List[UInt8]()
        # The magic "TSTREE\0\0", major 1, minor 0, no required flags.
        var magic: List[UInt8] = [0x54, 0x53, 0x54, 0x52, 0x45, 0x45, 0, 0]
        header.extend(Span(magic))
        _append_le(header, 1, 2)
        _append_le(header, 0, 2)
        _append_le(header, 0, 4)
        for _ in range(48):
            header.append(0)
        var body = List[UInt8]()
        _place(header, body, 0, self.entries, len(self.entries) // 32)
        _place(header, body, 1, self.digests, len(self.digests) // 32)
        _place(header, body, 2, self.key_offsets, len(self.key_offsets) // 4 - 1)
        _place(header, body, 3, self.keys, len(self.keys))
        _place(header, body, 4, self.names, len(self.names))
        _place(header, body, 5, self.ranges, len(self.ranges) // 24)
        header.extend(Span(body))
        return header^


def _place(
    mut header: List[UInt8],
    mut body: List[UInt8],
    section: Int,
    data: List[UInt8],
    count: Int,
):
    while len(body) % 8 != 0:
        body.append(0)
    _put_le(header, _offset_at(section), UInt64(64 + len(body)), 4)
    _put_le(header, _count_at(section), UInt64(count), 4)
    body.extend(Span(data))


def _entry(
    mut out: List[UInt8],
    parent: Int,
    name_off: Int,
    x: Int,
    kind_mode: Int,
    name_len: Int,
    a: UInt64,
    b: UInt64,
):
    _append_le(out, UInt64(parent), 4)
    _append_le(out, UInt64(name_off), 4)
    _append_le(out, UInt64(x), 4)
    _append_le(out, UInt64(kind_mode), 2)
    out.append(UInt8(name_len))
    out.append(0)
    _append_le(out, a, 8)
    _append_le(out, b, 8)


def _fill(mut out: List[UInt8], byte: Int, count: Int):
    for _ in range(count):
        out.append(UInt8(byte))


def _key_parts(offsets: List[Int], keys: List[UInt8]) -> Parts:
    """A root with two files, the given key offsets and key bytes, no ranges."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 2, 0)
    _entry(p.entries, 0, 0, 0, FILE_MODE, 1, 0, 4)
    _entry(p.entries, 0, 1, 0, FILE_MODE, 1, 8, 4)
    _fill(p.digests, 0, 32)
    _fill(p.digests, 0x11, 32)
    _fill(p.digests, 0x22, 32)
    for i in range(len(offsets)):
        _append_le(p.key_offsets, UInt64(offsets[i]), 4)
    p.keys = keys.copy()
    p.names.append(0x61)
    p.names.append(0x62)
    return p^


def _keys_of(length: Int, byte: Int) -> List[UInt8]:
    var out = List[UInt8]()
    _fill(out, byte, length)
    return out^


# -----------------------------------------------------------------------------
# The fixture
# -----------------------------------------------------------------------------


def test_fixture_opens_with_its_keys_entries_and_ranges() raises:
    var bytes = _read(FIXTURE)
    var list = TreeListV2.open(Span(bytes))
    assert_equal(list.len(), 9)
    assert_true(not list.is_empty())
    var keys = list.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "cas/l/" + _repeat("3", 64))
    assert_equal(keys[1], "out/a1/0")
    var ranges = list.ranges()
    assert_equal(len(ranges), 2)
    assert_true(ranges[0] == ListRange(UInt32(0), UInt64(0), UInt64(12)))
    assert_true(
        ranges[1] == ListRange(UInt32(1), UInt64(524288), UInt64(1048576))
    )


# -----------------------------------------------------------------------------
# Magic, length, version, flags
# -----------------------------------------------------------------------------


def _image_error(bytes: List[UInt8]) -> Optional[TstreeError]:
    """The error `ListImage.open` of `bytes` raises, or none when it opens."""
    var sink = NoSpans()
    try:
        _ = ListImage.open(Span(bytes), TreeLimits(), sink)
    except e:
        return Optional[TstreeError](e.copy())
    return None


def test_an_object_over_256_mib_is_refused_too_large_before_its_magic() raises:
    var bytes = List[UInt8](length=MAX_TREE_LIST_BYTES + 1, fill=0)
    var message = "tree list too large: 268435457 bytes, at most 268435456"
    _expect_open(bytes, "TOO_LARGE", -1, message, "by open")
    _expect(_image_error(bytes), "TOO_LARGE", -1, message, "by the image")
    # One byte less is within the bound: its magic is read.
    _ = bytes.pop()
    _expect_open(
        bytes,
        "BAD_MAGIC",
        -1,
        "not a version 2 tree list: bad magic",
        "at the bound",
    )


def test_other_magic_refused_bad_magic() raises:
    var v1 = _read(V1_FIXTURE)
    _expect_open(v1, "BAD_MAGIC", -1, BAD_MAGIC, "a version 1 list")
    var empty = List[UInt8]()
    _expect_open(empty, "BAD_MAGIC", -1, BAD_MAGIC, "empty")
    var bytes = _read(FIXTURE)
    _expect_open(_prefix(bytes, 7), "BAD_MAGIC", -1, BAD_MAGIC, "7 bytes of magic")
    _expect_open(_prefix(bytes, 1), "BAD_MAGIC", -1, BAD_MAGIC, "1 byte of magic")
    for at in range(8):
        var changed = bytes.copy()
        changed[at] = changed[at] ^ 1
        _expect_open(
            changed, "BAD_MAGIC", -1, BAD_MAGIC, "magic byte " + String(at)
        )


def test_header_cut_below_64_bytes_refused_truncated() raises:
    var bytes = _read(FIXTURE)
    for n in range(8, 64):
        _expect_open(
            _prefix(bytes, n),
            "HEADER_TRUNCATED",
            -1,
            TRUNCATED,
            "cut at " + String(n),
        )


def test_header_of_64_bytes_is_read_and_its_sections_are_past_the_end() raises:
    var bytes = _read(FIXTURE)
    _expect_open(
        _prefix(bytes, 64), "PAST_END", 0, _past_end(0), "the header alone"
    )


def test_unsupported_major_version_refused() raises:
    var versions: List[Int] = [0, 2, 3, 65535]
    for i in range(len(versions)):
        var bytes = _read(FIXTURE)
        _put_le(bytes, 8, UInt64(versions[i]), 2)
        _expect_open(
            bytes,
            "UNSUPPORTED_VERSION",
            -1,
            "unsupported tree list version " + String(versions[i]),
            "major " + String(versions[i]),
        )


def test_required_flags_refused_in_lowercase_hex() raises:
    var flags: List[Int] = [0x1, 0x10, 0x80000000, 0xFFFFFFFF]
    var texts: List[String] = ["0x1", "0x10", "0x80000000", "0xffffffff"]
    for i in range(len(flags)):
        var bytes = _read(FIXTURE)
        _put_le(bytes, 12, UInt64(flags[i]), 4)
        _expect_open(
            bytes,
            "REQUIRED_FLAGS",
            -1,
            "tree list header: unknown required flags " + texts[i],
            texts[i],
        )


def test_minor_version_record_flags_and_trailing_bytes_are_ignored() raises:
    var bytes = _read(FIXTURE)
    var root = _root_of(bytes)
    var minor = bytes.copy()
    _put_le(minor, 10, 7, 2)
    assert_true(_root_of(minor) == root)
    var minor_max = bytes.copy()
    _put_le(minor_max, 10, 65535, 2)
    assert_true(_root_of(minor_max) == root)
    # The flags byte (offset 15) of each of the 9 entry records.
    var flagged = bytes.copy()
    for i in range(9):
        flagged[ENTRIES_AT + 32 * i + 15] = 0xFF
    assert_true(_root_of(flagged) == root)
    var trailing = bytes.copy()
    for i in range(13):
        trailing.append(UInt8(0xA5))
    assert_true(_root_of(trailing) == root)
    assert_equal(TreeListV2.open(Span(trailing)).len(), 9)


def test_magic_length_version_flags_checked_in_that_order() raises:
    var bytes = _read(FIXTURE)
    # Short and of another major version: truncated first.
    var short = _prefix(bytes, 63)
    _put_le(short, 8, 2, 2)
    _expect_open(short, "HEADER_TRUNCATED", -1, TRUNCATED, "length before version")
    # Another magic and a short header: the magic first.
    var other = _prefix(bytes, 20)
    other[0] = 0x58
    _expect_open(other, "BAD_MAGIC", -1, BAD_MAGIC, "magic before length")
    # Another major version and unknown flags: the version first.
    var both = bytes.copy()
    _put_le(both, 8, 2, 2)
    _put_le(both, 12, 1, 4)
    _expect_open(
        both,
        "UNSUPPORTED_VERSION",
        -1,
        "unsupported tree list version 2",
        "version before flags",
    )
    # Unknown flags and a misaligned section: the flags first.
    var flagged = bytes.copy()
    _put_le(flagged, 12, 1, 4)
    _put_le(flagged, _offset_at(0), UInt64(ENTRIES_AT + 4), 4)
    _expect_open(
        flagged,
        "REQUIRED_FLAGS",
        -1,
        "tree list header: unknown required flags 0x1",
        "flags before sections",
    )


# -----------------------------------------------------------------------------
# Sections
# -----------------------------------------------------------------------------


def test_section_offset_off_by_4_refused_misaligned_with_its_number() raises:
    for i in range(6):
        var bytes = _read(FIXTURE)
        var offset = _get_u32(bytes, _offset_at(i))
        _put_le(bytes, _offset_at(i), UInt64(offset + 4), 4)
        _expect_open(
            bytes,
            "MISALIGNED",
            i,
            _misaligned(i),
            "section " + String(i),
        )


def test_section_before_the_end_of_the_one_before_refused_overlap() raises:
    for i in range(6):
        var bytes = _read(FIXTURE)
        var previous_end = 64 if i == 0 else _fixture_end(i - 1)
        # The aligned offset just before the end of what comes before.
        var offset = ((previous_end - 1) // 8) * 8
        _put_le(bytes, _offset_at(i), UInt64(offset), 4)
        _expect_open(
            bytes,
            "OVERLAP",
            i,
            _overlap(i),
            "section " + String(i) + " at " + String(offset),
        )


def test_entries_before_the_header_end_refused_overlap() raises:
    var bytes = _read(FIXTURE)
    _put_le(bytes, _offset_at(0), 0, 4)
    _expect_open(bytes, "OVERLAP", 0, _overlap(0), "entries at 0")
    _put_le(bytes, _offset_at(0), 56, 4)
    _expect_open(bytes, "OVERLAP", 0, _overlap(0), "entries at 56")


def _edge(section: Int, fits: Int, past: Int) raises:
    """The count `fits` leaves the section inside the object (the section
    after it then begins inside it), the count `past` does not."""
    var bytes = _read(FIXTURE)
    _put_le(bytes, _count_at(section), UInt64(fits), 4)
    _expect_open(
        bytes,
        "OVERLAP",
        section + 1,
        _overlap(section + 1),
        "section " + String(section) + " count " + String(fits),
    )
    _put_le(bytes, _count_at(section), UInt64(past), 4)
    _expect_open(
        bytes,
        "PAST_END",
        section,
        _past_end(section),
        "section " + String(section) + " count " + String(past),
    )


def test_section_count_one_past_the_object_refused_past_end() raises:
    _edge(0, 23, 24)
    _edge(1, 14, 15)
    _edge(2, 45, 46)
    _edge(3, 168, 169)
    _edge(4, 88, 89)
    var bytes = _read(FIXTURE)
    _put_le(bytes, _count_at(5), 3, 4)
    _expect_open(bytes, "PAST_END", 5, _past_end(5), "3 ranges")


def test_section_count_of_2_to_the_32_minus_1_refused_past_end() raises:
    for i in range(6):
        var bytes = _read(FIXTURE)
        _put_le(bytes, _count_at(i), 0xFFFFFFFF, 4)
        _expect_open(
            bytes, "PAST_END", i, _past_end(i), "section " + String(i)
        )


def test_sections_are_checked_in_order_each_by_aligned_overlap_past_end() raises:
    # Section 0 misaligned and section 1 past the end: section 0.
    var first = _read(FIXTURE)
    _put_le(first, _offset_at(0), UInt64(ENTRIES_AT + 4), 4)
    _put_le(first, _count_at(1), 0xFFFFFFFF, 4)
    _expect_open(first, "MISALIGNED", 0, _misaligned(0), "earlier section first")
    # Misaligned and before the end of the section before: misaligned.
    var both = _read(FIXTURE)
    _put_le(both, _offset_at(1), 0x15C, 4)
    _expect_open(both, "MISALIGNED", 1, _misaligned(1), "aligned before overlap")
    # Overlapping and past the end: overlap.
    var overlapping = _read(FIXTURE)
    _put_le(overlapping, _offset_at(5), 0x300, 4)
    _put_le(overlapping, _count_at(5), 0xFFFFFFFF, 4)
    _expect_open(
        overlapping, "OVERLAP", 5, _overlap(5), "overlap before past end"
    )
    # No entries and a range section past the end: every section first.
    var empty = _read(FIXTURE)
    _put_le(empty, _count_at(0), 0, 4)
    _put_le(empty, _count_at(5), 0xFFFFFFFF, 4)
    _expect_open(empty, "PAST_END", 5, _past_end(5), "sections before counts")


# -----------------------------------------------------------------------------
# Counts
# -----------------------------------------------------------------------------


def test_no_entries_refused_entry_count() raises:
    var bytes = _read(FIXTURE)
    _put_le(bytes, _count_at(0), 0, 4)
    _expect_open(
        bytes,
        "ENTRY_COUNT",
        -1,
        "tree list header: bad entry count 0",
        "no entries",
    )


def test_digests_of_another_count_than_entries_refused() raises:
    var fewer = _read(FIXTURE)
    _put_le(fewer, _count_at(1), 8, 4)
    _expect_open(
        fewer,
        "DIGEST_COUNT",
        -1,
        "tree list header: 8 digests for another count of entries",
        "8 digests",
    )
    var more = _read(FIXTURE)
    _put_le(more, _count_at(0), 8, 4)
    _expect_open(
        more,
        "DIGEST_COUNT",
        -1,
        "tree list header: 9 digests for another count of entries",
        "9 digests of 8 entries",
    )
    var none = _read(FIXTURE)
    _put_le(none, _count_at(1), 0, 4)
    _expect_open(
        none,
        "DIGEST_COUNT",
        -1,
        "tree list header: 0 digests for another count of entries",
        "no digests",
    )


def test_entry_count_checked_before_digest_count_and_digests_before_keys() raises:
    var none = _read(FIXTURE)
    _put_le(none, _count_at(0), 0, 4)
    _expect_open(
        none,
        "ENTRY_COUNT",
        -1,
        "tree list header: bad entry count 0",
        "entry count first",
    )
    var digests = _read(FIXTURE)
    _put_le(digests, _count_at(1), 8, 4)
    _put_le(digests, KEY_OFFSETS_AT, 1, 4)
    _expect_open(
        digests,
        "DIGEST_COUNT",
        -1,
        "tree list header: 8 digests for another count of entries",
        "digest count before keys",
    )


# -----------------------------------------------------------------------------
# Keys
# -----------------------------------------------------------------------------


def test_first_key_offset_other_than_0_refused_key_start() raises:
    var offsets: List[Int] = [1, 0x45, 0xFFFFFFFF]
    for i in range(len(offsets)):
        var bytes = _read(FIXTURE)
        _put_le(bytes, KEY_OFFSETS_AT, UInt64(offsets[i]), 4)
        _expect_open(
            bytes,
            "KEY_START",
            0,
            "tree list key 0: does not begin at 0",
            "first offset " + String(offsets[i]),
        )


def test_empty_key_refused_key_empty_with_its_number() raises:
    # Key offsets 0, 0x46, 0x4e are the fixture's; each case edits one.
    var first = _read(FIXTURE)
    _put_le(first, KEY_OFFSETS_AT + 4, 0, 4)
    _expect_open(
        first, "KEY_EMPTY", 0, "tree list key 0: empty", "key 0 of 0 bytes"
    )
    var second = _read(FIXTURE)
    _put_le(second, KEY_OFFSETS_AT + 8, 0x46, 4)
    _expect_open(
        second, "KEY_EMPTY", 1, "tree list key 1: empty", "key 1 of 0 bytes"
    )
    var backwards = _read(FIXTURE)
    _put_le(backwards, KEY_OFFSETS_AT + 8, 0x45, 4)
    _expect_open(
        backwards,
        "KEY_EMPTY",
        1,
        "tree list key 1: empty",
        "key 1 ends before it begins",
    )


def test_key_of_1024_bytes_accepted_and_1025_refused_key_too_long() raises:
    var ok = _key_parts([0, 1024], _keys_of(1024, 0x61))
    _assert_opens(ok.object(), "1024 bytes")
    var long = _key_parts([0, 1025], _keys_of(1025, 0x61))
    _expect_open(
        long.object(),
        "KEY_TOO_LONG",
        0,
        "tree list key 0: over 1024 bytes",
        "1025 bytes",
    )
    var second = _key_parts([0, 1, 1026], _keys_of(1026, 0x61))
    _expect_open(
        second.object(),
        "KEY_TOO_LONG",
        1,
        "tree list key 1: over 1024 bytes",
        "key 1 of 1025 bytes",
    )
    # A length over the limit is refused before an end past the blob.
    var past = _key_parts([0, 2000], _keys_of(10, 0x61))
    _expect_open(
        past.object(),
        "KEY_TOO_LONG",
        0,
        "tree list key 0: over 1024 bytes",
        "too long before the end of the blob",
    )


def _bad_utf8(i: Int) -> List[UInt8]:
    """A stray continuation byte, a cut two-byte and three-byte sequence, an
    overlong form, a surrogate, a code point above U+10FFFF, overlong
    three-byte and four-byte forms, and a third byte below and above the
    continuation bytes."""
    var out = List[UInt8]()
    if i == 0:
        out.append(0x80)
    elif i == 1:
        out.append(0x61)
        out.append(0xC3)
    elif i == 2:
        out.append(0xC0)
        out.append(0x80)
    elif i == 3:
        out.append(0xED)
        out.append(0xA0)
        out.append(0x80)
    elif i == 4:
        out.append(0xF4)
        out.append(0x90)
        out.append(0x80)
        out.append(0x80)
    elif i == 5:
        out.append(0xE2)
        out.append(0x82)
    elif i == 6:
        out.append(0xE0)
        out.append(0x9F)
        out.append(0x80)
    elif i == 7:
        out.append(0xF0)
        out.append(0x8F)
        out.append(0x80)
        out.append(0x80)
    elif i == 8:
        out.append(0xE2)
        out.append(0x82)
        out.append(0x41)
    else:
        out.append(0xE2)
        out.append(0x82)
        out.append(0xC0)
    return out^


def _good_utf8() -> List[UInt8]:
    """The first three-byte and four-byte code points past the overlong
    forms, the last below the surrogates, and U+10FFFF."""
    var out: List[UInt8] = [
        0xE0, 0xA0, 0x80,
        0xF0, 0x90, 0x80, 0x80,
        0xED, 0x9F, 0xBF,
        0xF4, 0x8F, 0xBF, 0xBF,
    ]
    return out^


def test_key_that_is_not_utf8_refused_with_its_number() raises:
    var first = _read(FIXTURE)
    first[KEYS_AT] = 0xFF
    _expect_open(
        first, "KEY_NOT_UTF8", 0, "tree list key 0: not UTF-8", "0xff in key 0"
    )
    var second = _read(FIXTURE)
    second[KEYS_AT + 0x46 + 3] = 0xFF
    _expect_open(
        second, "KEY_NOT_UTF8", 1, "tree list key 1: not UTF-8", "0xff in key 1"
    )
    for i in range(10):
        var form = _bad_utf8(i)
        var p = _key_parts([0, len(form)], form)
        _expect_open(
            p.object(),
            "KEY_NOT_UTF8",
            0,
            "tree list key 0: not UTF-8",
            "form " + String(i),
        )
    var letters = List[UInt8]()
    letters.append(0xC3)
    letters.append(0xA9)
    letters.append(0xE2)
    letters.append(0x82)
    letters.append(0xAC)
    var ok = _key_parts([0, 5], letters)
    _assert_opens(ok.object(), "a two-byte and a three-byte letter")
    var edges = _good_utf8()
    var at_edges = _key_parts([0, len(edges)], edges)
    _assert_opens(at_edges.object(), "code points at the edges of each form")


def test_keys_checked_in_order_each_by_empty_long_blob_utf8() raises:
    # Key 0 not UTF-8 and key 1 empty: key 0.
    var bytes = _read(FIXTURE)
    bytes[KEYS_AT] = 0xFF
    _put_le(bytes, KEY_OFFSETS_AT + 8, 0x46, 4)
    _expect_open(
        bytes, "KEY_NOT_UTF8", 0, "tree list key 0: not UTF-8", "key 0 first"
    )
    # A key start other than 0 and an empty key 0: the start.
    var start = _read(FIXTURE)
    _put_le(start, KEY_OFFSETS_AT, 0x46, 4)
    _expect_open(
        start, "KEY_START", 0, "tree list key 0: does not begin at 0", "start"
    )


def test_key_end_past_the_blob_or_last_offset_short_refused_keys_length() raises:
    var last_short = _read(FIXTURE)
    _put_le(last_short, KEY_OFFSETS_AT + 8, 0x4D, 4)
    _expect_open(last_short, "KEYS_LENGTH", -1, KEYS_LENGTH, "last offset short")
    var last_past = _read(FIXTURE)
    _put_le(last_past, KEY_OFFSETS_AT + 8, 0x4F, 4)
    _expect_open(last_past, "KEYS_LENGTH", -1, KEYS_LENGTH, "last offset past")
    var middle_past = _read(FIXTURE)
    _put_le(middle_past, KEY_OFFSETS_AT + 4, 0x50, 4)
    _expect_open(middle_past, "KEYS_LENGTH", -1, KEYS_LENGTH, "key 0 past")
    # An end of 2^32 - 1 makes key 1 over 1024 bytes, which is checked before
    # the blob is: tierstore's order.
    var huge = _read(FIXTURE)
    _put_le(huge, KEY_OFFSETS_AT + 8, 0xFFFFFFFF, 4)
    _expect_open(
        huge,
        "KEY_TOO_LONG",
        1,
        "tree list key 1: over 1024 bytes",
        "offset 2^32 - 1",
    )
    # Keys the blob has more bytes than: the last offset is short.
    var spare = _key_parts([0, 2], _keys_of(3, 0x61))
    _expect_open(spare.object(), "KEYS_LENGTH", -1, KEYS_LENGTH, "a spare byte")


# -----------------------------------------------------------------------------
# Ranges
# -----------------------------------------------------------------------------


def test_range_of_a_missing_key_refused_with_its_number() raises:
    var keys: List[Int] = [2, 3, 0xFFFFFFFF]
    for i in range(len(keys)):
        var first = _read(FIXTURE)
        _put_le(first, RANGES_AT, UInt64(keys[i]), 4)
        _expect_open(
            first,
            "RANGE",
            0,
            _range_message(0),
            "range 0 of key " + String(keys[i]),
        )
        var second = _read(FIXTURE)
        _put_le(second, RANGES_AT + 24, UInt64(keys[i]), 4)
        _expect_open(
            second,
            "RANGE",
            1,
            _range_message(1),
            "range 1 of key " + String(keys[i]),
        )


def test_empty_range_refused() raises:
    var first = _read(FIXTURE)
    _put_le(first, RANGES_AT + 16, 0, 8)
    _expect_open(first, "RANGE", 0, _range_message(0), "range 0 of length 0")
    var second = _read(FIXTURE)
    _put_le(second, RANGES_AT + 24 + 16, 0, 8)
    _expect_open(second, "RANGE", 1, _range_message(1), "range 1 of length 0")


def _overflowing_range(offset: UInt64, len: UInt64, note: String) raises:
    var bytes = _read(FIXTURE)
    _put_le(bytes, RANGES_AT + 24 + 8, offset, 8)
    _put_le(bytes, RANGES_AT + 24 + 16, len, 8)
    _expect_open(bytes, "RANGE", 1, _range_message(1), note)


def test_range_ending_past_2_to_the_64_minus_1_refused() raises:
    _overflowing_range(U64_MAX, 1, "offset 2^64 - 1, length 1")
    _overflowing_range(1, U64_MAX, "offset 1, length 2^64 - 1")
    _overflowing_range(U64_MAX - 1, 2, "offset 2^64 - 2, length 2")
    _overflowing_range(
        0x8000000000000000, 0x8000000000000001, "two halves and one more"
    )


def test_range_up_to_2_to_the_64_minus_1_accepted() raises:
    var bytes = _read(FIXTURE)
    _put_le(bytes, RANGES_AT + 8, 0, 8)
    _put_le(bytes, RANGES_AT + 16, U64_MAX, 8)
    _put_le(bytes, RANGES_AT + 24 + 8, U64_MAX - 1, 8)
    _put_le(bytes, RANGES_AT + 24 + 16, 1, 8)
    var list = TreeListV2.open(Span(bytes))
    var ranges = list.ranges()
    assert_equal(len(ranges), 2)
    assert_true(ranges[0] == ListRange(UInt32(0), UInt64(0), U64_MAX))
    assert_true(ranges[1] == ListRange(UInt32(1), U64_MAX - 1, UInt64(1)))


def test_keys_checked_before_ranges() raises:
    var bytes = _read(FIXTURE)
    _put_le(bytes, KEY_OFFSETS_AT, 1, 4)
    _put_le(bytes, RANGES_AT, 9, 4)
    _expect_open(
        bytes,
        "KEY_START",
        0,
        "tree list key 0: does not begin at 0",
        "key before range",
    )


def test_open_does_not_walk_the_entries() raises:
    # A root that is a file is a fault of the walk, which `build` makes.
    var p = _key_parts([0, 1], _keys_of(1, 0x6B))
    _put_le(p.entries, 12, UInt64(FILE_MODE), 2)
    var bytes = p.object()
    var list = TreeListV2.open(Span(bytes))
    assert_equal(list.len(), 3)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

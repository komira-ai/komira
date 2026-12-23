# =============================================================================
# tstree_codec/tests/test_l2_entry_refusals.mojo -- every way `TreeListL2`
# refuses the entries of an L2 tree list, and every way `open_sidecar` refuses
# a list for the tree it was asked for, by refusal name, index and whole
# message. The refusals of the magic, the header, the sections, the packs,
# the ranges and the extension records are in test_l2_refusals.mojo and
# test_l2_pack_refusals.mojo.
# =============================================================================
#
# Each test copies tierstore's L2 fixture (tests/fixtures/tree_list_l2.bin:
# entries 0 root; 1 bin, 2 include, 3 lib (a link), 4 share, 5 tmp; 6 bin/cc,
# 7 include/empty.h, 8 share/doc.txt) into a `List[UInt8]`, edits named
# little-endian fields of its entry records, names or digests in place (the
# comment of each test says which), and opens the copy. The version 2 list
# (tests/fixtures/tree_list_v2.bin) is the fixture's projection, byte for
# byte; a projection test edits the same field of both copies.
#
#   entries
#   * a root that is not a directory, has a parent or has a name: `ROOT`
#   * an unknown kind, a wrong parent (judged before the kind), a first child
#     that is not the next entry, a child count past the entries left (and
#     at the edge of them), a directory before the children of the ones
#     before it: `UNKNOWN_KIND`, `PARENT`, `CHILDREN`, `UNREACHABLE`
#   * entries no directory holds: `ORPHANS`, from the first of them
#   * a name past the end of the names (and one ending exactly at it), an
#     empty name, `.`, `..`, a name with `/` or NUL or not UTF-8, names that
#     only look like dot names; siblings equal, out of order, a prefix before
#     its extension and after it, the same name in two directories
#   * a file in no pack, one past its pack's end (and one ending at it, by
#     offset, by size, by overflow, in a pack of its own), an empty file with
#     another digest than that of no bytes, a file made empty by its size
#   * a link target that is empty, past the names (and one ending at their
#     end), overflowing, not UTF-8 or with a NUL; a target with `/` and dots
#     is a target; a bad name is reported before a bad target
#   tree id and projection
#   * a missing sidecar, a version 1 or 2 list, another tree, a header that
#     names a tree other than its entries' projection hashes to
#   * the projection hash follows an edit of a name, a file digest, a pack
#     key, a range, a mode; the cell digests and the pack flags are not in
#     it; `check_tree_id` and `open_sidecar` raise `PROJECTION` with the
#     digest found; an open error is reported before the tree id is judged
# =============================================================================


from std.testing import TestSuite, assert_equal, assert_true

from hashing import crc32c
from tstree_codec import TreeListL2, TstreeError, open_sidecar
from tstr_codec import TreeDigest


comptime L2_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2.bin"
comptime V1_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"

comptime PREFIX = "tree list L2: "
comptime LEN_AT = 16
comptime CRC_AT = 188
comptime SECTIONS_AT = 56
# Where the fixture's records are (checked by test_fixture_layout).
comptime ENTRIES_AT = 192
comptime PACKS_AT = 768
comptime KEYS_AT = 960
comptime NAMES_AT = 1040
comptime RANGES_AT = 1080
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


def header_crc(b: List[UInt8], length: Int) -> UInt32:
    """The CRC-32C of the first `length` bytes with the CRC field read as 0."""
    var copy = b.copy()
    put_u32(copy, CRC_AT, 0)
    return crc32c(Span(copy)[0:length])


def recrc(mut b: List[UInt8]):
    """Sets the CRC field to the CRC of the header the length field names."""
    var crc = header_crc(b, Int(get_le(b, LEN_AT, 4)))
    put_u32(b, CRC_AT, UInt64(crc))


def pack_at(i: Int) -> Int:
    return PACKS_AT + 48 * i


def range_at(i: Int) -> Int:
    return RANGES_AT + 24 * i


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


def opens(bytes: List[UInt8]) raises:
    var list = TreeListL2.open(Span(bytes))
    assert_equal(list.len(), 9)


# ---- entry helpers ---------------------------------------------------------------

comptime DIGESTS_AT = 480


def ent(i: Int) -> Int:
    """Where entry `i` is. Fields: parent u32 at 0, name offset u32 at 4,
    pack or first child u32 at 8, kind and mode u16 at 12, name length u8 at
    14, file offset / child count / target offset u64 at 16, file size /
    target length u64 at 24."""
    return ENTRIES_AT + 32 * i


def entry_fault(i: Int, what: String) -> String:
    return PREFIX + "entry " + String(i) + ": " + what


def id_of(b: List[UInt8]) -> TreeDigest:
    """The tree id the header at 24 names."""
    return TreeDigest.from_bytes(Span(b)[24:56]).value()


def digest_of_fill(value: UInt8) -> TreeDigest:
    var bytes = filled(32, value)
    return TreeDigest.from_bytes(Span(bytes)).value()


def renamed_bin(name: List[UInt8]) raises -> List[UInt8]:
    """The fixture with entry 1 (`bin`, the first child of the root, whose
    name is the first 3 names bytes) named `name` (at most 3 bytes)."""
    var b = l2()
    for i in range(len(name)):
        b[NAMES_AT + i] = name[i]
    b[ent(1) + 14] = UInt8(len(name))
    return b^


def sidecar_refusal(fetched: List[UInt8], id: TreeDigest) raises -> TstreeError:
    try:
        _ = open_sidecar(Optional(Span(fetched).as_imm()), id)
    except e:
        return e.copy()
    raise Error("test: the sidecar was opened")


def missing_sidecar_refusal(
    anchor: List[UInt8], id: TreeDigest
) raises -> TstreeError:
    try:
        _ = open_sidecar[origin_of(anchor)](None, id)
    except e:
        return e.copy()
    raise Error("test: a missing sidecar was opened")


def check_id_refusal(bytes: List[UInt8]) raises -> TstreeError:
    """The error `check_tree_id` raises for the list `bytes`."""
    var list = TreeListL2.open(Span(bytes))
    try:
        list.check_tree_id()
    except e:
        return e.copy()
    raise Error("test: the tree id was accepted")


def projection_message(found: TreeDigest) -> String:
    return (
        PREFIX
        + "the version 2 list it holds hashes to "
        + found.hex()
        + ", not to its tree id"
    )


def expect_projection(edited_l2: List[UInt8], edited_v2: List[UInt8]) raises:
    """`edited_l2` opens, and is not of the tree its header names: the
    projection hashes to the digest of `edited_v2`, which the refusals of
    `check_tree_id` and `open_sidecar` carry."""
    var id = id_of(edited_l2)
    var found = TreeDigest.of(Span(edited_v2))
    assert_true(found != id)
    var list = TreeListL2.open(Span(edited_l2))
    assert_equal(list.projection_digest(), found)
    check(
        check_id_refusal(edited_l2),
        "PROJECTION",
        -1,
        projection_message(found),
    )
    check(
        sidecar_refusal(edited_l2, id),
        "PROJECTION",
        -1,
        projection_message(found),
    )


def v2_sec(v2: List[UInt8], i: Int) -> Int:
    """Where section `i` of a version 2 list is (entries, sha256s, key
    offsets, keys, names, ranges)."""
    return Int(get_le(v2, 16 + 8 * i, 4))


# ---- the root --------------------------------------------------------------------


def test_root_that_is_not_a_directory_is_root() raises:
    # Edited: the kind and mode u16 of entry 0: a file, a link, kind 3, kind
    # 15.
    var root = entry_fault(
        0, "the root is not a directory with no name and parent 0"
    )
    var kind_modes: List[UInt64] = [0, 0x2000, 0x3000, 0xF1ED]
    for i in range(len(kind_modes)):
        var b = l2()
        put_u16(b, ent(0) + 12, kind_modes[i])
        expect(b, "ROOT", 0, root)


def test_root_whose_parent_is_not_0_is_root() raises:
    # Edited: the parent u32 of entry 0.
    var b = l2()
    put_u32(b, ent(0), 1)
    expect(
        b,
        "ROOT",
        0,
        entry_fault(0, "the root is not a directory with no name and parent 0"),
    )


def test_root_with_a_name_is_root() raises:
    # Edited: the name length byte of entry 0.
    var b = l2()
    b[ent(0) + 14] = 1
    expect(
        b,
        "ROOT",
        0,
        entry_fault(0, "the root is not a directory with no name and parent 0"),
    )


# ---- kinds, children, parents, orphans -------------------------------------------


def test_unknown_kind_is_refused_with_the_kind() raises:
    # Edited: the kind and mode u16 of entry 1: kind 3, 4, 15, mode 0644.
    var kinds: List[Int] = [3, 4, 15]
    for i in range(len(kinds)):
        var b = l2()
        put_u16(b, ent(1) + 12, UInt64((kinds[i] << 12) | 0o644))
        expect(
            b,
            "UNKNOWN_KIND",
            1,
            entry_fault(1, "unknown kind " + String(kinds[i])),
        )


def test_child_whose_parent_is_another_entry_is_parent_with_that_number() raises:
    # Edited: the parent u32 of entry 2 (7), of entry 6 (0, the root) and of
    # entry 4 (2^32 - 1, past the entries).
    var b = l2()
    put_u32(b, ent(2), 7)
    expect(
        b,
        "PARENT",
        2,
        entry_fault(2, "parent 7 is not the directory that holds it"),
    )
    var c = l2()
    put_u32(c, ent(6), 0)
    expect(
        c,
        "PARENT",
        6,
        entry_fault(6, "parent 0 is not the directory that holds it"),
    )
    var d = l2()
    put_u32(d, ent(4), U32_MAX)
    expect(
        d,
        "PARENT",
        4,
        entry_fault(
            4, "parent 4294967295 is not the directory that holds it"
        ),
    )


def test_parent_is_judged_before_the_kind() raises:
    # Edited: the parent of entry 1 (2) and its kind (3).
    var b = l2()
    put_u32(b, ent(1), 2)
    put_u16(b, ent(1) + 12, 3 << 12)
    expect(
        b,
        "PARENT",
        1,
        entry_fault(1, "parent 2 is not the directory that holds it"),
    )


def test_root_whose_first_child_is_not_entry_1_is_children() raises:
    # Edited: the first child u32 of entry 0: 0, 2, 9.
    var firsts: List[UInt64] = [0, 2, 9]
    for i in range(len(firsts)):
        var b = l2()
        put_u32(b, ent(0) + 8, firsts[i])
        expect(
            b,
            "CHILDREN",
            0,
            entry_fault(
                0, "children not where the breadth-first order puts them"
            ),
        )


def test_directory_whose_children_run_past_the_last_entry_is_children() raises:
    # Edited: the child count u64 of entry 0 (eight entries follow it): 9 and
    # 2^64 - 1.
    var counts: List[UInt64] = [9, U64_MAX]
    for i in range(len(counts)):
        var b = l2()
        put_u64(b, ent(0) + 16, counts[i])
        expect(
            b,
            "CHILDREN",
            0,
            entry_fault(
                0, "children not where the breadth-first order puts them"
            ),
        )


def test_directory_with_as_many_children_as_entries_left_reads_them_as_children() raises:
    # Edited: the child count of entry 0, 8: entry 6 is then a child of the
    # root, but its parent is 1.
    var b = l2()
    put_u64(b, ent(0) + 16, 8)
    expect(
        b,
        "PARENT",
        6,
        entry_fault(6, "parent 1 is not the directory that holds it"),
    )


def test_directory_whose_first_child_is_not_after_the_children_before_it_is_children() raises:
    # Edited: the first child u32 of entry 2 (include, 7): 6 and 8.
    var firsts: List[UInt64] = [6, 8]
    for i in range(len(firsts)):
        var b = l2()
        put_u32(b, ent(2) + 8, firsts[i])
        expect(
            b,
            "CHILDREN",
            2,
            entry_fault(
                2, "children not where the breadth-first order puts them"
            ),
        )


def test_directory_that_no_directory_holds_is_unreachable() raises:
    # Edited: the child count of entry 0, 0: entry 1, a directory, comes
    # before any children.
    var b = l2()
    put_u64(b, ent(0) + 16, 0)
    expect(
        b,
        "UNREACHABLE",
        1,
        entry_fault(
            1,
            "a directory before the children of the directories before it",
        ),
    )


def test_entries_no_directory_holds_are_orphans_from_the_first_of_them() raises:
    # Edited: include (2) and share (4) hold 0 children, share and tmp (5)
    # begin at 7: entries 7 and 8 are held by none.
    var b = l2()
    put_u64(b, ent(2) + 16, 0)
    put_u64(b, ent(4) + 16, 0)
    put_u32(b, ent(4) + 8, 7)
    put_u32(b, ent(5) + 8, 7)
    expect(
        b,
        "ORPHANS",
        7,
        PREFIX + "entries from 7 on are in no directory",
    )
    # Edited: share (4) holds 0 children, tmp (5) begins at 8: entry 8 alone.
    var c = l2()
    put_u64(c, ent(4) + 16, 0)
    put_u32(c, ent(5) + 8, 8)
    expect(
        c,
        "ORPHANS",
        8,
        PREFIX + "entries from 8 on are in no directory",
    )


# ---- names ------------------------------------------------------------------------


def test_name_past_the_end_of_the_names_is_name_bounds() raises:
    # Edited: the name offset u32 of entry 1: 2^32 - 1, 2^24, 38 (a name of 3
    # bytes from 38 ends at 41; the names are 40 bytes).
    var offsets: List[UInt64] = [U32_MAX, 1 << 24, 38]
    for i in range(len(offsets)):
        var b = l2()
        put_u32(b, ent(1) + 4, offsets[i])
        expect(
            b,
            "NAME_BOUNDS",
            1,
            entry_fault(1, "name past the end of the names"),
        )


def test_name_ending_exactly_at_the_end_of_the_names_is_not_refused() raises:
    # Edited: the name offset of entry 5 (tmp, the last child of the root),
    # 37: "txt", which sorts after "share".
    var b = l2()
    put_u32(b, ent(5) + 4, 37)
    opens(b)
    # Edited: 38: the same 3 bytes would end at 41.
    var c = l2()
    put_u32(c, ent(5) + 4, 38)
    expect(
        c, "NAME_BOUNDS", 5, entry_fault(5, "name past the end of the names")
    )


def test_name_of_no_bytes_is_bad_name() raises:
    # Edited: the name length byte of entry 1, 0.
    var b = l2()
    b[ent(1) + 14] = 0
    expect(b, "BAD_NAME", 1, entry_fault(1, "bad name"))


def test_names_dot_dot_dot_slash_nul_and_not_utf8_are_bad_name() raises:
    # Edited: the first 3 bytes of the names and the length of entry 1
    # (`bin`) to each of these names.
    var names: List[List[UInt8]] = [
        text("."),
        text(".."),
        text("a/b"),
        text("/"),
        text("a\0b"),
        text("\0"),
        text("/ab"),
        List[UInt8]([UInt8(0xC3), UInt8(0x28), UInt8(0x41)]),
        List[UInt8]([UInt8(0xFF)]),
    ]
    for i in range(len(names)):
        expect(renamed_bin(names[i]), "BAD_NAME", 1, entry_fault(1, "bad name"))


def test_names_that_only_look_like_dot_names_are_not_refused() raises:
    var names: List[String] = ["...", ".a", "a.", "..a", "a.."]
    for i in range(len(names)):
        opens(renamed_bin(text(names[i])))


def test_siblings_with_the_same_name_are_not_ascending() raises:
    # Edited: the name offset (0) and length (3) of entry 2 are entry 1's.
    var b = l2()
    put_u32(b, ent(2) + 4, 0)
    b[ent(2) + 14] = 3
    expect(
        b,
        "NOT_ASCENDING",
        2,
        entry_fault(2, "name not after its sibling's"),
    )


def test_siblings_out_of_order_are_not_ascending() raises:
    # Edited: the name offset and length of entries 1 and 2 swapped:
    # "include" then "bin".
    var b = l2()
    put_u32(b, ent(1) + 4, 3)
    b[ent(1) + 14] = 7
    put_u32(b, ent(2) + 4, 0)
    b[ent(2) + 14] = 3
    expect(
        b,
        "NOT_ASCENDING",
        2,
        entry_fault(2, "name not after its sibling's"),
    )


def test_prefix_sorts_before_its_extension_and_not_after_it() raises:
    # Edited: entry 2's name is "bi" (offset 0, length 2) after entry 1's
    # "bin": not ascending.
    var b = l2()
    put_u32(b, ent(2) + 4, 0)
    b[ent(2) + 14] = 2
    expect(
        b,
        "NOT_ASCENDING",
        2,
        entry_fault(2, "name not after its sibling's"),
    )
    # Edited: entry 1's name is "bi" (length 2) and entry 2's is "bin": the
    # prefix comes first, and the list opens.
    var c = l2()
    c[ent(1) + 14] = 2
    put_u32(c, ent(2) + 4, 0)
    c[ent(2) + 14] = 3
    opens(c)


def test_names_that_repeat_in_different_directories_are_not_siblings() raises:
    # Edited: the name of entry 7 (include/empty.h) is entry 6's (bin/cc):
    # offset 24, length 2.
    var b = l2()
    put_u32(b, ent(7) + 4, 24)
    b[ent(7) + 14] = 2
    opens(b)


# ---- files ------------------------------------------------------------------------


def test_file_whose_pack_number_is_not_in_the_packs_is_no_pack_with_the_number() raises:
    # Edited: the pack u32 of entry 6 (bin/cc): 2, 3, 2^32 - 1.
    var packs: List[UInt64] = [2, 3, U32_MAX]
    for i in range(len(packs)):
        var b = l2()
        put_u32(b, ent(6) + 8, packs[i])
        expect(
            b,
            "NO_PACK",
            6,
            entry_fault(6, "no pack " + String(packs[i])),
        )


def test_file_whose_bytes_end_one_past_its_pack_is_outside_pack() raises:
    # Pack 1 is 1572964 bytes; entry 6 (bin/cc) is 1 MiB long. Edited: its
    # offset u64 (at 16): 524389 ends one byte past the pack, 524388 at it.
    var past = l2()
    put_u64(past, ent(6) + 16, 524389)
    expect(
        past,
        "OUTSIDE_PACK",
        6,
        entry_fault(6, "bytes past the end of its pack"),
    )
    var at_end = l2()
    put_u64(at_end, ent(6) + 16, 524388)
    opens(at_end)


def test_file_longer_than_its_pack_is_outside_pack() raises:
    # Pack 0 is 12 bytes; entry 8 (share/doc.txt) is 12 bytes at 0. Edited:
    # its size u64 (at 24) 13; then its offset 1.
    var b = l2()
    put_u64(b, ent(8) + 24, 13)
    expect(
        b,
        "OUTSIDE_PACK",
        8,
        entry_fault(8, "bytes past the end of its pack"),
    )
    var c = l2()
    put_u64(c, ent(8) + 16, 1)
    expect(
        c,
        "OUTSIDE_PACK",
        8,
        entry_fault(8, "bytes past the end of its pack"),
    )


def test_file_whose_offset_plus_size_overflows_is_outside_pack() raises:
    # Edited: offset and size of entry 6: (2^64 - 1, 2), (2, 2^64 - 1) and
    # (2^64 - 1, 2^64 - 1).
    var offsets: List[UInt64] = [U64_MAX, 2, U64_MAX]
    var sizes: List[UInt64] = [2, U64_MAX, U64_MAX]
    for i in range(len(offsets)):
        var b = l2()
        put_u64(b, ent(6) + 16, offsets[i])
        put_u64(b, ent(6) + 24, sizes[i])
        expect(
            b,
            "OUTSIDE_PACK",
            6,
            entry_fault(6, "bytes past the end of its pack"),
        )


def test_file_is_judged_against_its_own_pack() raises:
    # Edited: the pack of entry 6 (512 KiB + 1 MiB) is 0, which is 12 bytes.
    var b = l2()
    put_u32(b, ent(6) + 8, 0)
    expect(
        b,
        "OUTSIDE_PACK",
        6,
        entry_fault(6, "bytes past the end of its pack"),
    )


def test_empty_file_with_another_digest_than_that_of_no_bytes_is_empty_digest() raises:
    # Edited: one bit of byte 0, 15 or 31 of entry 7's digest (empty.h), and
    # the digest as 32 zero bytes.
    var bytes: List[Int] = [0, 15, 31]
    for i in range(len(bytes)):
        var b = l2()
        b[DIGESTS_AT + 32 * 7 + bytes[i]] ^= 1
        expect(
            b,
            "EMPTY_DIGEST",
            7,
            entry_fault(7, "a file of size 0 has the digest of no bytes"),
        )
    var z = l2()
    for k in range(32):
        z[DIGESTS_AT + 32 * 7 + k] = 0
    expect(
        z,
        "EMPTY_DIGEST",
        7,
        entry_fault(7, "a file of size 0 has the digest of no bytes"),
    )


def test_file_made_empty_by_its_size_has_to_have_the_empty_digest() raises:
    # Edited: the size u64 of entry 6 (bin/cc), 0.
    var b = l2()
    put_u64(b, ent(6) + 24, 0)
    expect(
        b,
        "EMPTY_DIGEST",
        6,
        entry_fault(6, "a file of size 0 has the digest of no bytes"),
    )


# ---- link targets -----------------------------------------------------------------

comptime LINK = 3


def bad_target() -> String:
    return entry_fault(LINK, "bad target")


def test_link_target_of_no_bytes_is_target() raises:
    # Edited: the target length u64 of entry 3 (lib), 0.
    var b = l2()
    put_u64(b, ent(LINK) + 24, 0)
    expect(b, "TARGET", LINK, bad_target())


def test_link_target_past_the_end_of_the_names_is_target() raises:
    # Edited: the target offset and length of entry 3; the names are 40 bytes.
    var starts: List[UInt64] = [40, 39, U64_MAX, 1]
    var lens: List[UInt64] = [1, 2, 1, U64_MAX]
    for i in range(len(starts)):
        var b = l2()
        put_u64(b, ent(LINK) + 16, starts[i])
        put_u64(b, ent(LINK) + 24, lens[i])
        expect(b, "TARGET", LINK, bad_target())


def test_link_target_ending_exactly_at_the_end_of_the_names_is_not_refused() raises:
    # Edited: the target of entry 3 is the last 3 names bytes, then the last
    # one.
    var b = l2()
    put_u64(b, ent(LINK) + 16, 37)
    opens(b)
    var c = l2()
    put_u64(c, ent(LINK) + 16, 39)
    put_u64(c, ent(LINK) + 24, 1)
    opens(c)


def test_link_target_whose_start_plus_length_overflows_is_target() raises:
    # Edited: the target of entry 3 begins at 2^64 - 2 and is 4096 long.
    var b = l2()
    put_u64(b, ent(LINK) + 16, U64_MAX - 1)
    put_u64(b, ent(LINK) + 24, 4096)
    expect(b, "TARGET", LINK, bad_target())


def test_link_target_that_is_not_utf8_is_target() raises:
    # Edited: names bytes 13 and 14 (the target, "bin") to 0xc3 0x28.
    var b = l2()
    b[NAMES_AT + 13] = 0xC3
    b[NAMES_AT + 14] = 0x28
    expect(b, "TARGET", LINK, bad_target())


def test_link_target_with_a_nul_is_target() raises:
    # Edited: names byte 14 (the middle of the target) to 0.
    var b = l2()
    b[NAMES_AT + 14] = 0
    expect(b, "TARGET", LINK, bad_target())


def test_link_target_with_a_slash_and_dots_is_not_refused() raises:
    # Edited: names bytes 13 to 15 (the target) to "../".
    var b = l2()
    put_text(b, NAMES_AT + 13, "../")
    opens(b)


def test_link_name_is_judged_before_its_target() raises:
    # Edited: the name length byte and the target length of entry 3, 0.
    var b = l2()
    put_u64(b, ent(LINK) + 24, 0)
    b[ent(LINK) + 14] = 0
    expect(b, "BAD_NAME", LINK, entry_fault(LINK, "bad name"))


# ---- missing sidecars, other trees, the projection --------------------------------


def test_missing_sidecar_is_refused_as_missing_sidecar() raises:
    var b = l2()
    check(
        missing_sidecar_refusal(b, id_of(b)),
        "MISSING_SIDECAR",
        -1,
        "tree list not supported: missing_sidecar",
        True,
    )


def test_open_sidecar_refuses_a_version_1_or_2_list_as_v1_list() raises:
    var id = digest_of_fill(7)
    check(
        sidecar_refusal(read_file(V1_PATH), id),
        "V1_LIST",
        -1,
        "tree list not supported: v1_list",
        True,
    )
    check(
        sidecar_refusal(read_file(V2_PATH), id),
        "V1_LIST",
        -1,
        "tree list not supported: v1_list",
        True,
    )


def test_open_sidecar_of_the_tree_it_names_opens() raises:
    var b = l2()
    var id = id_of(b)
    var list = open_sidecar(Optional(Span(b).as_imm()), id)
    assert_equal(list.tree_id(), id)
    assert_equal(list.len(), 9)
    list.check_tree_id()


def test_open_sidecar_of_another_tree_is_wrong_tree_with_both_ids() raises:
    var b = l2()
    var other = digest_of_fill(0x5A)
    check(
        sidecar_refusal(b, other),
        "WRONG_TREE",
        -1,
        PREFIX
        + "the list is of tree "
        + id_of(b).hex()
        + ", not "
        + other.hex(),
    )


def test_open_sidecar_reports_an_open_error_before_it_looks_at_the_id() raises:
    # Edited: the major version at 8, 2 (the CRC set again).
    var b = l2()
    var id = id_of(b)
    put_u16(b, 8, 2)
    recrc(b)
    var want = "tree list not supported: unknown_version"
    check(sidecar_refusal(b, digest_of_fill(1)), "UNKNOWN_LIST_VERSION", -1, want, True)
    check(sidecar_refusal(b, id), "UNKNOWN_LIST_VERSION", -1, want, True)


def test_open_sidecar_names_the_wrong_tree_before_it_hashes_the_projection() raises:
    # Edited: the tree id at 24 (X, 32 bytes of 0x11; the entries are not of
    # X); asked for Y, the list is of the wrong tree, not a bad projection.
    var b = l2()
    var x = digest_of_fill(0x11)
    var y = digest_of_fill(0x22)
    var xb = x.to_bytes()
    for i in range(32):
        b[24 + i] = xb[i]
    recrc(b)
    check(
        sidecar_refusal(b, y),
        "WRONG_TREE",
        -1,
        PREFIX + "the list is of tree " + x.hex() + ", not " + y.hex(),
    )


def test_header_naming_another_tree_than_its_entries_is_a_projection_fault() raises:
    # Edited: the tree id at 24 (X); asked for X, the list hashes to the
    # fixture's own tree.
    var original = l2()
    var found = id_of(original)
    var b = l2()
    var x = digest_of_fill(0x11)
    var xb = x.to_bytes()
    for i in range(32):
        b[24 + i] = xb[i]
    recrc(b)
    opens(b)
    check(
        sidecar_refusal(b, x),
        "PROJECTION",
        -1,
        projection_message(found),
    )


def test_name_edited_in_the_names_is_a_projection_fault_with_the_digest_of_the_edit() raises:
    # Edited in both lists: the last byte of the name `tmp` (names offset
    # 21 + 2), "p" to "q": the names stay valid and sorted.
    var b = l2()
    var v2 = read_file(V2_PATH)
    var v2_at = v2_sec(v2, 4) + 23
    assert_equal(b[NAMES_AT + 23], 112)
    assert_equal(v2[v2_at], 112)
    b[NAMES_AT + 23] = 113
    v2[v2_at] = 113
    expect_projection(b, v2)


def test_file_digest_edited_in_the_digests_is_a_projection_fault() raises:
    # Edited in both lists: one bit of the first byte of entry 6's digest.
    var b = l2()
    var v2 = read_file(V2_PATH)
    b[DIGESTS_AT + 32 * 6] ^= 0x80
    v2[v2_sec(v2, 1) + 32 * 6] ^= 0x80
    expect_projection(b, v2)


def test_pack_key_edited_in_the_keys_is_a_projection_fault() raises:
    # Edited in both lists: the last key byte, "0" to "1" ("out/a1/0").
    var b = l2()
    var v2 = read_file(V2_PATH)
    var v2_at = v2_sec(v2, 3) + 77
    assert_equal(b[KEYS_AT + 77], 48)
    assert_equal(v2[v2_at], 48)
    b[KEYS_AT + 77] = 49
    v2[v2_at] = 49
    expect_projection(b, v2)


def test_range_edited_in_the_ranges_is_a_projection_fault() raises:
    # Edited in both lists: the length u64 of range 1 (at 16 of its record),
    # one less.
    var b = l2()
    var v2 = read_file(V2_PATH)
    var l2_at = range_at(1) + 16
    var v2_at = v2_sec(v2, 5) + 24 + 16
    var length = get_le(b, l2_at, 8)
    assert_equal(length, get_le(v2, v2_at, 8))
    assert_true(length > 1)
    put_u64(b, l2_at, length - 1)
    put_u64(v2, v2_at, length - 1)
    expect_projection(b, v2)


def test_mode_edited_in_an_entry_is_a_projection_fault() raises:
    # Edited in both lists: one bit of the low mode byte of entry 1 (bin).
    var b = l2()
    var v2 = read_file(V2_PATH)
    b[ent(1) + 12] ^= 1
    v2[v2_sec(v2, 0) + 32 + 12] ^= 1
    expect_projection(b, v2)


def test_cell_digest_and_pack_flags_are_not_covered_by_the_tree_id() raises:
    var base = l2()
    var id = id_of(base)
    # Edited: one byte of the first cell digest (at 864).
    var cell = l2()
    cell[864] ^= 0xFF
    var a = open_sidecar(Optional(Span(cell).as_imm()), id)
    assert_equal(a.tree_id(), id)
    # Edited: bit 1 of pack 1's flags (pack record + 29).
    var flags = l2()
    flags[PACKS_AT + 48 + 29] ^= 0x02
    var c = open_sidecar(Optional(Span(flags).as_imm()), id)
    assert_equal(c.tree_id(), id)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

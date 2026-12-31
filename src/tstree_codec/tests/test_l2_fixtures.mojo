# =============================================================================
# tstree_codec/tests/test_l2_fixtures.mojo — the L2 tree list of
# komira-ai/tierstore's first release, byte for byte, and the same list as a
# later writer may write it.
# =============================================================================
#
# The fixtures are copies of tierstore's `tree_list_l2.bin`,
# `tree_list_l2_newer.bin` and `tree_list_v2.bin`; tests/fixtures/README.md
# names their origin and SHA-256. The L2 golden is `sidecar_from_v2` of the
# version 2 golden with two packs whose bytes this file states: pack 0 is the
# 12 bytes "hello, world", pack 1 is 1 572 964 bytes with byte i equal to
# (i * 131 + 7) mod 256. Each test holds that:
#   * a fresh sidecar of the version 2 golden and the stated packs is the
#     fixture, the same every time, with the pinned length, SHA-256 and key
#     `cas/l2/<tree id>`; the writer asks for each pack once, in key order;
#   * the header is pinned field by field (magic, versions, flags, header
#     length, cell digest and shift, ignored bytes, tree id, the eight
#     sections, CRC-32C), and the CRC is the CRC-32C of the header with its
#     own four bytes as zero; a header byte changed without a new CRC is
#     refused CRC with both values, and with a new CRC an ignored byte is read;
#   * the sections the version 2 golden has are its byte ranges, with zero
#     padding between; the PACKS records are pinned field by field; every cell
#     digest is the independent SHA-256 of its cell; the ranges are pinned in
#     the bytes and as `TreeListL2.ranges()`;
#   * the golden opens to the nine entries of a table written by hand, the
#     shape of the tree, the digests of its files, the sorted lookups of the
#     root's children (no children for a file, a link or a node past the
#     end), the pack keys, pack records, cell digests (and none
#     past the ends), the pack roots (an independent hash), the part sizes;
#   * its projection is the version 2 golden byte for byte and hashes to the
#     tree id; `check_tree_id` and `open_sidecar` accept it, refuse another
#     tree id as WRONG_TREE with both digests, and refuse a missing sidecar as
#     MISSING_SIDECAR (an unsupported list);
#   * the newer fixture is the golden as a later writer writes it: a header of
#     200 bytes, minor version 3, ignored header bytes and PACKS fields set,
#     the sections 8 bytes later, `pack_flags` bits above 1 set, one
#     extension record without the required bit, bytes after the last
#     section, a valid CRC over 200 bytes; and it reads to the same tree id,
#     shape, nodes, digests, ranges, pack records (but the later flag bits),
#     keys, roots, part sizes, cells and projection.
# =============================================================================

from crypto import sha256
from hashing import crc32c, crc32c_append
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import TreeDigest
from tstree_codec import (
    L2Shape,
    Node,
    NodeRange,
    PackCells,
    PackInfo,
    PackRange,
    PackRecord,
    PackSource,
    TreeListL2,
    TstreeError,
    open_sidecar,
    sidecar_from_v2,
    sidecar_key,
)


comptime GOLDEN_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2.bin"
comptime NEWER_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2_newer.bin"
comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime GOLDEN_DIGEST = (
    "89b51ed94139d6c0118ae75b5c803f69f7ec6681cc0559057a42118ad605e618"
)
comptime GOLDEN_CRC = 2995993191
"""The CRC-32C the golden's header holds."""
comptime TREE_ID = (
    "fec08016bb468cc39dc5155cada5ebfe6806cdb10b5d0cb58b7df724f6ac72dc"
)
"""The SHA-256 of the version 2 golden, which is the tree's id."""
comptime KEY_0 = (
    "cas/l/3333333333333333333333333333333333333333333333333333333333333333"
)
comptime KEY_1 = "out/a1/0"
comptime MIB = 1048576
comptime PACK_1_LEN = 1572964


# ---------------------------------------------------------------------------
# The stated packs, the writer's source of them, and byte helpers
# ---------------------------------------------------------------------------


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _pack_0() -> List[UInt8]:
    """Pack 0: the 12 bytes "hello, world"."""
    var out = List[UInt8]()
    for b in "hello, world".as_bytes():
        out.append(b)
    return out^


def _pack_1() -> List[UInt8]:
    """Pack 1: 1 572 864 + 100 bytes, byte i being (i * 131 + 7) mod 256."""
    var out = List[UInt8](capacity=PACK_1_LEN)
    for i in range(PACK_1_LEN):
        out.append(UInt8((i * 131 + 7) & 255))
    return out^


struct GoldenPacks(Movable, PackSource):
    """The two packs of the golden by key, and the keys asked, in order."""

    var asked: List[String]

    def __init__(out self):
        self.asked = List[String]()

    def pack(mut self, key: String) -> Optional[PackInfo]:
        self.asked.append(key)
        if key == KEY_0:
            var bytes = _pack_0()
            return PackInfo(PackCells.of(Span(bytes)), UInt64(0), True)
        if key == KEY_1:
            var bytes = _pack_1()
            return PackInfo(PackCells.of(Span(bytes)), UInt64(8 << 20), False)
        return None


def _fresh(v2: List[UInt8]) raises -> List[UInt8]:
    """The sidecar of the version 2 golden and the stated packs."""
    var packs = GoldenPacks()
    return sidecar_from_v2(Span(v2), packs)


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


def _section(b: List[UInt8], index: Int) -> Tuple[Int, Int]:
    """The offset and count of section `index` (u64 each at 56 + 16 * index
    and 64 + 16 * index) of an L2 list."""
    return (Int(_u64(b, 56 + 16 * index)), Int(_u64(b, 64 + 16 * index)))


def recrc(mut b: List[UInt8]):
    """Sets the CRC-32C at 188..192 over the first `header length` bytes (the
    u32 at 16) with 188..192 as zero."""
    var header = List[UInt8]()
    for i in range(_u32(b, 16)):
        header.append(b[i])
    for i in range(188, 192):
        header[i] = 0
    put_u32(b, 188, UInt64(crc32c(Span(header))))


def _same(a: List[UInt8], a_at: Int, b: List[UInt8], b_at: Int, n: Int) -> Bool:
    """Whether a[a_at:a_at + n] and b[b_at:b_at + n] are the same bytes."""
    if a_at + n > len(a) or b_at + n > len(b):
        return False
    for i in range(n):
        if a[a_at + i] != b[b_at + i]:
            return False
    return True


def _all(b: List[UInt8], start: Int, end: Int, value: UInt8) -> Bool:
    for i in range(start, end):
        if b[i] != value:
            return False
    return True


def _sha(data: Span[UInt8, _]) -> List[UInt8]:
    """The SHA-256 of `data` by `crypto` directly, not through `TreeDigest`."""
    var raw = sha256(data)
    var out = List[UInt8]()
    for i in range(32):
        out.append(raw[i])
    return out^


def _digest(data: Span[UInt8, _]) -> TreeDigest:
    var bytes = _sha(data)
    return TreeDigest.from_bytes(Span(bytes)).value()


def _filled(value: Int) -> TreeDigest:
    var raw = List[UInt8]()
    for _ in range(32):
        raw.append(UInt8(value))
    return TreeDigest.from_bytes(Span(raw)).value()


def _is(found: Optional[TreeDigest], want: TreeDigest) -> Bool:
    return found.__bool__() and found.value() == want


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _span_is(found: Span[UInt8, _], want: List[UInt8]) -> Bool:
    if len(found) != len(want):
        return False
    for i in range(len(want)):
        if found[i] != want[i]:
            return False
    return True


def _hex8(value: UInt32) -> String:
    var digits = "0123456789abcdef".as_bytes()
    var out = String()
    for i in range(8):
        var nibble = Int((value >> UInt32(28 - 4 * i)) & 15)
        out += chr(Int(digits[nibble]))
    return out^


def _root_of(data: List[UInt8]) -> List[UInt8]:
    """The pack root by the reference: the SHA-256 of "TSPACK1", the size
    (8 bytes, little endian), the cell shift (1 byte, 20) and the SHA-256 of
    each 1 MiB cell."""
    var pre = List[UInt8]()
    for b in "TSPACK1".as_bytes():
        pre.append(b)
    for i in range(8):
        pre.append(UInt8((UInt64(len(data)) >> UInt64(8 * i)) & 255))
    pre.append(20)
    for start in range(0, len(data), MIB):
        var end = min(start + MIB, len(data))
        pre.extend(_sha(Span(data)[start:end]))
    return _sha(Span(pre))


def _open(bytes: List[UInt8]) raises TstreeError -> TreeListL2[type_of(Span(bytes)).origin]:
    return TreeListL2[type_of(Span(bytes)).origin].open(Span(bytes))


def _sidecar(
    bytes: List[UInt8], tree_id: TreeDigest
) raises TstreeError -> TreeListL2[type_of(Span(bytes)).origin]:
    return open_sidecar(
        Optional(Span(bytes)), tree_id
    )


def _open_error(bytes: List[UInt8]) raises -> TstreeError:
    try:
        _ = _open(bytes)
    except e:
        return e.copy()
    raise Error("test: the bytes opened")


def _sidecar_error(
    bytes: Optional[List[UInt8]], tree_id: TreeDigest
) raises -> TstreeError:
    try:
        if bytes:
            _ = _sidecar(bytes.value(), tree_id)
        else:
            _ = open_sidecar(
                Optional[Span[UInt8, ImmStaticOrigin]](), tree_id
            )
    except e:
        return e.copy()
    raise Error("test: the sidecar opened")


def _assert_error(
    err: TstreeError,
    refusal: StaticString,
    index: Int,
    message: String,
    unsupported: Bool,
) raises:
    assert_equal(String(err.refusal), String(refusal))
    assert_equal(err.index, index)
    assert_equal(err.message, message)
    assert_equal(String(err), message)
    assert_equal(err.unsupported(), unsupported)


def _newer_from(golden: List[UInt8]) -> List[UInt8]:
    """The golden as a later writer may write it: minor version 3, a header of
    200 bytes (the sections 8 bytes later), the ignored header and PACKS fields
    set, `pack_flags` bits above 1 set, one extension record without the
    required bit, bytes after the last section, the CRC set again."""
    var out = List[UInt8]()
    for i in range(192):
        out.append(golden[i])
    for _ in range(8):
        out.append(0xEE)
    for i in range(192, len(golden)):
        out.append(golden[i])
    put_u16(out, 10, 3)  # minor version
    put_u32(out, 16, 200)  # header length
    out[22] = 0x5A  # ignored header bytes 22..24
    out[23] = 0x5A
    for i in range(184, 188):  # ignored header bytes 184..188
        out[i] = 0xA5
    for index in range(8):  # every section moves 8 bytes
        var at = 56 + 16 * index
        put_u64(out, at, _u64(out, at) + 8)
    put_u64(out, 64 + 16 * 7, 16)  # the extension section: 16 bytes
    # One extension record: tag 1 (no required bit), 5 bytes padded to 8.
    for b in [1, 0, 0, 0, 5, 0, 0, 0, 97, 98, 99, 100, 101, 0, 0, 0]:
        out.append(UInt8(b))
    for _ in range(8):  # bytes after the last section
        out.append(0xF0)
    var packs = _section(out, 2)
    for index in range(packs[1]):
        var record = packs[0] + 48 * index
        out[record + 29] |= 0xFC  # pack_flags bits 2..=7
        out[record + 30] = 0xBE  # ignored PACKS bytes 30..32
        out[record + 31] = 0xEF
        put_u64(out, record + 40, 0x0123456789ABCDEF)  # ignored 40..48
    recrc(out)
    return out^


def _expected_nodes() -> List[Node]:
    """The nine entries of the golden, breadth first, written by hand."""
    var out = List[Node]()
    out.append(Node.dir(0, "", 0o755, 1, 5))
    out.append(Node.dir(0, "bin", 0o755, 6, 1))
    out.append(Node.dir(0, "include", 0o755, 7, 1))
    out.append(Node.symlink(0, "lib", "bin"))
    out.append(Node.dir(0, "share", 0o755, 8, 1))
    out.append(Node.dir(0, "tmp", 0o1777, 9, 0))
    out.append(Node.file(1, "cc", 0o755, UInt32(1), 524288, 1048576))
    out.append(Node.file(2, "empty.h", 0o644, Optional[UInt32](), 0, 0))
    out.append(Node.file(4, "doc.txt", 0o644, UInt32(0), 0, 12))
    return out^


def _assert_nodes[o: ImmOrigin](list: TreeListL2[o]) raises:
    var want = _expected_nodes()
    for i in range(len(want)):
        var found = list.node(UInt64(i))
        assert_true(found.__bool__(), "node " + String(i))
        assert_equal(found.value(), want[i])
    assert_false(list.node(UInt64(len(want))).__bool__())


def _assert_pack(
    b: List[UInt8],
    at: Int,
    key_offset: Int,
    key_length: Int,
    pack_size: UInt64,
    cell_first: UInt64,
    cell_count: Int,
    pack_flags: Int,
    part_size: UInt64,
) raises:
    """One PACKS record, field by field, ignored bytes zero."""
    assert_equal(_u32(b, at), key_offset)
    assert_equal(_u32(b, at + 4), key_length)
    assert_equal(_u64(b, at + 8), pack_size)
    assert_equal(_u64(b, at + 16), cell_first)
    assert_equal(_u32(b, at + 24), cell_count)
    assert_equal(Int(b[at + 28]), 20)
    assert_equal(Int(b[at + 29]), pack_flags)
    assert_equal(_u16(b, at + 30), 0)
    assert_equal(_u64(b, at + 32), part_size)
    assert_equal(_u64(b, at + 40), UInt64(0))


# ---------------------------------------------------------------------------
# The golden, written byte for byte
# ---------------------------------------------------------------------------


def test_fixture_is_pinned_by_length_and_sha256() raises:
    var golden = _read(GOLDEN_PATH)
    assert_equal(len(golden), 1128)
    assert_equal(TreeDigest.of(Span(golden)).hex(), String(GOLDEN_DIGEST))
    var v2 = _read(V2_PATH)
    assert_equal(TreeDigest.of(Span(v2)).hex(), String(TREE_ID))


def test_sidecar_of_the_v2_golden_is_the_l2_fixture_byte_for_byte() raises:
    var golden = _read(GOLDEN_PATH)
    var made = _fresh(_read(V2_PATH))
    assert_equal(len(made), len(golden))
    assert_true(made == golden, "the sidecar differs from the fixture")


def test_sidecar_of_the_v2_golden_is_the_same_every_time() raises:
    var v2 = _read(V2_PATH)
    assert_true(_fresh(v2) == _fresh(v2))


def test_sidecar_key_is_cas_l2_of_the_tree_id() raises:
    var v2 = _read(V2_PATH)
    var id = TreeDigest.of(Span(v2))
    assert_equal(sidecar_key(id), "cas/l2/" + String(TREE_ID))


def test_writer_asks_for_each_pack_once_in_key_order() raises:
    var v2 = _read(V2_PATH)
    var packs = GoldenPacks()
    var made = sidecar_from_v2(Span(v2), packs)
    assert_equal(len(packs.asked), 2)
    assert_equal(packs.asked[0], KEY_0)
    assert_equal(packs.asked[1], KEY_1)
    assert_true(made == _read(GOLDEN_PATH))


# ---------------------------------------------------------------------------
# The header, field by field
# ---------------------------------------------------------------------------


def test_header_of_the_example_is_pinned_field_by_field() raises:
    var g = _read(GOLDEN_PATH)
    var magic: List[Int] = [0x54, 0x53, 0x4C, 0x32, 0x54, 0x52, 0x45, 0x45]
    for i in range(8):
        assert_equal(Int(g[i]), magic[i])
    for i in range(8):
        assert_equal(Int(g[i]), Int("TSL2TREE".as_bytes()[i]))
    assert_equal(_u16(g, 8), 1)  # major
    assert_equal(_u16(g, 10), 0)  # minor
    assert_equal(_u32(g, 12), 0)  # required flags
    assert_equal(_u32(g, 16), 192)  # header length
    assert_equal(Int(g[20]), 1)  # cell digest: SHA-256
    assert_equal(Int(g[21]), 20)  # cell shift
    assert_equal(_u16(g, 22), 0)  # ignored
    var v2 = _read(V2_PATH)
    var id = TreeDigest.of(Span(v2)).to_bytes()
    assert_true(_same(g, 24, id, 0, 32), "the tree id at 24..56")
    assert_equal(_u32(g, 184), 0)  # ignored
    assert_equal(_u32(g, 188), GOLDEN_CRC)


def test_sections_of_the_example_are_at_the_offsets_and_counts_of_the_reference() raises:
    var g = _read(GOLDEN_PATH)
    # Entries, sha256s, packs, cells, keys, names, ranges, extensions.
    var want: List[Int] = [
        192, 9, 480, 9, 768, 2, 864, 3, 960, 78, 1040, 40, 1080, 2, 1128, 0,
    ]
    for i in range(8):
        var found = _section(g, i)
        assert_equal(found[0], want[2 * i])
        assert_equal(found[1], want[2 * i + 1])


def test_header_crc_is_the_crc32c_of_the_header_with_its_own_bytes_zero() raises:
    var g = _read(GOLDEN_PATH)
    var header = List[UInt8]()
    for i in range(192):
        header.append(g[i])
    for i in range(188, 192):
        header[i] = 0
    assert_equal(Int(crc32c(Span(header))), GOLDEN_CRC)
    var split = crc32c_append(crc32c(Span(header)[0:100]), Span(header)[100:192])
    assert_equal(Int(split), GOLDEN_CRC)
    recrc(g)
    assert_equal(_u32(g, 188), GOLDEN_CRC)


def test_header_byte_changed_without_a_new_crc_is_refused_with_both_crcs() raises:
    var g = _read(GOLDEN_PATH)
    g[184] = 1  # an ignored header byte
    var header = List[UInt8]()
    for i in range(192):
        header.append(g[i])
    for i in range(188, 192):
        header[i] = 0
    var computed = crc32c(Span(header))
    var err = _open_error(g)
    _assert_error(
        err,
        "CRC",
        -1,
        "tree list L2: header: crc32c 0x"
        + _hex8(computed)
        + ", the header says 0x"
        + _hex8(UInt32(GOLDEN_CRC)),
        False,
    )
    assert_true(computed != UInt32(GOLDEN_CRC))


def test_ignored_header_byte_changed_with_a_new_crc_is_read() raises:
    var g = _read(GOLDEN_PATH)
    g[184] = 1
    g[22] = 7
    recrc(g)
    assert_true(_u32(g, 188) != GOLDEN_CRC)
    var list = _open(g)
    _assert_nodes(list)
    assert_equal(list.tree_id().hex(), String(TREE_ID))


# ---------------------------------------------------------------------------
# The sections, the records and the cells
# ---------------------------------------------------------------------------


def test_shared_sections_are_those_of_the_v2_example_byte_for_byte() raises:
    var g = _read(GOLDEN_PATH)
    var v2 = _read(V2_PATH)
    assert_true(_same(g, 192, v2, 64, 288), "entries")
    assert_true(_same(g, 480, v2, 352, 288), "sha256s")
    assert_true(_same(g, 960, v2, 656, 78), "keys")
    assert_true(_same(g, 1040, v2, 736, 40), "names")
    assert_true(_same(g, 1080, v2, 776, 48), "ranges")
    assert_equal(len(v2), 824)
    assert_equal(_u16(g, 1038), 0)  # the padding between keys and names
    var keys = String(KEY_0) + String(KEY_1)
    for i in range(78):
        assert_equal(Int(g[960 + i]), Int(keys.as_bytes()[i]))
    assert_equal(len(g), 1080 + 48)  # the extensions are empty and last


def test_packs_records_of_the_example_are_pinned_field_by_field() raises:
    var g = _read(GOLDEN_PATH)
    # Pack 0: the key at 0 for 70 bytes, 12 bytes in 1 cell at cell 0,
    # covered whole by `share/doc.txt` (bit 0) and shared (bit 1): flags 3.
    _assert_pack(g, 768, 0, 70, UInt64(12), UInt64(0), 1, 3, UInt64(0))
    # Pack 1: the key at 70 for 8 bytes, 1 572 964 bytes in 2 cells from cell
    # 1, a file over 524 288..1 572 864 only (not covered), parts of 8 MiB.
    _assert_pack(
        g, 816, 70, 8, UInt64(PACK_1_LEN), UInt64(1), 2, 0, UInt64(8388608)
    )


def test_pack_sizes_are_those_of_the_stated_pack_bytes() raises:
    var g = _read(GOLDEN_PATH)
    assert_equal(_u64(g, 768 + 8), UInt64(len(_pack_0())))
    assert_equal(_u64(g, 816 + 8), UInt64(len(_pack_1())))
    assert_equal(len(_pack_1()) - MIB, 524388)


def test_every_cell_digest_is_the_independent_sha256_of_its_cell() raises:
    var g = _read(GOLDEN_PATH)
    var one = _pack_0()
    var two = _pack_1()
    # The cells section is 3 digests: pack 0, then the two cells of pack 1.
    assert_true(_same(g, 864, _sha(Span(one)), 0, 32), "pack 0, cell 0")
    assert_true(_same(g, 896, _sha(Span(two)[0:MIB]), 0, 32), "pack 1, cell 0")
    assert_true(_same(g, 928, _sha(Span(two)[MIB:]), 0, 32), "pack 1, cell 1")
    assert_equal(864 + 96, 960)  # they fill the cells section exactly


def test_ranges_of_the_example_are_pinned_in_the_bytes() raises:
    var g = _read(GOLDEN_PATH)
    # All 12 bytes of pack 0, and 1 MiB of pack 1 from 524 288 (bin/cc);
    # the four bytes after each pack number are zero.
    assert_equal(_u32(g, 1080), 0)
    assert_equal(_u32(g, 1084), 0)
    assert_equal(_u64(g, 1088), UInt64(0))
    assert_equal(_u64(g, 1096), UInt64(12))
    assert_equal(_u32(g, 1104), 1)
    assert_equal(_u32(g, 1108), 0)
    assert_equal(_u64(g, 1112), UInt64(524288))
    assert_equal(_u64(g, 1120), UInt64(1048576))


def test_ranges_of_the_example_are_listed_by_the_reader() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    var ranges = list.ranges()
    assert_equal(len(ranges), 2)
    assert_equal(ranges[0], PackRange(UInt32(0), UInt64(0), UInt64(12)))
    assert_equal(
        ranges[1], PackRange(UInt32(1), UInt64(524288), UInt64(1048576))
    )


# ---------------------------------------------------------------------------
# What the golden opens to
# ---------------------------------------------------------------------------


def test_example_opens_to_the_nine_entries_of_the_table_by_hand() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    _assert_nodes(list)
    assert_equal(list.len(), 9)
    assert_false(list.is_empty())
    assert_true(_span_is(list.bytes(), g))


def test_example_has_the_tree_id_of_the_v2_example_and_its_shape() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    assert_equal(list.tree_id().hex(), String(TREE_ID))
    # Nine entries, three files of 1 048 588 bytes, depth 2, five children
    # at most, 55 bytes of paths.
    assert_equal(
        list.shape(),
        L2Shape(
            UInt32(9),
            UInt32(3),
            UInt64(1048588),
            UInt32(2),
            UInt32(5),
            UInt64(55),
        ),
    )


def test_file_digests_are_the_v2_examples_and_none_for_the_rest() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    for i in range(6):
        assert_false(list.file_sha256(UInt64(i)).__bool__(), String(i))
    assert_true(_is(list.file_sha256(UInt64(6)), _filled(0x22)))
    var empty = List[UInt8]()
    assert_true(_is(list.file_sha256(UInt64(7)), _digest(Span(empty))))
    assert_true(_is(list.file_sha256(UInt64(8)), _filled(0x44)))
    assert_false(list.file_sha256(UInt64(9)).__bool__())


def test_root_children_are_looked_up_by_name() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    var names: List[String] = ["bin", "include", "lib", "share", "tmp"]
    for i in range(5):
        var found = list.dir_lookup(UInt64(0), names[i].as_bytes())
        assert_true(found.__bool__(), names[i])
        assert_equal(found.value(), UInt64(i + 1))
    assert_false(list.dir_lookup(UInt64(0), "zzz".as_bytes()).__bool__())
    assert_false(list.dir_lookup(UInt64(0), "bi".as_bytes()).__bool__())
    assert_false(list.dir_lookup(UInt64(0), "".as_bytes()).__bool__())


def test_root_children_are_the_entries_one_to_six() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    var children = list.children(UInt64(0))
    assert_true(children.__bool__())
    assert_equal(children.value(), NodeRange(UInt64(1), UInt64(6)))


def test_a_file_a_link_or_a_node_past_the_end_has_no_children() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    # Entry 6 is the file `cc`, entry 3 the link `lib`; there are 9 entries.
    var nodes: List[UInt64] = [6, 3, 9, UInt64.MAX]
    for i in range(len(nodes)):
        assert_false(list.children(nodes[i]).__bool__(), String(nodes[i]))
        assert_false(
            list.dir_lookup(nodes[i], "cc".as_bytes()).__bool__(),
            String(nodes[i]),
        )


def test_pack_keys_are_the_two_packs_and_none_past_them() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    assert_equal(list.pack_key(UInt32(0)).value(), KEY_0)
    assert_equal(list.pack_key(UInt32(1)).value(), KEY_1)
    assert_false(list.pack_key(UInt32(2)).__bool__())


def test_pack_records_are_the_two_of_the_table_by_hand() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    assert_equal(list.pack_count(), UInt32(2))
    assert_equal(
        list.pack_record(UInt32(0)).value(),
        PackRecord(
            String(KEY_0), UInt64(12), UInt64(0), UInt32(1), UInt8(20), UInt8(3)
        ),
    )
    assert_equal(
        list.pack_record(UInt32(1)).value(),
        PackRecord(
            String(KEY_1),
            UInt64(PACK_1_LEN),
            UInt64(1),
            UInt32(2),
            UInt8(20),
            UInt8(0),
        ),
    )
    assert_false(list.pack_record(UInt32(2)).__bool__())


def test_cell_digests_are_the_independent_sha256_of_each_cell_and_none_past_them() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    var one = _pack_0()
    var two = _pack_1()
    assert_true(_is(list.cell_digest(UInt32(0), UInt32(0)), _digest(Span(one))))
    assert_false(list.cell_digest(UInt32(0), UInt32(1)).__bool__())
    assert_true(
        _is(list.cell_digest(UInt32(1), UInt32(0)), _digest(Span(two)[0:MIB]))
    )
    assert_true(
        _is(list.cell_digest(UInt32(1), UInt32(1)), _digest(Span(two)[MIB:]))
    )
    assert_false(list.cell_digest(UInt32(1), UInt32(2)).__bool__())
    assert_false(list.cell_digest(UInt32(2), UInt32(0)).__bool__())


def test_pack_roots_are_the_references_hash_of_size_shift_and_cells() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    assert_true(list.pack_root(UInt32(0)).value().to_bytes() == _root_of(_pack_0()))
    assert_true(list.pack_root(UInt32(1)).value().to_bytes() == _root_of(_pack_1()))
    assert_true(list.pack_root(UInt32(1)).value().to_bytes() == _root_of(_pack_1()))
    assert_false(list.pack_root(UInt32(2)).__bool__())


def test_upload_part_sizes_are_zero_and_eight_mib() raises:
    var g = _read(GOLDEN_PATH)
    var list = _open(g)
    assert_equal(list.upload_part_size(UInt32(0)).value(), UInt64(0))
    assert_equal(list.upload_part_size(UInt32(1)).value(), UInt64(8 << 20))
    assert_false(list.upload_part_size(UInt32(2)).__bool__())


# ---------------------------------------------------------------------------
# The projection and the sidecar's open
# ---------------------------------------------------------------------------


def test_projection_is_the_v2_example_that_names_the_tree() raises:
    var g = _read(GOLDEN_PATH)
    var v2 = _read(V2_PATH)
    var list = _open(g)
    assert_true(list.projection() == v2, "the projection is the v2 golden")
    assert_equal(list.projection_digest().hex(), String(TREE_ID))
    assert_true(list.projection_digest() == _digest(Span(v2)))
    list.check_tree_id()


def test_open_sidecar_accepts_the_tree_id_of_the_example() raises:
    var g = _read(GOLDEN_PATH)
    var id = TreeDigest.from_hex(TREE_ID)
    var opened = _sidecar(g, id)
    assert_true(_span_is(opened.bytes(), g))
    assert_true(opened.tree_id() == id)


def test_open_sidecar_of_another_tree_is_refused_with_both_digests() raises:
    var g = _read(GOLDEN_PATH)
    var other = _filled(9)
    var err = _sidecar_error(g.copy(), other)
    _assert_error(
        err,
        "WRONG_TREE",
        -1,
        "tree list L2: the list is of tree "
        + String(TREE_ID)
        + ", not "
        + _repeat("09", 32),
        False,
    )


def test_open_sidecar_with_no_bytes_is_an_unsupported_missing_sidecar() raises:
    var err = _sidecar_error(None, TreeDigest.from_hex(TREE_ID))
    _assert_error(
        err,
        "MISSING_SIDECAR",
        -1,
        "tree list not supported: missing_sidecar",
        True,
    )


# ---------------------------------------------------------------------------
# The newer list
# ---------------------------------------------------------------------------


def test_newer_fixture_is_the_example_as_a_later_writer_writes_it() raises:
    var golden = _read(GOLDEN_PATH)
    var newer = _read(NEWER_PATH)
    var made = _newer_from(golden)
    assert_equal(len(made), len(newer))
    assert_true(made == newer, "the newer list differs from the fixture")
    assert_equal(len(newer), len(golden) + 8 + 16 + 8)
    assert_false(newer == golden)
    assert_false(TreeDigest.of(Span(newer)) == TreeDigest.of(Span(golden)))


def test_newer_header_is_200_bytes_with_the_ignored_fields_set() raises:
    var golden = _read(GOLDEN_PATH)
    var n = _read(NEWER_PATH)
    assert_true(_same(n, 0, golden, 0, 10), "magic and major are the golden's")
    assert_equal(_u16(n, 10), 3)  # minor
    assert_equal(_u32(n, 12), 0)  # required flags still none
    assert_equal(_u32(n, 16), 200)  # header length
    assert_equal(_u16(n, 22), 0x5A5A)
    assert_equal(_u32(n, 184), 0xA5A5A5A5)
    assert_true(_all(n, 192, 200, 0xEE), "ignored header bytes 192..200")
    assert_true(_same(n, 24, golden, 24, 32), "the same tree id")


def test_newer_sections_are_8_bytes_later_and_the_extensions_16_long() raises:
    var n = _read(NEWER_PATH)
    var want: List[Int] = [
        200, 9, 488, 9, 776, 2, 872, 3, 968, 78, 1048, 40, 1088, 2, 1136, 16,
    ]
    for i in range(8):
        var found = _section(n, i)
        assert_equal(found[0], want[2 * i])
        assert_equal(found[1], want[2 * i + 1])


def test_newer_packs_records_carry_the_later_flag_bits_and_ignored_fields() raises:
    var golden = _read(GOLDEN_PATH)
    var n = _read(NEWER_PATH)
    for index in range(2):
        var record = 776 + 48 * index
        var before = 768 + 48 * index
        assert_equal(Int(n[record + 29]), Int(golden[before + 29]) | 0xFC)
        assert_equal(Int(n[record + 30]), 0xBE)
        assert_equal(Int(n[record + 31]), 0xEF)
        assert_equal(_u64(n, record + 40), UInt64(0x0123456789ABCDEF))
        assert_true(_same(n, record, golden, before, 29), "key, size, cells")
        assert_true(_same(n, record + 32, golden, before + 32, 8), "part size")


def test_newer_extension_record_and_trailing_bytes_are_where_the_sections_say() raises:
    var n = _read(NEWER_PATH)
    var record: List[Int] = [1, 0, 0, 0, 5, 0, 0, 0, 97, 98, 99, 100, 101, 0, 0, 0]
    for i in range(16):
        assert_equal(Int(n[1136 + i]), record[i])
    assert_equal(len(n), 1136 + 16 + 8)
    assert_true(_all(n, 1152, 1160, 0xF0), "bytes after the last section")


def test_newer_crc_is_valid_over_the_200_bytes_of_its_header() raises:
    var n = _read(NEWER_PATH)
    var header = List[UInt8]()
    for i in range(200):
        header.append(n[i])
    var stored = _u32(n, 188)
    for i in range(188, 192):
        header[i] = 0
    assert_equal(Int(crc32c(Span(header))), stored)
    var again = n.copy()
    recrc(again)
    assert_true(again == n)


def test_newer_list_reads_to_the_same_tree_id_shape_and_nodes() raises:
    var golden = _read(GOLDEN_PATH)
    var n = _read(NEWER_PATH)
    var old = _open(golden)
    var newer = _open(n)
    assert_true(newer.tree_id() == old.tree_id())
    assert_equal(newer.shape(), old.shape())
    assert_equal(newer.len(), old.len())
    assert_equal(newer.len(), 9)
    _assert_nodes(newer)
    for i in range(10):
        var a = old.file_sha256(UInt64(i))
        var b = newer.file_sha256(UInt64(i))
        assert_equal(a.__bool__(), b.__bool__())
        if a.__bool__():
            assert_true(a.value() == b.value())
    var children = newer.children(UInt64(0))
    assert_equal(children.value(), NodeRange(UInt64(1), UInt64(6)))
    assert_equal(newer.dir_lookup(UInt64(0), "share".as_bytes()).value(), UInt64(4))
    assert_false(newer.dir_lookup(UInt64(0), "zzz".as_bytes()).__bool__())


def test_newer_list_reads_to_the_same_ranges_and_projection() raises:
    var golden = _read(GOLDEN_PATH)
    var n = _read(NEWER_PATH)
    var old = _open(golden)
    var newer = _open(n)
    var a = old.ranges()
    var b = newer.ranges()
    assert_equal(len(b), len(a))
    for i in range(len(a)):
        assert_equal(b[i], a[i])
    assert_true(newer.projection() == _read(V2_PATH))
    assert_equal(newer.projection_digest().hex(), String(TREE_ID))
    newer.check_tree_id()


def test_newer_list_reads_to_the_same_packs_cells_and_roots() raises:
    var golden = _read(GOLDEN_PATH)
    var n = _read(NEWER_PATH)
    var old = _open(golden)
    var newer = _open(n)
    assert_equal(newer.pack_count(), old.pack_count())
    for pack in range(2):
        var p = UInt32(pack)
        var want = old.pack_record(p).value().copy()
        want.pack_flags = want.pack_flags | UInt8(0xFC)
        assert_equal(newer.pack_record(p).value(), want)
        assert_equal(newer.pack_key(p).value(), old.pack_key(p).value())
        assert_true(newer.pack_root(p).value() == old.pack_root(p).value())
        assert_equal(
            newer.upload_part_size(p).value(), old.upload_part_size(p).value()
        )
        for cell in range(3):
            var a = old.cell_digest(p, UInt32(cell))
            var b = newer.cell_digest(p, UInt32(cell))
            assert_equal(a.__bool__(), b.__bool__())
            if a.__bool__():
                assert_true(a.value() == b.value())
    assert_false(newer.pack_record(UInt32(2)).__bool__())


def test_open_sidecar_accepts_the_newer_list_for_the_same_tree_id() raises:
    var n = _read(NEWER_PATH)
    var opened = _sidecar(n, TreeDigest.from_hex(TREE_ID))
    assert_true(_span_is(opened.bytes(), n))
    var err = _sidecar_error(n.copy(), _filled(9))
    assert_equal(String(err.refusal), "WRONG_TREE")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# tstree_codec/tests/test_l2_write.mojo — the writer of the L2 tree list: the
# cell digests of a pack, the keys of a sidecar, and a sidecar written and
# opened back.
# =============================================================================
#
# What the writer refuses, and `pack_flags`, are in test_l2_write_refusals.mojo.
# Each test holds one behaviour:
#   * `CellHasher` gives the digests of 1 MiB cells as bytes stream past: no
#     bytes are no cells; exactly 1 MiB is one cell; 1 MiB and a byte is two,
#     the second the SHA-256 of one byte; 2 MiB has no empty third cell; any
#     split of the updates (1 byte, then 1 MiB - 1, then 5; pieces across
#     cell edges; one byte at a time) gives the digests of one update and of
#     an independent SHA-256 of each slice; `finish` leaves the hasher empty,
#     so the next update starts a new pack; `PackCells.of` is the hasher's
#     result;
#   * `pack_root_of` is the SHA-256 of "TSPACK1", the size, the cell shift 20
#     and the digests, computed here independently, and depends on each of
#     them;
#   * `sidecar_key` is `cas/l2/<hex>` and `sidecar_key_under` puts the folder
#     in front of `l2/<hex>`;
#   * the sidecar of an `encode_v2` list of a varied tree opens as a
#     `TreeListL2` under the SHA-256 of the list: its tree id, projection,
#     shape, every entry, range, pack record, cell digest and pack root; each
#     section at the next multiple of 8 with zero between and nothing after;
#     the shared sections byte for byte; the same bytes every time.
# =============================================================================

from crypto import sha256
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import BlobSource, TreeDigest
from tstree_codec import (
    SIDECAR_PREFIX,
    CellHasher,
    L2Shape,
    ListEntry,
    Node,
    PackCells,
    PackInfo,
    PackRange,
    PackRecord,
    PackSource,
    TreeList,
    TreeListL2,
    TstreeError,
    encode_v2,
    open_sidecar,
    pack_root_of,
    sidecar_from_v2,
    sidecar_key,
    sidecar_key_under,
)


comptime MIB = 1048576


# ---------------------------------------------------------------------------
# Byte helpers
# ---------------------------------------------------------------------------


def _u16(b: List[UInt8], at: Int) -> Int:
    return Int(b[at]) | (Int(b[at + 1]) << 8)


def _u32(b: List[UInt8], at: Int) -> Int:
    return _u16(b, at) | (_u16(b, at + 2) << 16)


def _u64(b: List[UInt8], at: Int) -> UInt64:
    var out = UInt64(0)
    for i in range(8):
        out |= UInt64(b[at + i]) << UInt64(8 * i)
    return out


def _push(mut b: List[UInt8], value: UInt64, width: Int):
    """Appends `value` as `width` little-endian bytes."""
    for i in range(width):
        b.append(UInt8((value >> UInt64(8 * i)) & 255))


def _same(a: List[UInt8], a_at: Int, b: List[UInt8], b_at: Int, n: Int) -> Bool:
    """Whether a[a_at:a_at + n] and b[b_at:b_at + n] are the same bytes."""
    if a_at + n > len(a) or b_at + n > len(b):
        return False
    for i in range(n):
        if a[a_at + i] != b[b_at + i]:
            return False
    return True


def _span_is(found: Span[UInt8, _], want: List[UInt8]) -> Bool:
    if len(found) != len(want):
        return False
    for i in range(len(want)):
        if found[i] != want[i]:
            return False
    return True


def _pattern(seed: Int, n: Int) -> List[UInt8]:
    """`n` bytes that differ for each `seed` and at each offset."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 131 + seed * 17 + 7) & 255))
    return out^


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


def _slice(data: List[UInt8], start: Int, end: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(start, end):
        out.append(data[i])
    return out^


def _text(data: List[UInt8]) -> String:
    var out = String()
    for b in data:
        out += chr(Int(b))
    return out^


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _align8(n: Int) -> Int:
    return (n + 7) // 8 * 8


def _hex(data: List[UInt8]) -> String:
    var digits = "0123456789abcdef".as_bytes()
    var out = String()
    for b in data:
        out += chr(Int(digits[Int(b) >> 4]))
        out += chr(Int(digits[Int(b) & 15]))
    return out^


def _expected_cells(data: List[UInt8]) -> PackCells:
    """The cells of `data` by the reference: the SHA-256 of each 1 MiB slice,
    the last one short."""
    var digests = List[TreeDigest]()
    for start in range(0, len(data), MIB):
        digests.append(_digest(Span(data)[start : min(start + MIB, len(data))]))
    return PackCells(UInt64(len(data)), digests^)


def _joined(cells: PackCells) -> List[UInt8]:
    var out = List[UInt8]()
    for d in cells.digests:
        out.extend(d.to_bytes())
    return out^


def _independent_root(size: UInt64, cells: List[UInt8]) -> List[UInt8]:
    """The SHA-256 of "TSPACK1", the size (8 bytes, little endian), the cell
    shift (1 byte, 20) and the cell digests."""
    var pre = List[UInt8]()
    for b in "TSPACK1".as_bytes():
        pre.append(b)
    _push(pre, size, 8)
    pre.append(20)
    pre.extend(Span(cells))
    return _sha(Span(pre))


# ---------------------------------------------------------------------------
# A test source of packs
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


def _write[P: PackSource](v2: List[UInt8], mut packs: P) raises TstreeError -> List[UInt8]:
    return sidecar_from_v2(Span(v2), packs)


# ---------------------------------------------------------------------------
# CellHasher and PackCells
# ---------------------------------------------------------------------------


def test_cell_hasher_of_no_bytes_has_size_zero_and_no_digests() raises:
    var hasher = CellHasher()
    assert_equal(hasher.size(), UInt64(0))
    var cells = hasher.finish()
    assert_true(cells == PackCells(UInt64(0), List[TreeDigest]()))
    assert_equal(cells.size, UInt64(0))
    assert_equal(len(cells.digests), 0)


def test_cell_hasher_empty_update_changes_nothing() raises:
    var hasher = CellHasher()
    var none = List[UInt8]()
    hasher.update(Span(none))
    assert_equal(hasher.size(), UInt64(0))
    var ab = _pattern(2, 2)
    hasher.update(Span(ab))
    hasher.update(Span(none))
    assert_equal(hasher.size(), UInt64(2))
    assert_true(hasher.finish() == _expected_cells(ab))


def test_cell_hasher_one_byte_is_one_short_cell() raises:
    var one = _pattern(3, 1)
    var hasher = CellHasher()
    hasher.update(Span(one))
    assert_equal(hasher.size(), UInt64(1))
    var cells = hasher.finish()
    assert_equal(len(cells.digests), 1)
    assert_true(cells.digests[0].to_bytes() == _sha(Span(one)))


def test_cell_hasher_exactly_one_mib_is_one_digest() raises:
    var data = _pattern(1, MIB)
    var hasher = CellHasher()
    hasher.update(Span(data))
    assert_equal(hasher.size(), UInt64(MIB))
    var cells = hasher.finish()
    assert_equal(cells.size, UInt64(MIB))
    assert_equal(len(cells.digests), 1)
    assert_true(cells.digests[0].to_bytes() == _sha(Span(data)))


def test_cell_hasher_one_mib_and_a_byte_is_two_cells_the_second_of_one_byte() raises:
    var data = _pattern(2, MIB + 1)
    var hasher = CellHasher()
    hasher.update(Span(data))
    var cells = hasher.finish()
    assert_equal(cells.size, UInt64(MIB + 1))
    assert_equal(len(cells.digests), 2)
    assert_true(cells.digests[0].to_bytes() == _sha(Span(data)[0:MIB]))
    assert_true(cells.digests[1].to_bytes() == _sha(Span(data)[MIB:]))
    var last = List[UInt8]()
    last.append(data[MIB])
    assert_true(cells.digests[1].to_bytes() == _sha(Span(last)))


def test_cell_hasher_one_mib_less_a_byte_is_one_short_cell() raises:
    var data = _pattern(4, MIB - 1)
    var hasher = CellHasher()
    hasher.update(Span(data))
    assert_true(hasher.finish() == _expected_cells(data))
    assert_equal(len(_expected_cells(data).digests), 1)


def test_cell_hasher_two_mib_in_one_update_has_no_empty_third_cell() raises:
    var data = _pattern(3, 2 * MIB)
    var hasher = CellHasher()
    hasher.update(Span(data))
    var cells = hasher.finish()
    assert_equal(len(cells.digests), 2)
    assert_true(cells.digests[0].to_bytes() == _sha(Span(data)[0:MIB]))
    assert_true(cells.digests[1].to_bytes() == _sha(Span(data)[MIB:]))


def test_cell_hasher_updates_of_1_then_a_mib_less_1_then_5_equal_one_update() raises:
    var data = _pattern(5, MIB + 5)
    var split = CellHasher()
    split.update(Span(data)[0:1])
    assert_equal(split.size(), UInt64(1))
    split.update(Span(data)[1:MIB])
    assert_equal(split.size(), UInt64(MIB))
    split.update(Span(data)[MIB:])
    assert_equal(split.size(), UInt64(MIB + 5))
    var whole = CellHasher()
    whole.update(Span(data))
    var cells = split.finish()
    assert_true(cells == whole.finish())
    assert_equal(len(cells.digests), 2)
    assert_true(cells.digests[0].to_bytes() == _sha(Span(data)[0:MIB]))
    assert_true(cells.digests[1].to_bytes() == _sha(Span(data)[MIB:]))


def test_cell_hasher_pieces_across_cell_edges_match_independent_sha256() raises:
    var data = _pattern(4, 3 * MIB + MIB // 2)
    var hasher = CellHasher()
    var at = 0
    var pieces: List[Int] = [1, 7, MIB - 1, MIB + 1]
    for piece in pieces:
        hasher.update(Span(data)[at : at + piece])
        at += piece
        assert_equal(hasher.size(), UInt64(at))
    hasher.update(Span(data)[at:])
    assert_equal(hasher.size(), UInt64(len(data)))
    var cells = hasher.finish()
    assert_true(cells == PackCells.of(Span(data)))
    assert_true(cells == _expected_cells(data))
    assert_equal(len(cells.digests), 4)
    assert_equal(cells.size, UInt64(len(data)))


def test_cell_hasher_one_byte_at_a_time_over_a_cell_edge_matches_the_whole() raises:
    var data = _pattern(6, MIB + 3)
    var hasher = CellHasher()
    for i in range(len(data)):
        hasher.update(Span(data)[i : i + 1])
    assert_true(hasher.finish() == PackCells.of(Span(data)))


def test_cell_hasher_after_finish_is_empty_and_starts_a_new_pack() raises:
    var hasher = CellHasher()
    var first = _pattern(1, MIB + 9)
    hasher.update(Span(first))
    var done = hasher.finish()
    assert_equal(done.size, UInt64(MIB + 9))
    assert_equal(hasher.size(), UInt64(0))
    assert_true(hasher.finish() == PackCells(UInt64(0), List[TreeDigest]()))
    var second = _pattern(2, 5)
    hasher.update(Span(second))
    assert_equal(hasher.size(), UInt64(5))
    assert_true(hasher.finish() == _expected_cells(second))


def test_pack_cells_of_bytes_equal_the_hasher_and_the_reference() raises:
    var data = _pattern(7, MIB + 100)
    var hasher = CellHasher()
    hasher.update(Span(data))
    assert_true(PackCells.of(Span(data)) == hasher.finish())
    assert_true(PackCells.of(Span(data)) == _expected_cells(data))
    var none = List[UInt8]()
    assert_true(PackCells.of(Span(none)) == PackCells(UInt64(0), List[TreeDigest]()))


def test_pack_cells_differ_by_size_and_by_digest() raises:
    var a = _pattern(1, 10)
    var b = _pattern(2, 10)
    assert_false(PackCells.of(Span(a)) == PackCells.of(Span(b)))
    var longer = _pattern(1, 11)
    assert_false(PackCells.of(Span(a)) == PackCells.of(Span(longer)))


def test_pack_root_of_is_the_sha256_of_tspack1_size_shift_and_cells() raises:
    var data = _pattern(8, MIB + 100)
    var cells = _joined(_expected_cells(data))
    assert_equal(len(cells), 64)
    var found = pack_root_of(UInt64(len(data)), Span(cells))
    assert_true(found.to_bytes() == _independent_root(UInt64(len(data)), cells))
    var small = _pattern(9, 12)
    var one = _joined(_expected_cells(small))
    assert_true(
        pack_root_of(UInt64(12), Span(one)).to_bytes()
        == _independent_root(UInt64(12), one)
    )


def test_pack_root_of_depends_on_the_size_and_on_every_cell_byte() raises:
    var cells = _joined(_expected_cells(_pattern(1, 100)))
    var base = pack_root_of(UInt64(100), Span(cells))
    assert_false(base == pack_root_of(UInt64(101), Span(cells)))
    var changed = cells.copy()
    changed[31] = changed[31] ^ 1
    assert_false(base == pack_root_of(UInt64(100), Span(changed)))
    assert_true(base == pack_root_of(UInt64(100), Span(cells)))


# ---------------------------------------------------------------------------
# Keys
# ---------------------------------------------------------------------------


def test_sidecar_prefix_and_key_are_cas_l2_and_the_hex_of_the_id() raises:
    assert_equal(String(SIDECAR_PREFIX), "cas/l2/")
    var raw = List[UInt8]()
    for i in range(32):
        raw.append(UInt8((i * 9 + 0xA) & 255))
    var id = TreeDigest.from_bytes(Span(raw)).value()
    assert_equal(sidecar_key(id), "cas/l2/" + _hex(raw))
    assert_equal(sidecar_key(id), "cas/l2/" + id.hex())
    assert_equal(sidecar_key(_filled(0xAB)), "cas/l2/" + _repeat("ab", 32))
    assert_equal(sidecar_key(_filled(0)), "cas/l2/" + _repeat("0", 64))


def test_sidecar_key_under_a_folder_puts_l2_and_the_hex_after_it() raises:
    var id = _filled(0xAB)
    assert_equal(sidecar_key_under("store/", id), "store/l2/" + id.hex())
    assert_equal(sidecar_key_under("cas/", id), sidecar_key(id))
    assert_equal(sidecar_key_under("", id), "l2/" + id.hex())
    assert_equal(sidecar_key_under("a/b/", id), "a/b/l2/" + id.hex())


# ---------------------------------------------------------------------------
# A varied tree, written and opened back
# ---------------------------------------------------------------------------


def _varied_list(a: List[UInt8], b: List[UInt8]) raises -> TreeList:
    """Entries in no order: a directory of mode 0750, a file covering pack
    `out/a/0`, files over the ends of `out/b/0` with a gap between, an empty
    file, a link, an empty directory of mode 01777; `lib` is implied."""
    var entries = List[ListEntry]()
    entries.append(ListEntry.symlink("lib/link", "b.txt"))
    entries.append(
        ListEntry.file(
            "bin/cc",
            0o755,
            UInt64(len(a)),
            BlobSource("out/a/0", 0),
            _digest(Span(a)),
        )
    )
    entries.append(ListEntry.dir("tmp", 0o1777))
    entries.append(ListEntry.file("empty", 0o644, 0))
    entries.append(
        ListEntry.file(
            "lib/b.txt",
            0o644,
            40,
            BlobSource("out/b/0", 60),
            _digest(Span(b)[60:100]),
        )
    )
    entries.append(ListEntry.dir("bin", 0o750))
    entries.append(
        ListEntry.file(
            "lib/a.txt",
            0o644,
            10,
            BlobSource("out/b/0", 0),
            _digest(Span(b)[0:10]),
        )
    )
    return TreeList(entries^)


def _sidecar(
    bytes: List[UInt8], tree_id: TreeDigest
) raises TstreeError -> TreeListL2[origin_of(bytes)]:
    return open_sidecar(
        Optional[Span[UInt8, origin_of(bytes)]](Span(bytes)), tree_id
    )


def _lookup[o: ImmOrigin](list: TreeListL2[o], path: List[String]) raises -> UInt64:
    """The entry at `path` (its names) by `dir_lookup` from the root."""
    var at = UInt64(0)
    for name in path:
        var found = list.dir_lookup(at, name.as_bytes())
        assert_true(found.__bool__(), "no " + name + " in the list")
        at = found.value()
    return at


def test_sidecar_of_an_encode_v2_list_opens_under_the_sha256_of_the_list() raises:
    var a = _pattern(1, MIB + 100)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var packs = TablePacks()
    packs.add("out/a/0", _info(a, 0, True))
    packs.add("out/b/0", _info(b, UInt64(5 << 20), False))
    var l2 = _write(v2, packs)
    assert_equal(len(packs.asked), 2)
    assert_equal(packs.asked[0], "out/a/0")
    assert_equal(packs.asked[1], "out/b/0")
    var id = TreeDigest.of(Span(v2))
    var list = _sidecar(l2, id)
    assert_true(list.tree_id() == id)
    assert_true(list.projection() == v2)
    assert_true(list.projection_digest() == id)
    list.check_tree_id()
    assert_true(_span_is(list.bytes(), l2))
    assert_equal(list.len(), 9)
    assert_equal(
        list.shape(),
        L2Shape(
            UInt32(9),
            UInt32(4),
            UInt64(MIB + 100 + 10 + 40),
            UInt32(2),
            UInt32(4),
            UInt64(46),
        ),
    )


def test_sidecar_of_an_encode_v2_list_holds_every_entry_written() raises:
    var a = _pattern(1, MIB + 100)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var packs = TablePacks()
    packs.add("out/a/0", _info(a, 0, True))
    packs.add("out/b/0", _info(b, UInt64(5 << 20), False))
    var l2 = _write(v2, packs)
    var list = _sidecar(l2, TreeDigest.of(Span(v2)))
    var paths: List[List[String]] = [
        ["bin"],
        ["bin", "cc"],
        ["empty"],
        ["lib"],
        ["lib", "a.txt"],
        ["lib", "b.txt"],
        ["lib", "link"],
        ["tmp"],
    ]
    var nodes = List[Node]()
    nodes.append(Node.dir(0, "bin", 0o750, 5, 1))
    nodes.append(Node.file(1, "cc", 0o755, UInt32(0), 0, UInt64(MIB + 100)))
    nodes.append(Node.file(0, "empty", 0o644, Optional[UInt32](), 0, 0))
    nodes.append(Node.dir(0, "lib", 0o755, 6, 3))
    nodes.append(Node.file(3, "a.txt", 0o644, UInt32(1), 0, 10))
    nodes.append(Node.file(3, "b.txt", 0o644, UInt32(1), 60, 40))
    nodes.append(Node.symlink(3, "link", "b.txt"))
    nodes.append(Node.dir(0, "tmp", 0o1777, 9, 0))
    for i in range(len(paths)):
        var index = _lookup(list, paths[i])
        assert_equal(list.node(index).value(), nodes[i])
    assert_equal(_lookup(list, ["bin"]), UInt64(1))
    assert_equal(_lookup(list, ["lib", "link"]), UInt64(8))
    assert_true(list.file_sha256(_lookup(list, ["bin", "cc"])).value() == _digest(Span(a)))
    var empty = List[UInt8]()
    assert_true(
        list.file_sha256(_lookup(list, ["empty"])).value() == _digest(Span(empty))
    )
    assert_true(
        list.file_sha256(_lookup(list, ["lib", "b.txt"])).value()
        == _digest(Span(b)[60:100])
    )


def test_sidecar_of_an_encode_v2_list_ranges_hold_every_file() raises:
    var a = _pattern(1, MIB + 100)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var packs = TablePacks()
    packs.add("out/a/0", _info(a, 0, True))
    packs.add("out/b/0", _info(b, 0, False))
    var l2 = _write(v2, packs)
    var list = _sidecar(l2, TreeDigest.of(Span(v2)))
    var ranges = list.ranges()
    # The two files of pack 1 are 50 bytes apart: one range holds both.
    assert_equal(len(ranges), 2)
    assert_equal(ranges[0], PackRange(UInt32(0), UInt64(0), UInt64(MIB + 100)))
    assert_equal(ranges[1], PackRange(UInt32(1), UInt64(0), UInt64(100)))


def test_sidecar_of_an_encode_v2_list_holds_the_packs_cells_and_roots() raises:
    var a = _pattern(1, MIB + 100)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var packs = TablePacks()
    packs.add("out/a/0", _info(a, 0, True))
    packs.add("out/b/0", _info(b, UInt64(5 << 20), False))
    var l2 = _write(v2, packs)
    var list = _sidecar(l2, TreeDigest.of(Span(v2)))
    assert_equal(list.pack_count(), UInt32(2))
    # Pack a is covered whole by bin/cc and shared (3); pack b has a gap (0).
    assert_equal(
        list.pack_record(UInt32(0)).value(),
        PackRecord(
            "out/a/0", UInt64(MIB + 100), UInt64(0), UInt32(2), UInt8(20), UInt8(3)
        ),
    )
    assert_equal(
        list.pack_record(UInt32(1)).value(),
        PackRecord("out/b/0", UInt64(100), UInt64(2), UInt32(1), UInt8(20), UInt8(0)),
    )
    assert_false(list.pack_record(UInt32(2)).__bool__())
    assert_equal(list.pack_key(UInt32(0)).value(), "out/a/0")
    assert_equal(list.upload_part_size(UInt32(0)).value(), UInt64(0))
    assert_equal(list.upload_part_size(UInt32(1)).value(), UInt64(5 << 20))
    var first = _expected_cells(a)
    var second = _expected_cells(b)
    for cell in range(2):
        assert_true(list.cell_digest(UInt32(0), UInt32(cell)).value() == first.digests[cell])
    assert_false(list.cell_digest(UInt32(0), UInt32(2)).__bool__())
    assert_true(list.cell_digest(UInt32(1), UInt32(0)).value() == second.digests[0])
    assert_false(list.cell_digest(UInt32(1), UInt32(1)).__bool__())
    assert_true(
        list.pack_root(UInt32(0)).value().to_bytes()
        == _independent_root(UInt64(MIB + 100), _joined(first))
    )
    assert_true(
        list.pack_root(UInt32(1)).value().to_bytes()
        == _independent_root(UInt64(100), _joined(second))
    )
    assert_true(
        list.pack_root(UInt32(0)).value()
        == pack_root_of(UInt64(MIB + 100), Span(_joined(first)))
    )


def test_sidecar_of_an_encode_v2_list_is_laid_out_and_copies_the_shared_sections() raises:
    var a = _pattern(1, MIB + 100)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var packs = TablePacks()
    packs.add("out/a/0", _info(a))
    packs.add("out/b/0", _info(b))
    var l2 = _write(v2, packs)
    assert_equal(_text(_slice(l2, 0, 8)), "TSL2TREE")
    # Entries, sha256s, packs, cells, keys, names, ranges, extensions.
    var units: List[Int] = [32, 32, 48, 32, 1, 1, 24, 1]
    var at = 192
    for i in range(8):
        var offset = Int(_u64(l2, 56 + 16 * i))
        var count = Int(_u64(l2, 64 + 16 * i))
        assert_equal(offset, _align8(at))
        for gap in range(at, offset):
            assert_equal(Int(l2[gap]), 0)
        at = offset + count * units[i]
    assert_equal(at, len(l2))
    assert_equal(Int(_u64(l2, 64 + 16 * 7)), 0)
    # The v2 sections 0, 1, 3, 4 and 5 are the L2 sections 0, 1, 4, 5 and 6.
    var from_v2: List[Int] = [0, 1, 3, 4, 5]
    var to_l2: List[Int] = [0, 1, 4, 5, 6]
    for i in range(5):
        var source = _v2_section(v2, from_v2[i])
        var target = Int(_u64(l2, 56 + 16 * to_l2[i]))
        assert_true(_same(l2, target, v2, source[0], source[1]))


def test_sidecar_of_an_encode_v2_list_is_the_same_every_time() raises:
    var a = _pattern(1, 300)
    var b = _pattern(2, 100)
    var v2 = encode_v2(_varied_list(a, b))
    var first = TablePacks()
    first.add("out/a/0", _info(a))
    first.add("out/b/0", _info(b))
    var second = TablePacks()
    second.add("out/a/0", _info(a))
    second.add("out/b/0", _info(b))
    assert_true(_write(v2, first) == _write(v2, second))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

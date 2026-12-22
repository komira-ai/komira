# =============================================================================
# tstree_codec/tests/test_list_v2_encode.mojo — the writer of the version 2
# tree list: the bytes `encode_v2` makes, their order, its refusals, and the
# tree those bytes read as.
# =============================================================================
#
# The cases are those of `crates/tierstore/src/tree_list_v2_tests/encode.rs`
# of komira-ai/tierstore. Each test holds that:
#   * a list of one file in one pack is written as exactly the bytes laid out
#     by hand in the test, section by section, padding zero;
#   * the empty list is the root alone (one entry, no keys, names or ranges),
#     and it builds to the tree of no entries;
#   * a directory only the paths imply is an entry of mode 0755 at each level,
#     and a listed directory sets its mode whether it comes before or after
#     the paths below it;
#   * entries are breadth first with the children of each directory sorted
#     bytewise, and the same entries in any order are the same bytes;
#   * a name is stored once however many directories hold it, and a link's
#     target is stored right after its name, not interned;
#   * keys are sorted and each is stored once, and a file's key number is its
#     place in that order;
#   * ranges are sorted by key then offset; spans of two keys never merge; a
#     span that begins at most 65536 bytes after the end of the range before
#     it merges (65536 merges, 65537 does not), overlapping and contained
#     spans merge to the furthest end, and an end past 2^64 - 1 is cut to it;
#   * a file of size 0 has key 0, offset 0 and, with no digest, the digest of
#     no bytes; directories and links have the zero digest; a file of size 0
#     with a source writes no range and builds with no source;
#   * a file of size above 0 with no digest is refused `MISSING_SHA256`, and a
#     name of 256 bytes `NAME_TOO_LONG` (255 is written), and a list whose
#     bytes would pass 256 MiB `TOO_LARGE` with the size it would have, each
#     with the whole message and no index;
#   * the written list builds the root, records and files `build_tree` makes
#     of the same entries, and hands out one span per distinct digest, that
#     of the first file in the order of the entries.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import (
    BuiltTree,
    BlobSource,
    NewEntry,
    NewKind,
    TreeDigest,
    TreeLimits,
    build_tree,
)
from tstree_codec import (
    MAX_TREE_LIST_BYTES,
    ListEntry,
    ListSpan,
    SpanSink,
    TreeList,
    TreeListV2,
    TstreeError,
    TstreeRefusal,
    encode_v2,
)


comptime MAX_U64 = ~UInt64(0)


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _sha7() -> TreeDigest:
    """The digest of 32 bytes of 7: a file's digest in these tests."""
    var raw = List[UInt8](length=32, fill=7)
    return TreeDigest.from_bytes(Span(raw)).value()


def _empty_digest() -> TreeDigest:
    return TreeDigest.of("".as_bytes())


# --- entries -----------------------------------------------------------------


def _file(
    path: String,
    size: UInt64,
    key: String = "",
    offset: UInt64 = 0,
    sha256: Optional[TreeDigest] = None,
) raises -> ListEntry:
    """A file of mode 0644; it has a source when `key` is not empty."""
    var source = Optional[BlobSource]()
    if key.byte_length() > 0:
        source = Optional[BlobSource](BlobSource(key, offset))
    return ListEntry.file(path, UInt16(0o644), size, source=source, sha256=sha256)


def _packed(path: String, key: String, offset: UInt64, size: UInt64) raises -> ListEntry:
    """A file of `size` bytes at `offset` of pack `key`, with a digest of its
    own."""
    var seed = path + "|" + String(offset) + "|" + String(size)
    return _file(path, size, key, offset, TreeDigest.of(seed.as_bytes()))


def _dir(path: String, mode: UInt16) raises -> ListEntry:
    return ListEntry.dir(path, mode)


def _link(path: String, target: String) -> ListEntry:
    return ListEntry.symlink(path, target)


def _of(var a: ListEntry) -> List[ListEntry]:
    var out = List[ListEntry]()
    out.append(a^)
    return out^


def _of(var a: ListEntry, var b: ListEntry) -> List[ListEntry]:
    var out = _of(a^)
    out.append(b^)
    return out^


def _of(var a: ListEntry, var b: ListEntry, var c: ListEntry) -> List[ListEntry]:
    var out = _of(a^, b^)
    out.append(c^)
    return out^


def _of(
    var a: ListEntry, var b: ListEntry, var c: ListEntry, var d: ListEntry
) -> List[ListEntry]:
    var out = _of(a^, b^, c^)
    out.append(d^)
    return out^


def _encode(var entries: List[ListEntry]) raises -> List[UInt8]:
    return encode_v2(TreeList(entries^))


# --- decoding what was written ----------------------------------------------


def _u16_at(b: List[UInt8], at: Int) -> Int:
    return Int(b[at]) | (Int(b[at + 1]) << 8)


def _u32_at(b: List[UInt8], at: Int) -> Int:
    return _u16_at(b, at) | (_u16_at(b, at + 2) << 16)


def _u64_at(b: List[UInt8], at: Int) -> UInt64:
    var out = UInt64(0)
    for i in range(8):
        out |= UInt64(b[at + i]) << UInt64(8 * i)
    return out


def _text(b: List[UInt8], start: Int, end: Int) -> String:
    var out = String()
    for i in range(start, end):
        out += chr(Int(b[i]))
    return out^


# The header: the offset of section `i` is the u32 at 16 + 8 * i, its count the
# u32 at 20 + 8 * i. The sections are entries, digests, key offsets, keys,
# names and ranges.
comptime _ENTRIES = 0
comptime _DIGESTS = 1
comptime _KEYS = 3
comptime _NAMES = 4
comptime _RANGES = 5


def _count(b: List[UInt8], section: Int) -> Int:
    return _u32_at(b, 20 + 8 * section)


def _names_blob(b: List[UInt8]) -> String:
    var at = _u32_at(b, 16 + 8 * _NAMES)
    return _text(b, at, at + _count(b, _NAMES))


@fieldwise_init
struct _Row(Copyable, Movable):
    """One entry record of an encoded list, decoded, with its digest."""

    var name: String
    var parent: Int
    var name_off: Int
    var x: Int  # a file's key, a directory's first child
    var kind: Int
    var mode: Int
    var flags: Int
    var a: UInt64  # a file's offset, a directory's child count, a link's target offset
    var b: UInt64  # a file's size, a link's target length
    var sha: TreeDigest


def _rows(b: List[UInt8]) raises -> List[_Row]:
    var at = _u32_at(b, 16 + 8 * _ENTRIES)
    var digests_at = _u32_at(b, 16 + 8 * _DIGESTS)
    var names_at = _u32_at(b, 16 + 8 * _NAMES)
    var out = List[_Row]()
    for i in range(_count(b, _ENTRIES)):
        var r = at + 32 * i
        var name_off = _u32_at(b, r + 4)
        var name_len = Int(b[r + 14])
        var kind_mode = _u16_at(b, r + 12)
        var sha = TreeDigest.from_bytes(
            Span(b)[digests_at + 32 * i : digests_at + 32 * i + 32]
        ).value()
        out.append(
            _Row(
                _text(b, names_at + name_off, names_at + name_off + name_len),
                _u32_at(b, r),
                name_off,
                _u32_at(b, r + 8),
                kind_mode >> 12,
                kind_mode & 0o7777,
                Int(b[r + 15]),
                _u64_at(b, r + 16),
                _u64_at(b, r + 24),
                sha,
            )
        )
    return out^


def _names_of(rows: List[_Row]) -> List[String]:
    var out = List[String]()
    for i in range(len(rows)):
        out.append(rows[i].name)
    return out^


def _row(rows: List[_Row], name: String) raises -> _Row:
    """The first row of that name."""
    for i in range(len(rows)):
        if rows[i].name == name:
            return rows[i].copy()
    raise Error("test: no entry named " + name)


def _assert_texts(got: List[String], want: List[String], what: String) raises:
    assert_equal(len(got), len(want), what + ": count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + " " + String(i))


def _texts(*items: String) -> List[String]:
    var out = List[String]()
    for item in items:
        out.append(String(item))
    return out^


def _ranges_of(var entries: List[ListEntry]) raises -> List[String]:
    """The ranges `encode_v2` wrote for `entries`, each as `key@offset+len`."""
    var bytes = _encode(entries^)
    var list = TreeListV2.open(Span(bytes))
    var keys = list.keys()
    var ranges = list.ranges()
    var out = List[String]()
    for i in range(len(ranges)):
        out.append(
            keys[Int(ranges[i].key)]
            + "@"
            + String(ranges[i].offset)
            + "+"
            + String(ranges[i].len)
        )
    return out^


def _assert_same_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            Int(got[i]), Int(want[i]), what + ": byte at offset " + String(i)
        )


# --- writing bytes by hand ---------------------------------------------------


def _put_u16(mut out: List[UInt8], value: Int):
    out.append(UInt8(value & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))


def _put_u32(mut out: List[UInt8], value: Int):
    _put_u16(out, value & 0xFFFF)
    _put_u16(out, (value >> 16) & 0xFFFF)


def _put_u64(mut out: List[UInt8], value: UInt64):
    for i in range(8):
        out.append(UInt8((value >> UInt64(8 * i)) & 0xFF))


def _put_text(mut out: List[UInt8], text: String):
    for byte in text.as_bytes():
        out.append(byte)


def _put_zeros(mut out: List[UInt8], count: Int):
    for _ in range(count):
        out.append(0)


# --- sinks and trees ---------------------------------------------------------


struct _Spans(Movable, SpanSink):
    var spans: List[ListSpan]

    def __init__(out self):
        self.spans = List[ListSpan]()

    def span(mut self, span: ListSpan):
        self.spans.append(span)


def _build(b: List[UInt8], mut sink: _Spans) raises -> BuiltTree:
    var list = TreeListV2.open(Span(b))
    return list.build(TreeLimits(), sink)


def _has_record(tree: BuiltTree, digest: TreeDigest) -> Bool:
    for i in range(len(tree.records)):
        if tree.records[i].digest == digest:
            return True
    return False


def _has_file(tree: BuiltTree, path: String) -> Bool:
    for i in range(len(tree.files)):
        if tree.files[i].path == path:
            return True
    return False


def _assert_same_tree_as_sets(got: BuiltTree, want: BuiltTree) raises:
    """The same root, the same records as a set, the same files as a set."""
    assert_equal(got.root.hex(), want.root.hex(), "root")
    assert_equal(len(got.records), len(want.records), "record count")
    for i in range(len(want.records)):
        assert_true(_has_record(got, want.records[i].digest), "record " + String(i))
    assert_equal(len(got.files), len(want.files), "file count")
    for i in range(len(want.files)):
        assert_true(_has_file(got, want.files[i].path), want.files[i].path)
        for k in range(len(got.files)):
            if got.files[k].path == want.files[i].path:
                assert_true(got.files[k] == want.files[i], want.files[i].path)


def _contains(items: List[String], item: String) -> Bool:
    for i in range(len(items)):
        if items[i] == item:
            return True
    return False


def _assert_builds_like_the_entries(var tree: TreeList) raises:
    """Opening and building what `encode_v2` writes gives the tree `build_tree`
    makes of the same entries, and the spans handed out are those of the files
    of size above 0, one for each digest."""
    var bytes = encode_v2(tree)
    var sink = _Spans()
    var built = _build(bytes, sink)
    var entries = tree.into_entries()
    var expected = build_tree(None, entries, TreeLimits())
    _assert_same_tree_as_sets(built, expected)

    var seen = List[String]()
    for i in range(len(sink.spans)):
        var hex = sink.spans[i].sha256.hex()
        assert_false(_contains(seen, hex), "two spans of digest " + hex)
        seen.append(hex)
    var wanted = List[String]()
    for i in range(len(entries)):
        if entries[i].kind == NewKind.FILE and entries[i].size > 0:
            var hex = entries[i].digest.hex()
            if not _contains(wanted, hex):
                wanted.append(hex)
    assert_equal(len(seen), len(wanted), "spans for the distinct digests")
    for i in range(len(wanted)):
        assert_true(_contains(seen, wanted[i]), "no span of digest " + wanted[i])


# --- refusals ----------------------------------------------------------------


def _encode_refusal(var entries: List[ListEntry]) raises -> TstreeError:
    """The error `encode_v2` raises; fails when it writes."""
    try:
        _ = encode_v2(TreeList(entries^))
    except e:
        return e.copy()
    raise Error("test: the entries were written")


def _assert_name_too_long(var entries: List[ListEntry], path: String) raises:
    var e = _encode_refusal(entries^)
    assert_equal(String(e.refusal), String(TstreeRefusal.NAME_TOO_LONG))
    assert_equal(e.message, 'name too long in "' + path + '"')
    assert_equal(e.index, -1)


# --- the tests ---------------------------------------------------------------


def test_a_list_over_256_mib_is_refused_too_large_with_its_size() raises:
    # One link whose target is a little under the bound, as tierstore's test
    # of its writer. The entries (root and link) and their digests end at
    # 192, the key offsets at 196, the keys (none) at 200, the names (`l` and
    # the target) at 201 + the target, and the ranges (none) begin at the
    # next multiple of 8.
    var target = String("t") * (MAX_TREE_LIST_BYTES - 100)
    var size = (201 + target.byte_length() + 7) // 8 * 8
    assert_true(size > MAX_TREE_LIST_BYTES)
    var e = _encode_refusal(_of(ListEntry.symlink("l", target^)))
    assert_equal(String(e.refusal), "TOO_LARGE")
    assert_equal(
        e.message,
        "tree list too large: "
        + String(size)
        + " bytes, at most 268435456",
    )
    assert_equal(e.index, -1)


def test_a_tiny_list_is_written_as_these_bytes() raises:
    var got = _encode(_of(_file("a", 3, "k", 5, _sha7())))
    var want = List[UInt8]()
    # Header: magic, major 1, minor 0, flags 0.
    _put_text(want, "TSTREE")
    _put_zeros(want, 2)
    _put_u16(want, 1)
    _put_u16(want, 0)
    _put_u32(want, 0)
    # Six (offset, count): entries 64 x2, digests 128 x2, key offsets 192 x1,
    # keys 200 x1, names 208 x1, ranges 216 x1.
    var offsets: List[Int] = [64, 128, 192, 200, 208, 216]
    var counts: List[Int] = [2, 2, 1, 1, 1, 1]
    for i in range(6):
        _put_u32(want, offsets[i])
        _put_u32(want, counts[i])
    assert_equal(len(want), 64)
    # The root: parent 0, name offset 0, first child 1, directory 0755, name
    # length 0, flags 0, one child, size 0.
    _put_u32(want, 0)
    _put_u32(want, 0)
    _put_u32(want, 1)
    _put_u16(want, 0x11ED)
    _put_zeros(want, 2)
    _put_u64(want, 1)
    _put_u64(want, 0)
    # File a: parent 0, name offset 0, key 0, file 0644, name length 1, flags
    # 0, offset 5, size 3.
    _put_u32(want, 0)
    _put_u32(want, 0)
    _put_u32(want, 0)
    _put_u16(want, 0x01A4)
    want.append(1)
    want.append(0)
    _put_u64(want, 5)
    _put_u64(want, 3)
    assert_equal(len(want), 128)
    # Digests: zero for the root, then the file's.
    _put_zeros(want, 32)
    var sha = _sha7().to_bytes()
    for i in range(len(sha)):
        want.append(sha[i])
    assert_equal(len(want), 192)
    # Key offsets 0 and 1, then the key, padded to 208.
    _put_u32(want, 0)
    _put_u32(want, 1)
    _put_text(want, "k")
    _put_zeros(want, 7)
    # The names, padded to 216.
    _put_text(want, "a")
    _put_zeros(want, 7)
    # The range: key 0, four zero bytes, offset 5, length 3.
    _put_u32(want, 0)
    _put_zeros(want, 4)
    _put_u64(want, 5)
    _put_u64(want, 3)
    _assert_same_bytes(got, want, "tiny list")


def test_an_empty_list_is_the_root_alone() raises:
    var bytes = _encode(List[ListEntry]())
    var rows = _rows(bytes)
    assert_equal(len(rows), 1)
    assert_equal(rows[0].kind, 1)
    assert_equal(rows[0].mode, 0o755)
    assert_equal(rows[0].a, 0)
    assert_equal(rows[0].x, 1)
    var list = TreeListV2.open(Span(bytes))
    assert_equal(list.len(), 1)
    assert_true(list.is_empty())
    assert_equal(len(list.keys()), 0)
    assert_equal(len(list.ranges()), 0)
    assert_equal(_count(bytes, _KEYS), 0)
    assert_equal(_count(bytes, _NAMES), 0)
    assert_equal(_count(bytes, _RANGES), 0)


def test_an_empty_list_builds_the_tree_of_no_entries() raises:
    var bytes = _encode(List[ListEntry]())
    var sink = _Spans()
    var built = _build(bytes, sink)
    var expected = build_tree(None, List[NewEntry](), TreeLimits())
    assert_equal(built.root.hex(), expected.root.hex())
    assert_equal(len(built.records), 1)
    assert_true(built.records[0].record == expected.records[0].record)
    assert_equal(len(built.files), 0)
    assert_equal(len(sink.spans), 0)


def test_an_implied_directory_is_an_entry_of_mode_0755() raises:
    var rows = _rows(_encode(_of(_file("a/b/c", 0))))
    _assert_texts(_names_of(rows), _texts("", "a", "b", "c"), "names")
    assert_equal(rows[1].kind, 1)
    assert_equal(rows[1].mode, 0o755)
    assert_equal(rows[1].parent, 0)
    assert_equal(rows[2].kind, 1)
    assert_equal(rows[2].mode, 0o755)
    assert_equal(rows[2].parent, 1)
    assert_equal(rows[3].kind, 0)
    assert_equal(rows[3].parent, 2)
    # Each holds its one child: first child and count.
    assert_equal(rows[1].x, 2)
    assert_equal(rows[1].a, 1)
    assert_equal(rows[2].x, 3)
    assert_equal(rows[2].a, 1)


def test_a_listed_directory_before_its_children_sets_its_mode() raises:
    var rows = _rows(_encode(_of(_dir("a", 0o700), _file("a/f", 0))))
    assert_equal(rows[1].name, "a")
    assert_equal(rows[1].mode, 0o700)


def test_a_listed_directory_after_its_children_sets_its_mode() raises:
    var rows = _rows(_encode(_of(_file("a/f", 0), _dir("a", 0o700))))
    assert_equal(rows[1].name, "a")
    assert_equal(rows[1].mode, 0o700)


def test_a_listed_directory_below_an_implied_one_leaves_the_implied_mode() raises:
    var rows = _rows(_encode(_of(_dir("x/y", 0o1777), _dir("e", 0o500))))
    assert_equal(_row(rows, "x").mode, 0o755)
    assert_equal(_row(rows, "y").mode, 0o1777)


def test_a_listed_directory_with_nothing_in_it_has_no_children() raises:
    var rows = _rows(_encode(_of(_dir("x/y", 0o1777), _dir("e", 0o500))))
    assert_equal(_row(rows, "e").mode, 0o500)
    assert_equal(_row(rows, "e").a, 0)
    assert_equal(_row(rows, "e").kind, 1)


def test_entries_are_breadth_first_with_siblings_sorted_bytewise() raises:
    var entries = List[ListEntry]()
    entries.append(_file("b/x", 0))
    entries.append(_file("a/z", 0))
    entries.append(_file("a/y/q", 0))
    entries.append(_file("B", 0))
    entries.append(_file("ab", 0))
    entries.append(_file("a/y2", 0))
    var rows = _rows(_encode(entries^))
    # An upper case name before a lower case one, a prefix before its
    # extension, each directory's children after those of the directories
    # before it.
    _assert_texts(
        _names_of(rows),
        _texts("", "B", "a", "ab", "b", "y", "y2", "z", "x", "q"),
        "names",
    )
    # Children of a: entries 5..8, of b: 8..9, of a/y: 9..10.
    assert_equal(rows[2].x, 5)
    assert_equal(rows[2].a, 3)
    assert_equal(rows[4].x, 8)
    assert_equal(rows[4].a, 1)
    assert_equal(rows[5].x, 9)
    assert_equal(rows[5].a, 1)
    var parents: List[Int] = [0, 0, 0, 0, 0, 2, 2, 2, 4, 5]
    for i in range(len(parents)):
        assert_equal(rows[i].parent, parents[i], "parent of entry " + String(i))
    assert_equal(rows[0].x, 1)
    assert_equal(rows[0].a, 4)


def _mixed_entries() raises -> List[ListEntry]:
    var entries = List[ListEntry]()
    entries.append(_packed("z/a", "k2", 7, 100))
    entries.append(_packed("z/b", "k1", 0, 50))
    entries.append(_link("l", "z/a"))
    entries.append(_dir("e", 0o700))
    entries.append(_file("empty", 0))
    entries.append(_packed("a/b/c", "k1", 60, 5))
    return entries^


def test_the_same_entries_in_reverse_order_are_the_same_bytes() raises:
    var expected = _encode(_mixed_entries())
    var reversed = List[ListEntry]()
    var entries = _mixed_entries()
    for i in range(len(entries)):
        reversed.append(entries[len(entries) - 1 - i].copy())
    _assert_same_bytes(_encode(reversed^), expected, "reversed")


def test_the_same_entries_rotated_are_the_same_bytes() raises:
    var expected = _encode(_mixed_entries())
    var entries = _mixed_entries()
    for shift in range(1, len(entries)):
        var rotated = List[ListEntry]()
        for i in range(len(entries)):
            rotated.append(entries[(i + shift) % len(entries)].copy())
        _assert_same_bytes(
            _encode(rotated^), expected, "rotated by " + String(shift)
        )


def test_a_name_is_in_the_names_once() raises:
    var bytes = _encode(_of(_file("d1/same", 0), _file("d2/same", 0)))
    var rows = _rows(bytes)
    _assert_texts(_names_of(rows), _texts("", "d1", "d2", "same", "same"), "names")
    assert_equal(rows[3].name_off, rows[4].name_off)
    assert_equal(rows[3].name_off, 4)
    assert_equal(_names_blob(bytes), "d1d2same")


def test_a_link_target_follows_its_name() raises:
    var bytes = _encode(_of(_link("l1", "t"), _link("l2", "t")))
    # Two links of one target each have their own copy of it.
    assert_equal(_names_blob(bytes), "l1tl2t")
    var rows = _rows(bytes)
    assert_equal(rows[1].kind, 2)
    assert_equal(rows[1].mode, 0)
    assert_equal(rows[1].name_off, 0)
    assert_equal(rows[1].a, 2)
    assert_equal(rows[1].b, 1)
    assert_equal(rows[2].name_off, 3)
    assert_equal(rows[2].a, 5)
    assert_equal(rows[2].b, 1)
    assert_true(rows[1].sha == TreeDigest())
    assert_equal(rows[1].x, 0)


def test_a_link_name_is_interned_like_any_other() raises:
    var bytes = _encode(_of(_link("a/n", "../far/away"), _file("b/n", 0)))
    var rows = _rows(bytes)
    _assert_texts(_names_of(rows), _texts("", "a", "b", "n", "n"), "names")
    assert_equal(rows[3].name_off, rows[4].name_off)
    var at = _u32_at(bytes, 16 + 8 * _NAMES) + Int(rows[3].a)
    assert_equal(_text(bytes, at, at + Int(rows[3].b)), "../far/away")


def test_keys_are_sorted_and_each_is_once() raises:
    var entries = List[ListEntry]()
    entries.append(_packed("a", "z", 0, 1))
    entries.append(_packed("b", "a", 0, 2))
    entries.append(_packed("c", "m", 0, 3))
    entries.append(_packed("d", "a", 9, 4))
    entries.append(_file("e", 0))
    var bytes = _encode(entries^)
    var list = TreeListV2.open(Span(bytes))
    _assert_texts(list.keys(), _texts("a", "m", "z"), "keys")
    # A file's key number is its place in that order; a file of size 0 has 0.
    var rows = _rows(bytes)
    assert_equal(_row(rows, "a").x, 2)
    assert_equal(_row(rows, "b").x, 0)
    assert_equal(_row(rows, "c").x, 1)
    assert_equal(_row(rows, "d").x, 0)
    assert_equal(_row(rows, "e").x, 0)


def test_ranges_are_sorted_by_key_then_offset_whatever_the_entry_order() raises:
    var entries = List[ListEntry]()
    entries.append(_packed("a", "b", 10, 10))
    entries.append(_packed("b", "a", 100_000_000, 5))
    entries.append(_packed("c", "a", 0, 10))
    entries.append(_packed("d", "b", 0, 10))
    _assert_texts(
        _ranges_of(entries^),
        _texts("a@0+10", "a@100000000+5", "b@0+20"),
        "ranges",
    )


def test_bytes_of_two_keys_are_two_ranges_even_when_they_touch() raises:
    var found = _ranges_of(_of(_packed("a", "a", 0, 10), _packed("b", "b", 10, 10)))
    _assert_texts(found, _texts("a@0+10", "b@10+10"), "ranges")


def test_adjacent_spans_of_a_pack_are_one_range() raises:
    var found = _ranges_of(_of(_packed("a", "k", 0, 10), _packed("b", "k", 10, 10)))
    _assert_texts(found, _texts("k@0+20"), "ranges")


def test_a_gap_of_65536_bytes_merges_with_the_gap_in_the_range() raises:
    var found = _ranges_of(
        _of(_packed("a", "k", 0, 10), _packed("b", "k", 10 + 65_536, 5))
    )
    _assert_texts(found, _texts("k@0+65551"), "ranges")


def test_a_gap_of_65537_bytes_is_two_ranges() raises:
    var found = _ranges_of(
        _of(_packed("a", "k", 0, 10), _packed("b", "k", 10 + 65_537, 5))
    )
    _assert_texts(found, _texts("k@0+10", "k@65547+5"), "ranges")


def test_spans_of_several_packs_are_ordered_by_key_offset_and_size() raises:
    # Pack k1 has spans 0+4, 0+6 and 10+2 out of order; pack k2 one span.
    var found = _ranges_of(
        _of(
            _packed("a", "k2", 0, 4),
            _packed("b", "k1", 10, 2),
            _packed("c", "k1", 0, 6),
            _packed("d", "k1", 0, 4),
        )
    )
    _assert_texts(found, _texts("k1@0+12", "k2@0+4"), "ranges")


def test_overlapping_spans_merge_to_the_furthest_end() raises:
    var found = _ranges_of(_of(_packed("a", "k", 0, 10), _packed("b", "k", 5, 10)))
    _assert_texts(found, _texts("k@0+15"), "ranges")


def test_a_span_within_another_leaves_the_range_as_it_was() raises:
    var found = _ranges_of(_of(_packed("a", "k", 0, 100), _packed("b", "k", 10, 5)))
    _assert_texts(found, _texts("k@0+100"), "ranges")


def test_a_merged_range_goes_on_merging_what_follows_it() raises:
    var found = _ranges_of(
        _of(
            _packed("a", "k", 0, 10),
            _packed("b", "k", 50_000, 10),
            _packed("c", "k", 110_000, 10),
        )
    )
    _assert_texts(found, _texts("k@0+110010"), "ranges")


def test_a_span_past_2_64_ends_at_the_most_instead_of_wrapping() raises:
    var found = _ranges_of(_of(_packed("a", "k", MAX_U64 - 1, 10)))
    _assert_texts(found, _texts("k@18446744073709551614+1"), "ranges")


def test_a_file_of_size_0_without_a_digest_has_the_digest_of_no_bytes() raises:
    var bytes = _encode(_of(_file("e", 0)))
    var row = _row(_rows(bytes), "e")
    assert_true(row.sha == _empty_digest())
    assert_equal(row.x, 0)
    assert_equal(row.a, 0)
    assert_equal(row.b, 0)
    assert_equal(_count(bytes, _RANGES), 0)


def test_a_file_of_size_0_with_a_digest_keeps_it() raises:
    var rows = _rows(_encode(_of(_file("f", 0, sha256=_sha7()))))
    assert_true(_row(rows, "f").sha == _sha7())


def test_a_directory_and_a_link_have_the_zero_digest_and_every_flags_byte_is_0() raises:
    var rows = _rows(
        _encode(
            _of(
                _file("e", 0),
                _file("f", 0, sha256=_sha7()),
                _dir("d", 0o755),
                _link("l", "e"),
            )
        )
    )
    assert_true(_row(rows, "d").sha == TreeDigest())
    assert_true(_row(rows, "l").sha == TreeDigest())
    assert_true(rows[0].sha == TreeDigest())
    for i in range(len(rows)):
        assert_equal(rows[i].flags, 0, "flags of entry " + String(i))


def test_a_file_of_size_0_with_a_source_is_written_with_no_range_and_no_span() raises:
    var bytes = _encode(_of(_file("e", 0, "k", 3)))
    var list = TreeListV2.open(Span(bytes))
    assert_equal(len(list.ranges()), 0)
    assert_equal(_count(bytes, _RANGES), 0)
    var sink = _Spans()
    var built = _build(bytes, sink)
    assert_equal(len(sink.spans), 0)
    assert_equal(len(built.files), 1)
    assert_equal(built.files[0].size, 0)
    assert_false(Bool(built.files[0].source))
    assert_true(built.files[0].sha256 == _empty_digest())


def test_a_file_of_size_above_0_without_a_digest_is_refused() raises:
    var e = _encode_refusal(_of(_file("a/b", 1, "k", 0)))
    assert_equal(String(e.refusal), String(TstreeRefusal.MISSING_SHA256))
    assert_equal(e.message, 'file "a/b" has no sha256')
    assert_equal(e.index, -1)


def test_a_name_of_255_bytes_is_written() raises:
    var name = _repeat("n", 255)
    var rows = _rows(_encode(_of(_file(name, 0))))
    assert_equal(rows[1].name, name)
    assert_equal(rows[1].name_off, 0)


def test_a_file_name_of_256_bytes_is_refused_with_its_path() raises:
    var name = _repeat("n", 256)
    _assert_name_too_long(_of(_file(name, 0)), name)


def test_a_directory_the_path_implies_with_a_name_of_256_bytes_is_refused() raises:
    var name = _repeat("n", 256)
    _assert_name_too_long(_of(_file(name + "/f", 0)), name)


def test_a_listed_directory_with_a_name_of_256_bytes_is_refused() raises:
    var name = _repeat("n", 256)
    _assert_name_too_long(_of(_dir(name, 0o755)), name)


def test_a_link_with_a_name_of_256_bytes_is_refused() raises:
    var name = _repeat("n", 256)
    _assert_name_too_long(_of(_link(name, "t")), name)


def test_a_link_target_longer_than_255_bytes_is_written() raises:
    var target = _repeat("t", 300)
    var bytes = _encode(_of(_link("l", target)))
    assert_equal(_names_blob(bytes), "l" + target)
    var row = _row(_rows(bytes), "l")
    assert_equal(row.a, 1)
    assert_equal(row.b, 300)


def _varied_tree() raises -> TreeList:
    var entries = List[ListEntry]()
    entries.append(_packed("bin/cc", "p1", 0, 100))
    entries.append(_packed("bin/ld", "p1", 100, 50))
    entries.append(_packed("lib/x/y/libz.so", "p2", 0, 70_000))
    entries.append(_link("bin/cc2", "cc"))
    entries.append(_dir("tmp", 0o1777))
    entries.append(_dir("lib/x/empty", 0o700))
    entries.append(_file("etc/e", 0))
    entries.append(_file("etc/dup1", 4, "p3", 9, _sha7()))
    entries.append(_file("etc/dup2", 4, "p3", 400_000, _sha7()))
    return TreeList(entries^)


def _accented_tree() raises -> TreeList:
    var entries = List[ListEntry]()
    entries.append(_dir("a", 0o750))
    entries.append(_packed("a/B", "k", 5, 5))
    entries.append(_packed("a/b", "k", 0, 5))
    entries.append(_packed("é/ü", "k", 20, 5))
    entries.append(_link("a/l", "../é"))
    return TreeList(entries^)


def test_the_empty_list_builds_the_tree_its_entries_make() raises:
    _assert_builds_like_the_entries(TreeList())


def test_a_list_of_one_empty_file_builds_the_tree_its_entries_make() raises:
    _assert_builds_like_the_entries(TreeList(_of(_file("only", 0))))


def test_nested_directories_links_and_shared_digests_build_the_tree_its_entries_make() raises:
    _assert_builds_like_the_entries(_varied_tree())


def test_names_that_are_not_ascii_build_the_tree_its_entries_make() raises:
    _assert_builds_like_the_entries(_accented_tree())


def test_files_sharing_a_digest_at_different_paths_give_one_span() raises:
    var bytes = encode_v2(_varied_tree())
    var sink = _Spans()
    _ = _build(bytes, sink)
    # Five files of size above 0, two of them of one digest.
    assert_equal(len(sink.spans), 4)


def test_the_span_of_a_digest_is_that_of_its_first_file_in_entry_order() raises:
    # etc/dup1 sorts before etc/dup2 whatever the order they were listed in.
    var bytes = _encode(
        _of(
            _file("etc/dup2", 4, "p3", 400_000, _sha7()),
            _file("etc/dup1", 4, "p3", 9, _sha7()),
        )
    )
    var sink = _Spans()
    _ = _build(bytes, sink)
    assert_equal(len(sink.spans), 1)
    assert_equal(sink.spans[0].offset, 9)
    assert_equal(sink.spans[0].size, 4)
    assert_equal(sink.spans[0].key, 0)
    var list = TreeListV2.open(Span(bytes))
    assert_equal(list.keys()[0], "p3")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

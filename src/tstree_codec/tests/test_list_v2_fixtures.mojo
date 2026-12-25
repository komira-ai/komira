# =============================================================================
# tstree_codec/tests/test_list_v2_fixtures.mojo — tierstore's version 2 tree
# list fixtures: the golden bytes, pinned field by field, and the tree they
# read as.
# =============================================================================
#
# The cases are those of `crates/tierstore/tests/stored_formats/tree_list_v2.rs`
# of komira-ai/tierstore. The fixtures are byte-for-byte copies;
# tests/fixtures/README.md names their origin and SHA-256. The entries are
# those of the version 1 fixture. Each test holds that:
#   * `encode_v2` of the five entries writes the golden's bytes, which hash to
#     the pinned digest and are named by `cas/l/<that digest>`;
#   * the header is the magic, major 1, minor 0, no flags and six sections at
#     the pinned offsets and counts, the object ending at 824;
#   * each of the nine entry records decodes, field by field, to a table
#     written here by hand, with a zero flags byte;
#   * the digests, key offsets, keys, names and ranges sections hold the
#     pinned bytes, and `ranges()`, `keys()`, `len()` and `is_empty()` read
#     them back;
#   * building the golden hands a sink one span per file of size above 0, in
#     the order of the entries;
#   * the golden builds the root and records the version 1 example builds,
#     with the same files once both are sorted by path;
#   * the newer fixture (minor version 3, a flag set in every entry record,
#     16 bytes after the last section) reads to the same root, records,
#     files, spans and ranges;
#   * the version 1 reader refuses the version 2 bytes (`NO_END` at line 2),
#     and the version 2 reader refuses the version 1 list and the tree
#     manifest (`BAD_MAGIC`);
#   * `is_tree_list_v2` is true for version 2 bytes and false for a version 1
#     list, an L2 list, a manifest and no bytes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import (
    BlobSource,
    BuiltFile,
    BuiltTree,
    TreeDigest,
    TreeLimits,
    build_tree,
)
from tstree_codec import (
    ListEntry,
    ListRange,
    ListSpan,
    SpanSink,
    TreeList,
    TreeListV2,
    TstreeError,
    TstreeRefusal,
    encode_v2,
    is_tree_list_v2,
    parse_tree_list,
    tree_list_key,
)


comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime NEWER_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2_newer.bin"
comptime V1_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime L2_PATH = "src/tstree_codec/tests/fixtures/tree_list_l2.bin"
comptime MANIFEST_PATH = "src/tstree_codec/tests/fixtures/tree_manifest_v1.json"

# The digest of the golden's bytes: a tree list is named by it.
comptime V2_DIGEST = (
    "fec08016bb468cc39dc5155cada5ebfe6806cdb10b5d0cb58b7df724f6ac72dc"
)


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _digest(digit: String) raises -> TreeDigest:
    """The digest of 64 copies of `digit`."""
    return TreeDigest.from_hex(_repeat(digit, 64))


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
    """The ASCII bytes `start` to `end` of `b`."""
    var out = String()
    for i in range(start, end):
        out += chr(Int(b[i]))
    return out^


def _digest_at(b: List[UInt8], at: Int) raises -> TreeDigest:
    return TreeDigest.from_bytes(Span(b)[at : at + 32]).value()


def _assert_same_bytes(
    got: List[UInt8], want: List[UInt8], what: String
) raises:
    """Every byte equal, naming the first offset that differs."""
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            Int(got[i]), Int(want[i]), what + ": byte at offset " + String(i)
        )


# --- the entries of the golden: those of the version 1 example ---------------


def _entries() raises -> List[ListEntry]:
    var out = List[ListEntry]()
    out.append(
        ListEntry.file(
            "bin/cc",
            UInt16(0o755),
            1_048_576,
            source=BlobSource("out/a1/0", 524_288),
            sha256=_digest("2"),
        )
    )
    out.append(ListEntry.file("include/empty.h", UInt16(0o644), 0))
    out.append(ListEntry.symlink("lib", "bin"))
    out.append(
        ListEntry.file(
            "share/doc.txt",
            UInt16(0o644),
            12,
            source=BlobSource("cas/l/" + _repeat("3", 64), 0),
            sha256=_digest("4"),
        )
    )
    out.append(ListEntry.dir("tmp", UInt16(0o1777)))
    return out^


# --- the entry records, decoded by the offsets of the reference --------------


@fieldwise_init
struct _Rec(Copyable, Movable):
    var parent: Int
    var name: String
    var x: Int
    var kind: Int
    var mode: Int
    var name_len: Int
    var a: UInt64
    var b: UInt64


def _rec(
    parent: Int, name: String, x: Int, kind: Int, mode: Int, a: UInt64, b: UInt64
) -> _Rec:
    return _Rec(parent, name, x, kind, mode, name.byte_length(), a, b)


def _expected_records() -> List[_Rec]:
    """The nine entry records of the golden, breadth first: the root, its
    children (`bin`, `include`, `lib`, `share`, `tmp`), then the children of
    `bin`, `include` and `share`. A directory's `x` is its first child and `a`
    its number of children; a file's `x` is its key (0 is the object of
    `share/doc.txt`, 1 `out/a1/0`), `a` its offset and `b` its size; a link's
    `x` is unused, `a` is the offset of its target in the names and `b` its
    length."""
    var out = List[_Rec]()
    out.append(_rec(0, "", 1, 1, 0o755, 5, 0))
    out.append(_rec(0, "bin", 6, 1, 0o755, 1, 0))
    out.append(_rec(0, "include", 7, 1, 0o755, 1, 0))
    out.append(_rec(0, "lib", 0, 2, 0, 13, 3))
    out.append(_rec(0, "share", 8, 1, 0o755, 1, 0))
    out.append(_rec(0, "tmp", 9, 1, 0o1777, 0, 0))
    out.append(_rec(1, "cc", 1, 0, 0o755, 524_288, 1_048_576))
    out.append(_rec(2, "empty.h", 0, 0, 0o644, 0, 0))
    out.append(_rec(4, "doc.txt", 0, 0, 0o644, 0, 12))
    return out^


def _record_count(b: List[UInt8]) -> Int:
    return _u32_at(b, 20)


def _records_of(b: List[UInt8]) -> List[_Rec]:
    """The entry records of `b`: the entries section's offset and count come
    from the header, each name from the names section."""
    var at = _u32_at(b, 16)
    var count = _u32_at(b, 20)
    var names_at = _u32_at(b, 16 + 8 * 4)
    var out = List[_Rec]()
    for i in range(count):
        var r = at + 32 * i
        var name_off = _u32_at(b, r + 4)
        var name_len = Int(b[r + 14])
        var kind_mode = _u16_at(b, r + 12)
        out.append(
            _Rec(
                _u32_at(b, r),
                _text(b, names_at + name_off, names_at + name_off + name_len),
                _u32_at(b, r + 8),
                kind_mode >> 12,
                kind_mode & 0o7777,
                name_len,
                _u64_at(b, r + 16),
                _u64_at(b, r + 24),
            )
        )
    return out^


# --- building the golden -----------------------------------------------------


struct _Spans(Movable, SpanSink):
    """A sink that keeps the spans it is handed."""

    var spans: List[ListSpan]

    def __init__(out self):
        self.spans = List[ListSpan]()

    def span(mut self, span: ListSpan):
        self.spans.append(span)


def _build(b: List[UInt8], mut sink: _Spans) raises -> BuiltTree:
    var list = TreeListV2.open(Span(b))
    return list.build(TreeLimits(), sink)


def _expected_spans() raises -> List[ListSpan]:
    """The spans the golden's walk hands out: each file of size above 0, in
    the order of the entries."""
    var out = List[ListSpan]()
    out.append(ListSpan(1, 524_288, 1_048_576, _digest("2")))
    out.append(ListSpan(0, 0, 12, _digest("4")))
    return out^


def _assert_spans(got: List[ListSpan], want: List[ListSpan]) raises:
    assert_equal(len(got), len(want), "span count")
    for i in range(len(want)):
        assert_true(got[i] == want[i], "span " + String(i))


def _sorted_by_path(files: List[BuiltFile]) -> List[BuiltFile]:
    var out = List[BuiltFile]()
    for i in range(len(files)):
        out.append(files[i].copy())
        var j = len(out) - 1
        while j > 0 and out[j].path < out[j - 1].path:
            var held = out[j].copy()
            out[j] = out[j - 1].copy()
            out[j - 1] = held^
            j -= 1
    return out^


def _assert_same_files(got: List[BuiltFile], want: List[BuiltFile]) raises:
    assert_equal(len(got), len(want), "file count")
    for i in range(len(want)):
        assert_true(got[i] == want[i], "file " + String(i) + ": " + want[i].path)


def _assert_same_tree(got: BuiltTree, want: BuiltTree) raises:
    """The same root, the same records in the same order, the same files in
    the same order."""
    assert_equal(got.root.hex(), want.root.hex(), "root")
    assert_equal(len(got.records), len(want.records), "record count")
    for i in range(len(want.records)):
        assert_equal(
            got.records[i].digest.hex(),
            want.records[i].digest.hex(),
            "digest of record " + String(i),
        )
        assert_true(
            got.records[i].record == want.records[i].record,
            "record " + String(i),
        )
    _assert_same_files(got.files, want.files)


def _tree_of_version_1() raises -> BuiltTree:
    """What `build_tree` makes of the version 1 example's entries."""
    var v1 = _read(V1_PATH)
    var list = parse_tree_list(Span(v1), TreeDigest.of(Span(v1)))
    return build_tree(None, list.into_entries(), TreeLimits())


def _assert_ranges_of_the_golden(list: TreeListV2[_]) raises:
    var ranges = list.ranges()
    assert_equal(len(ranges), 2)
    assert_true(ranges[0] == ListRange(0, 0, 12))
    assert_true(ranges[1] == ListRange(1, 524_288, 1_048_576))


# --- refusals ----------------------------------------------------------------


def _opens_to(b: List[UInt8]) raises -> TstreeError:
    """The error opening `b` as a version 2 list raises; fails when it opens."""
    try:
        var list = TreeListV2.open(Span(b))
        _ = list.len()
    except e:
        return e.copy()
    raise Error("test: the bytes opened as a version 2 list")


def _parsed_to(b: List[UInt8]) raises -> TstreeError:
    """The error the version 1 reader raises on `b`; fails when it reads."""
    try:
        _ = parse_tree_list(Span(b), TreeDigest.of(Span(b)))
    except e:
        return e.copy()
    raise Error("test: the bytes read as a version 1 list")


def _assert_refused(
    e: TstreeError, refusal: TstreeRefusal, message: String, index: Int
) raises:
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(e.message, message)
    assert_equal(e.index, index)


# --- the tests ---------------------------------------------------------------


def test_the_version_2_example_is_named_by_its_digest() raises:
    var v2 = _read(V2_PATH)
    assert_equal(len(v2), 824)
    assert_equal(TreeDigest.of(Span(v2)).hex(), V2_DIGEST)
    assert_equal(tree_list_key(Span(v2)), "cas/l/" + V2_DIGEST)


def test_the_five_entries_encode_to_the_example_byte_for_byte() raises:
    var v2 = _read(V2_PATH)
    var bytes = encode_v2(TreeList(_entries()))
    _assert_same_bytes(bytes, v2, "encode_v2")
    assert_equal(TreeDigest.of(Span(bytes)).hex(), V2_DIGEST)


def test_the_header_of_the_example_is_pinned_field_by_field() raises:
    var v2 = _read(V2_PATH)
    assert_equal(_text(v2, 0, 6), "TSTREE")
    assert_equal(Int(v2[6]), 0)
    assert_equal(Int(v2[7]), 0)
    assert_equal(_u16_at(v2, 8), 1)
    assert_equal(_u16_at(v2, 10), 0)
    assert_equal(_u32_at(v2, 12), 0)
    var offsets: List[Int] = [64, 352, 640, 656, 736, 776]
    var counts: List[Int] = [9, 9, 2, 78, 40, 2]
    for i in range(6):
        assert_equal(_u32_at(v2, 16 + 8 * i), offsets[i], "offset " + String(i))
        assert_equal(_u32_at(v2, 20 + 8 * i), counts[i], "count " + String(i))
    assert_equal(len(v2), 776 + 2 * 24)


def test_the_entry_records_of_the_example_are_pinned_field_by_field() raises:
    var v2 = _read(V2_PATH)
    var want = _expected_records()
    var got = _records_of(v2)
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        var what = "record " + String(i) + " (" + want[i].name + "): "
        assert_equal(got[i].parent, want[i].parent, what + "parent")
        assert_equal(got[i].name, want[i].name, what + "name")
        assert_equal(got[i].x, want[i].x, what + "x")
        assert_equal(got[i].kind, want[i].kind, what + "kind")
        assert_equal(got[i].mode, want[i].mode, what + "mode")
        assert_equal(got[i].name_len, want[i].name_len, what + "name length")
        assert_equal(got[i].a, want[i].a, what + "a")
        assert_equal(got[i].b, want[i].b, what + "b")


def test_the_flags_byte_of_every_record_of_the_example_is_zero() raises:
    var v2 = _read(V2_PATH)
    for i in range(9):
        assert_equal(Int(v2[64 + 32 * i + 15]), 0, "flags of record " + String(i))


def test_the_digests_of_the_example_are_zero_for_directories_and_links() raises:
    var v2 = _read(V2_PATH)
    var empty = TreeDigest.of("".as_bytes())
    for i in range(9):
        var want = TreeDigest()
        if i == 6:
            want = _digest("2")
        elif i == 7:
            want = empty
        elif i == 8:
            want = _digest("4")
        assert_true(_digest_at(v2, 352 + 32 * i) == want, "digest of entry " + String(i))


def test_the_keys_and_names_of_the_example_are_pinned() raises:
    var v2 = _read(V2_PATH)
    assert_equal(_u32_at(v2, 640), 0)
    assert_equal(_u32_at(v2, 644), 70)
    assert_equal(_u32_at(v2, 648), 78)
    assert_equal(_text(v2, 656, 734), "cas/l/" + _repeat("3", 64) + "out/a1/0")
    # The names: each once, the link's target after the link's name.
    assert_equal(
        _text(v2, 736, 776), "binincludelibbinsharetmpccempty.hdoc.txt"
    )


def test_the_ranges_section_of_the_example_is_pinned() raises:
    var v2 = _read(V2_PATH)
    # Each range: key u32, four zero bytes, offset u64, length u64.
    assert_equal(_u32_at(v2, 776), 0)
    assert_equal(_u32_at(v2, 780), 0)
    assert_equal(_u64_at(v2, 784), 0)
    assert_equal(_u64_at(v2, 792), 12)
    assert_equal(_u32_at(v2, 800), 1)
    assert_equal(_u32_at(v2, 804), 0)
    assert_equal(_u64_at(v2, 808), 524_288)
    assert_equal(_u64_at(v2, 816), 1_048_576)


def test_the_example_opens_to_its_ranges_keys_and_nine_entries() raises:
    var v2 = _read(V2_PATH)
    var list = TreeListV2.open(Span(v2))
    _assert_ranges_of_the_golden(list)
    var keys = list.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "cas/l/" + _repeat("3", 64))
    assert_equal(keys[1], "out/a1/0")
    assert_equal(list.len(), 9)
    assert_false(list.is_empty())


def test_building_the_example_hands_out_one_span_per_file_of_size_above_0() raises:
    var v2 = _read(V2_PATH)
    var sink = _Spans()
    _ = _build(v2, sink)
    _assert_spans(sink.spans, _expected_spans())


def test_the_version_2_example_makes_the_tree_the_version_1_example_makes() raises:
    var v2 = _read(V2_PATH)
    var sink = _Spans()
    var built = _build(v2, sink)
    var from_v1 = _tree_of_version_1()
    assert_equal(built.root.hex(), from_v1.root.hex())
    assert_equal(len(built.records), len(from_v1.records))
    for i in range(len(from_v1.records)):
        assert_equal(
            built.records[i].digest.hex(), from_v1.records[i].digest.hex()
        )
        assert_true(built.records[i].record == from_v1.records[i].record)
    # Version 2 lists the files in the order of its entries, version 1
    # sorted by path.
    _assert_same_files(_sorted_by_path(built.files), from_v1.files)


def test_a_newer_list_reads_to_the_tree_of_the_example() raises:
    var v2 = _read(V2_PATH)
    var newer = _read(NEWER_PATH)
    assert_equal(len(newer), len(v2) + 16)
    assert_equal(_u16_at(newer, 10), 3)
    for i in range(9):
        assert_true(
            newer[64 + 32 * i + 15] != 0, "flags of record " + String(i)
        )
    assert_true(TreeDigest.of(Span(newer)) != TreeDigest.of(Span(v2)))
    assert_equal(_record_count(newer), 9)

    var golden_sink = _Spans()
    var newer_sink = _Spans()
    var golden = _build(v2, golden_sink)
    var built = _build(newer, newer_sink)
    _assert_same_tree(built, golden)
    _assert_spans(newer_sink.spans, golden_sink.spans)
    _assert_spans(newer_sink.spans, _expected_spans())
    _assert_ranges_of_the_golden(TreeListV2.open(Span(newer)))


def test_a_newer_list_has_the_records_of_the_example_but_for_the_flags() raises:
    var v2 = _read(V2_PATH)
    var newer = _read(NEWER_PATH)
    var want = _records_of(v2)
    var got = _records_of(newer)
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i].name, want[i].name)
        assert_equal(got[i].parent, want[i].parent)
        assert_equal(got[i].x, want[i].x)
        assert_equal(got[i].kind, want[i].kind)
        assert_equal(got[i].mode, want[i].mode)
        assert_equal(got[i].a, want[i].a)
        assert_equal(got[i].b, want[i].b)


def test_the_version_1_reader_refuses_the_version_2_bytes_at_line_2() raises:
    # One byte of the records is a newline, and the line it ends has no end.
    var v2 = _read(V2_PATH)
    _assert_refused(
        _parsed_to(v2),
        TstreeRefusal.NO_END,
        "tree list line 2: no newline at the end",
        2,
    )


def test_the_version_2_reader_refuses_the_version_1_list() raises:
    var v1 = _read(V1_PATH)
    _assert_refused(
        _opens_to(v1),
        TstreeRefusal.BAD_MAGIC,
        "not a version 2 tree list: bad magic",
        -1,
    )


def test_the_version_2_reader_refuses_the_tree_manifest() raises:
    var manifest = _read(MANIFEST_PATH)
    _assert_refused(
        _opens_to(manifest),
        TstreeRefusal.BAD_MAGIC,
        "not a version 2 tree list: bad magic",
        -1,
    )


def test_is_tree_list_v2_is_true_for_version_2_bytes_only() raises:
    var v2 = _read(V2_PATH)
    var newer = _read(NEWER_PATH)
    var v1 = _read(V1_PATH)
    var l2 = _read(L2_PATH)
    var manifest = _read(MANIFEST_PATH)
    var none = List[UInt8]()
    assert_true(is_tree_list_v2(Span(v2)))
    assert_true(is_tree_list_v2(Span(newer)))
    assert_false(is_tree_list_v2(Span(v1)))
    assert_false(is_tree_list_v2(Span(l2)))
    assert_false(is_tree_list_v2(Span(manifest)))
    assert_false(is_tree_list_v2(Span(none)))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

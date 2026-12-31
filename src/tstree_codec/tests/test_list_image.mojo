# =============================================================================
# tstree_codec/tests/test_list_image.mojo — a version 2 tree list read in
# place: the counts, the entries, the lookups and the listings of ListImage.
# =============================================================================
#
# The cases are tierstore's own tests of its in-place reader
# (`crates/tierstore/src/tree_image_list_tests.rs` and `tree_image_tests.rs`
# of komira-ai/tierstore), on the heap only, over the version 2 fixture
# (tests/fixtures/README.md names its origin): the entries 0 root, 1 bin,
# 2 include, 3 lib, 4 share, 5 tmp, 6 bin/cc, 7 include/empty.h and
# 8 share/doc.txt. Each test holds that:
#   * the image counts 9 entries, 3 files and 1048588 file bytes, and lists
#     its two keys in order; file bytes past 2^64 - 1 are counted as it;
#   * the sink gets one span per file of size > 0 in entry order, and two
#     files of one digest give two spans (not deduplicated, unlike build);
#   * entry(i) of each of the nine entries holds its fields: parent, name,
#     kind, mode, children, size, digest, source and target;
#   * mode(i) is the stored mode, 0o777 for a link, none past the end, and
#     is_dir, name_of, entry and children answer for an index past the end
#     or the largest one as for nothing, the children never past len();
#   * the children of a file or a link are the empty range;
#   * child() finds each name of a directory and no name that is absent,
#     before the first, after the last, a prefix, or below a file;
#   * children_after() begins at the first child whose name sorts after the
#     name given, and is empty after the last;
#   * find() leads "" to the root and a path to its entry, refuses a name
#     below a file or a link NOT_A_DIRECTORY and a missing name NOT_FOUND,
#     each with its whole message; find_entry() gives the entry;
#   * the image refuses what TreeListV2 refuses (a version 1 list is
#     BAD_MAGIC, a directory that claims more children than there are
#     entries is CHILDREN), and what the walk refuses under limits, each
#     limit accepted at its edge and refused one past it;
#   * the later writer's list reads to the same tree;
#   * in a list of 300 files in three directories each name is found by
#     binary search, and pages of children_after() go through every child in
#     order.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import BlobSource, TreeDigest, TreeLimits
from tstree_codec import (
    ImageKind,
    ImageRange,
    ListEntry,
    ListImage,
    ListSpan,
    SpanSink,
    TreeList,
    TstreeError,
    encode_v2,
)


comptime V2_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime NEWER_PATH = "src/tstree_codec/tests/fixtures/tree_list_v2_newer.bin"
comptime V1_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime EMPTY_SHA = (
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)
comptime NONE_INDEX = -1


struct _Sink(SpanSink, Movable):
    """Keeps the spans the walk hands out, in order."""

    var spans: List[ListSpan]

    def __init__(out self):
        self.spans = List[ListSpan]()

    def span(mut self, span: ListSpan):
        self.spans.append(span)


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _rep(ch: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += ch
    return out^


def _digest(ch: String) raises -> TreeDigest:
    return TreeDigest.from_hex(_rep(ch, 64))


def _r(start: Int, end: Int) -> ImageRange:
    return ImageRange(UInt32(start), UInt32(end))


def _u32(bytes: List[UInt8], at: Int) -> Int:
    var v = 0
    for i in range(4):
        v |= Int(bytes[at + i]) << (8 * i)
    return v


def _put_u64(mut bytes: List[UInt8], at: Int, value: UInt64):
    for i in range(8):
        bytes[at + i] = UInt8((value >> UInt64(8 * i)) & 0xFF)


def _open_error(bytes: List[UInt8], limits: TreeLimits) raises -> TstreeError:
    """The error opening the image raises; fails when it opens."""
    var sink = _Sink()
    try:
        var image = ListImage.open(Span(bytes), limits, sink)
        _ = image.len()
    except e:
        return e.copy()
    raise Error("test: the list opened")


def _assert_open_refused(
    bytes: List[UInt8],
    limits: TreeLimits,
    refusal: String,
    message: String,
    index: Int,
) raises:
    var e = _open_error(bytes, limits)
    assert_equal(String(e.refusal), refusal, message)
    assert_equal(e.message, message)
    assert_equal(e.index, index)


def _find_error[
    o: ImmOrigin
](image: ListImage[o], path: String) raises -> TstreeError:
    try:
        _ = image.find(path)
    except e:
        return e.copy()
    raise Error("test: the path was found: " + path)


def _find_entry_error[
    o: ImmOrigin
](image: ListImage[o], path: String) raises -> TstreeError:
    try:
        _ = image.find_entry(path)
    except e:
        return e.copy()
    raise Error("test: find_entry found: " + path)


def _assert_not_found[o: ImmOrigin](image: ListImage[o], path: String) raises:
    var e = _find_error(image, path)
    assert_equal(String(e.refusal), "NOT_FOUND")
    assert_equal(e.message, '"' + path + '": no such entry')
    assert_equal(e.index, NONE_INDEX)
    var by_entry = _find_entry_error(image, path)
    assert_equal(by_entry.message, e.message)


def _assert_not_a_directory[
    o: ImmOrigin
](image: ListImage[o], path: String) raises:
    var e = _find_error(image, path)
    assert_equal(String(e.refusal), "NOT_A_DIRECTORY")
    assert_equal(e.message, '"' + path + '": a name below a file or a link')
    assert_equal(e.index, NONE_INDEX)


def _file_entry(
    path: String, size: UInt64, offset: UInt64, sha: TreeDigest
) raises -> ListEntry:
    return ListEntry.file(
        path, UInt16(0o644), size, BlobSource(String("k"), offset), sha
    )


def _encode(var entries: List[ListEntry]) raises -> List[UInt8]:
    return encode_v2(TreeList(entries^))


def _pad3(i: Int) -> String:
    var s = String(i)
    while s.byte_length() < 3:
        s = "0" + s.copy()
    return s^


def _large() raises -> List[UInt8]:
    """300 files, 100 in each of the directories d0, d1 and d2."""
    var entries = List[ListEntry]()
    for d in range(3):
        for f in range(100):
            var at = d * 100 + f
            var sha = TreeDigest.of(String(at).as_bytes())
            entries.append(
                _file_entry(
                    "d" + String(d) + "/f" + _pad3(f),
                    UInt64(1 + at % 7),
                    UInt64(at),
                    sha,
                )
            )
    return _encode(entries^)


def test_counts_and_keys_are_those_of_the_list() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.len(), 9)
    assert_equal(image.files(), UInt64(3))
    assert_equal(image.file_bytes(), UInt64(1048588))
    var keys = image.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "cas/l/" + _rep("3", 64))
    assert_equal(keys[1], "out/a1/0")


def test_file_bytes_past_2_to_the_64_minus_1_stop_at_it() raises:
    # Two files of 2^63 bytes each: the total is cut to 2^64 - 1.
    var half = UInt64(1) << 63
    var entries = List[ListEntry]()
    entries.append(_file_entry("a", half, 0, TreeDigest.of("a".as_bytes())))
    entries.append(_file_entry("b", half, 0, TreeDigest.of("b".as_bytes())))
    var bytes = _encode(entries^)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.files(), UInt64(2))
    assert_equal(image.file_bytes(), UInt64.MAX)


def test_sink_gets_one_span_per_file_of_bytes_in_entry_order() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.len(), 9)
    assert_equal(len(sink.spans), 2)
    assert_equal(
        sink.spans[0],
        ListSpan(UInt32(1), UInt64(524288), UInt64(1048576), _digest("2")),
    )
    assert_equal(
        sink.spans[1],
        ListSpan(UInt32(0), UInt64(0), UInt64(12), _digest("4")),
    )


def test_two_files_of_one_digest_hand_the_sink_both_spans() raises:
    var same = _digest("7")
    var entries = List[ListEntry]()
    entries.append(_file_entry("a", UInt64(5), UInt64(0), same))
    entries.append(_file_entry("b", UInt64(5), UInt64(100), same))
    var bytes = _encode(entries^)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.files(), UInt64(2))
    assert_equal(len(sink.spans), 2)
    assert_equal(
        sink.spans[0], ListSpan(UInt32(0), UInt64(0), UInt64(5), same)
    )
    assert_equal(
        sink.spans[1], ListSpan(UInt32(0), UInt64(100), UInt64(5), same)
    )


def test_root_entry_has_no_parent_and_no_name_and_its_children() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var e = image.entry(UInt32(0)).value().copy()
    assert_equal(e.index, UInt32(0))
    assert_false(Bool(e.parent))
    assert_equal(e.name, "")
    assert_true(e.kind == ImageKind.DIR)
    assert_equal(e.mode, UInt16(0o755))
    assert_equal(e.first, UInt32(1))
    assert_equal(e.end, UInt32(6))


def test_directory_entries_hold_mode_parent_and_children() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var bin = image.entry(UInt32(1)).value().copy()
    assert_equal(bin.index, UInt32(1))
    assert_equal(bin.parent.value(), UInt32(0))
    assert_equal(bin.name, "bin")
    assert_true(bin.kind == ImageKind.DIR)
    assert_equal(bin.mode, UInt16(0o755))
    assert_equal(bin.first, UInt32(6))
    assert_equal(bin.end, UInt32(7))
    var share = image.entry(UInt32(4)).value().copy()
    assert_equal(share.name, "share")
    assert_equal(share.first, UInt32(8))
    assert_equal(share.end, UInt32(9))


def test_symlink_entry_has_mode_0777_and_its_target() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var lib = image.entry(UInt32(3)).value().copy()
    assert_equal(lib.index, UInt32(3))
    assert_equal(lib.parent.value(), UInt32(0))
    assert_equal(lib.name, "lib")
    assert_true(lib.kind == ImageKind.SYMLINK)
    assert_equal(lib.mode, UInt16(0o777))
    assert_equal(lib.target, "bin")
    assert_equal(lib.first, UInt32(0))
    assert_equal(lib.end, UInt32(0))


def test_file_entry_has_size_digest_and_source() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var cc = image.entry(UInt32(6)).value().copy()
    assert_equal(cc.index, UInt32(6))
    assert_equal(cc.parent.value(), UInt32(1))
    assert_equal(cc.name, "cc")
    assert_true(cc.kind == ImageKind.FILE)
    assert_equal(cc.mode, UInt16(0o755))
    assert_equal(cc.size, UInt64(1048576))
    assert_true(cc.sha256 == _digest("2"))
    assert_true(cc.source.value() == BlobSource(String("out/a1/0"), 524288))
    assert_equal(cc.first, UInt32(0))
    assert_equal(cc.end, UInt32(0))
    var doc = image.entry(UInt32(8)).value().copy()
    assert_equal(doc.parent.value(), UInt32(4))
    assert_equal(doc.name, "doc.txt")
    assert_equal(doc.mode, UInt16(0o644))
    assert_equal(doc.size, UInt64(12))
    assert_true(doc.sha256 == _digest("4"))
    assert_true(
        doc.source.value() == BlobSource("cas/l/" + _rep("3", 64), UInt64(0))
    )


def test_empty_file_entry_has_no_source_and_the_digest_of_no_bytes() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var e = image.entry(UInt32(7)).value().copy()
    assert_equal(e.parent.value(), UInt32(2))
    assert_equal(e.name, "empty.h")
    assert_true(e.kind == ImageKind.FILE)
    assert_equal(e.mode, UInt16(0o644))
    assert_equal(e.size, UInt64(0))
    assert_false(Bool(e.source))
    assert_true(e.sha256 == TreeDigest.from_hex(EMPTY_SHA))


def test_directory_with_a_special_mode_has_no_children() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var tmp = image.find_entry("tmp")
    assert_equal(tmp.index, UInt32(5))
    assert_true(tmp.kind == ImageKind.DIR)
    assert_equal(tmp.mode, UInt16(0o1777))
    assert_equal(tmp.first, tmp.end)
    var kids = image.children(UInt32(5))
    assert_equal(kids.start, kids.end)


def test_entry_past_the_last_is_none() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_false(Bool(image.entry(UInt32(9))))
    assert_false(Bool(image.entry(UInt32(10))))
    assert_false(Bool(image.entry(UInt32.MAX)))
    assert_true(Bool(image.entry(UInt32(8))))


def test_mode_of_each_entry_is_its_stored_mode_and_links_are_0777() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var modes = List[Int]()
    modes.append(0o755)  # root
    modes.append(0o755)  # bin
    modes.append(0o755)  # include
    modes.append(0o777)  # lib, a link
    modes.append(0o755)  # share
    modes.append(0o1777)  # tmp
    modes.append(0o755)  # bin/cc
    modes.append(0o644)  # include/empty.h
    modes.append(0o644)  # share/doc.txt
    for i in range(9):
        assert_equal(image.mode(UInt32(i)).value(), UInt16(modes[i]), String(i))
    assert_false(Bool(image.mode(UInt32(9))))
    assert_false(Bool(image.mode(UInt32.MAX)))


def test_is_dir_and_name_of_answer_for_each_entry() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var names = List[String]()
    names.append("")
    names.append("bin")
    names.append("include")
    names.append("lib")
    names.append("share")
    names.append("tmp")
    names.append("cc")
    names.append("empty.h")
    names.append("doc.txt")
    for i in range(9):
        assert_equal(image.name_of(UInt32(i)), names[i])
        assert_equal(image.is_dir(UInt32(i)), i <= 2 or i == 4 or i == 5, String(i))


def test_index_past_the_end_answers_as_for_nothing() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.name_of(UInt32(9)), "")
    assert_equal(image.name_of(UInt32.MAX), "")
    assert_false(image.is_dir(UInt32(9)))
    assert_false(image.is_dir(UInt32.MAX))
    assert_equal(image.children(UInt32(9)), _r(0, 0))
    assert_equal(image.children(UInt32.MAX), _r(0, 0))
    assert_equal(image.children_after(UInt32(9), "a"), _r(0, 0))
    assert_false(Bool(image.child(UInt32(9), "bin")))
    assert_false(Bool(image.child(UInt32.MAX, "bin")))


def test_children_of_a_directory_are_its_range_and_never_past_len() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.children(UInt32(0)), _r(1, 6))
    assert_equal(image.children(UInt32(1)), _r(6, 7))
    assert_equal(image.children(UInt32(2)), _r(7, 8))
    assert_equal(image.children(UInt32(4)), _r(8, 9))
    for i in range(12):
        var r = image.children(UInt32(i))
        assert_true(r.start <= r.end, String(i))
        assert_true(Int(r.end) <= image.len(), String(i))


def test_children_of_a_file_or_a_link_are_the_empty_range() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.children(UInt32(3)), _r(0, 0))
    assert_equal(image.children(UInt32(6)), _r(0, 0))
    assert_equal(image.children(UInt32(7)), _r(0, 0))
    assert_equal(image.children(UInt32(8)), _r(0, 0))


def test_child_finds_every_root_child_by_name() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.child(UInt32(0), "bin").value(), UInt32(1))
    assert_equal(image.child(UInt32(0), "include").value(), UInt32(2))
    assert_equal(image.child(UInt32(0), "lib").value(), UInt32(3))
    assert_equal(image.child(UInt32(0), "share").value(), UInt32(4))
    assert_equal(image.child(UInt32(0), "tmp").value(), UInt32(5))
    assert_equal(image.child(UInt32(1), "cc").value(), UInt32(6))
    assert_equal(image.child(UInt32(2), "empty.h").value(), UInt32(7))
    assert_equal(image.child(UInt32(4), "doc.txt").value(), UInt32(8))


def test_child_is_none_for_an_absent_name_a_prefix_or_a_non_directory() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    # "a" sorts before the first child, "zzz" after the last, "c" between.
    var absent = List[String]()
    absent.append("a")
    absent.append("c")
    absent.append("zzz")
    absent.append("")
    absent.append("b")
    absent.append("bins")
    absent.append("bin/cc")
    absent.append("nope")
    for i in range(len(absent)):
        assert_false(Bool(image.child(UInt32(0), absent[i])), absent[i])
    assert_false(Bool(image.child(UInt32(1), "bin")))
    assert_false(Bool(image.child(UInt32(6), "cc")))
    assert_false(Bool(image.child(UInt32(3), "bin")))


def test_children_after_a_name_begin_at_the_next_name() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.children_after(UInt32(0), ""), _r(1, 6))
    assert_equal(image.children_after(UInt32(0), "a"), _r(1, 6))
    assert_equal(image.children_after(UInt32(0), "bin"), _r(2, 6))
    assert_equal(image.children_after(UInt32(0), "c"), _r(2, 6))
    assert_equal(image.children_after(UInt32(0), "include"), _r(3, 6))
    assert_equal(image.children_after(UInt32(0), "lib"), _r(4, 6))
    assert_equal(image.children_after(UInt32(0), "share"), _r(5, 6))
    assert_equal(image.children_after(UInt32(0), "tmp"), _r(6, 6))
    assert_equal(image.children_after(UInt32(0), "zzz"), _r(6, 6))
    assert_equal(image.children_after(UInt32(1), ""), _r(6, 7))
    assert_equal(image.children_after(UInt32(1), "cc"), _r(7, 7))


def test_children_after_of_a_file_or_a_link_is_the_empty_range() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.children_after(UInt32(6), "a"), _r(0, 0))
    assert_equal(image.children_after(UInt32(3), ""), _r(0, 0))


def test_find_leads_a_path_to_its_entry() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.find(""), UInt32(0))
    assert_equal(image.find("bin"), UInt32(1))
    assert_equal(image.find("lib"), UInt32(3))
    assert_equal(image.find("bin/cc"), UInt32(6))
    assert_equal(image.find("include/empty.h"), UInt32(7))
    assert_equal(image.find("share/doc.txt"), UInt32(8))
    assert_true(image.find_entry("share/doc.txt") == image.entry(UInt32(8)).value())
    assert_true(image.find_entry("") == image.entry(UInt32(0)).value())


def test_find_refuses_a_name_below_a_file_or_a_link() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    _assert_not_a_directory(image, "lib/x")
    _assert_not_a_directory(image, "bin/cc/x")
    _assert_not_a_directory(image, "include/empty.h/y/z")
    _assert_not_a_directory(image, "lib/bin")


def test_find_refuses_a_missing_name() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    _assert_not_found(image, "nope")
    _assert_not_found(image, "bin/nope")
    _assert_not_found(image, "nope/x")
    _assert_not_found(image, "bin/c")


def test_the_later_writers_list_reads_to_the_same_tree() raises:
    var bytes = _read(V2_PATH)
    var newer = _read(NEWER_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    var newer_sink = _Sink()
    var other = ListImage.open(Span(newer), TreeLimits(), newer_sink)
    assert_equal(other.len(), image.len())
    assert_equal(other.files(), image.files())
    assert_equal(other.file_bytes(), image.file_bytes())
    for i in range(9):
        assert_true(other.entry(UInt32(i)).value() == image.entry(UInt32(i)).value())
    assert_equal(len(newer_sink.spans), 2)
    assert_equal(newer_sink.spans[0], sink.spans[0])
    assert_equal(newer_sink.spans[1], sink.spans[1])


def test_a_version_1_list_is_refused_bad_magic() raises:
    var v1 = _read(V1_PATH)
    _assert_open_refused(
        v1,
        TreeLimits(),
        "BAD_MAGIC",
        "not a version 2 tree list: bad magic",
        NONE_INDEX,
    )


def test_a_directory_claiming_more_children_than_entries_is_refused() raises:
    var bytes = _read(V2_PATH)
    # The root record's child count (u64 at 16 in its record) is set to 100.
    _put_u64(bytes, _u32(bytes, 16) + 16, UInt64(100))
    _assert_open_refused(
        bytes,
        TreeLimits(),
        "CHILDREN",
        "tree list entry 0: children not where the breadth-first order puts them",
        0,
    )


def test_depth_limit_holds_at_its_edge() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(max_depth=2), sink)
    assert_equal(image.len(), 9)
    _assert_open_refused(
        bytes,
        TreeLimits(max_depth=1),
        "TOO_DEEP",
        'the tree is refused: tree too deep at "bin/cc"',
        NONE_INDEX,
    )


def test_entry_limit_holds_at_its_edge() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(max_entries=UInt64(8)), sink)
    assert_equal(image.len(), 9)
    _assert_open_refused(
        bytes,
        TreeLimits(max_entries=UInt64(7)),
        "TOO_MANY_ENTRIES",
        "the tree is refused: tree too large: more than 7 entries",
        NONE_INDEX,
    )


def test_directory_limit_holds_at_its_edge() raises:
    var bytes = _read(V2_PATH)
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(max_dir_entries=5), sink)
    assert_equal(image.len(), 9)
    _assert_open_refused(
        bytes,
        TreeLimits(max_dir_entries=4),
        "DIRECTORY_TOO_LARGE",
        'the tree is refused: directory too large at ""',
        NONE_INDEX,
    )


def test_a_large_image_finds_every_name_by_binary_search() raises:
    var bytes = _large()
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.len(), 304)
    assert_equal(image.files(), UInt64(300))
    assert_equal(len(sink.spans), 300)
    for d in range(3):
        var dir = image.child(UInt32(0), "d" + String(d)).value()
        assert_equal(dir, UInt32(d + 1))
        var kids = image.children(dir)
        assert_equal(Int(kids.start), 4 + 100 * d)
        assert_equal(Int(kids.end), 104 + 100 * d)
        for f in range(100):
            var name = "f" + _pad3(f)
            var found = image.child(dir, name).value()
            assert_equal(Int(found), 4 + 100 * d + f, name)
            assert_equal(image.name_of(found), name)
            var path = "d" + String(d) + "/" + name
            assert_equal(image.find(path), found, path)
        assert_false(Bool(image.child(dir, "f")))
        assert_false(Bool(image.child(dir, "f100")))
        assert_false(Bool(image.child(dir, "f000x")))
        assert_false(Bool(image.child(dir, "e")))
        assert_false(Bool(image.child(dir, "g")))
    var e = image.find_entry("d2/f099")
    assert_equal(e.size, UInt64(1 + 299 % 7))
    assert_true(e.source.value() == BlobSource(String("k"), UInt64(299)))
    assert_true(e.sha256 == TreeDigest.of(String(299).as_bytes()))


def test_children_after_pages_through_every_child_in_order() raises:
    var bytes = _large()
    var sink = _Sink()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    for d in range(3):
        var dir = UInt32(d + 1)
        var after = String()
        var seen = 0
        var empty_page = False
        while not empty_page:
            var page = image.children_after(dir, after)
            if page.start == page.end:
                empty_page = True
            else:
                var stop = Int(page.start) + 7
                if stop > Int(page.end):
                    stop = Int(page.end)
                for i in range(Int(page.start), stop):
                    assert_equal(Int(i), 4 + 100 * d + seen)
                    assert_equal(image.name_of(UInt32(i)), "f" + _pad3(seen))
                    seen += 1
                after = image.name_of(UInt32(stop - 1))
        assert_equal(seen, 100)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

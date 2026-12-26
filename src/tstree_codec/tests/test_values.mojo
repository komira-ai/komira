# =============================================================================
# tstree_codec/tests/test_values.mojo — the package's value types compare
# equal exactly when every field is equal, and write what their docs say.
# =============================================================================
#
#   * each value is equal to its copy, and differs, both ways round, from a
#     copy with any one field changed;
#   * an optional field differs when one side has it and the other has not,
#     and when both have it with other values; two values without it are
#     equal;
#   * a tree list differs from one of another length and from one with any
#     entry changed;
#   * each kind writes its name, and each value writes the text its doc
#     gives.
#
# Catches a field left out of `==`, a comparison of a field with itself, an
# optional field compared by presence only, and a kind written by another
# name.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import BlobSource, TreeDigest
from tstree_codec import (
    ImageEntry,
    ImageKind,
    ImageRange,
    L2Shape,
    ListEntry,
    ListKind,
    ListRange,
    ListSpan,
    ManifestKind,
    Node,
    NodeKind,
    NodeRange,
    PackCells,
    PackRange,
    PackRecord,
    TreeChild,
    TreeEntry,
    TreeList,
)


def _digest(text: String) -> TreeDigest:
    return TreeDigest.of(text.as_bytes())


def _differ[T: Equatable](a: T, b: T, what: String) raises:
    """`a` and `b` differ, compared either way round."""
    assert_false(a == b, what)
    assert_false(b == a, what)


# --- version 1 lists ---------------------------------------------------------


def _file_entry() -> ListEntry:
    return ListEntry(
        "a/b",
        ListKind.FILE,
        0o644,
        5,
        BlobSource("pack/0", 7),
        _digest("five!"),
        String(),
    )


def test_list_entries_differ_in_each_field() raises:
    var base = _file_entry()
    assert_true(base == base.copy())
    var e = base.copy()
    e.path = "a/c"
    _differ(base, e, "path")
    e = base.copy()
    e.kind = ListKind.DIR
    _differ(base, e, "kind")
    e = base.copy()
    e.mode = 0o755
    _differ(base, e, "mode")
    e = base.copy()
    e.size = 6
    _differ(base, e, "size")
    e = base.copy()
    e.target = "x"
    _differ(base, e, "target")
    e = base.copy()
    e.source = None
    _differ(base, e, "source absent")
    e = base.copy()
    e.source = BlobSource("pack/0", 8)
    _differ(base, e, "source offset")
    e = base.copy()
    e.sha256 = None
    _differ(base, e, "digest absent")
    e = base.copy()
    e.sha256 = _digest("other")
    _differ(base, e, "digest")


def test_list_entries_without_source_or_digest_are_equal() raises:
    var a = ListEntry.symlink("l", "t")
    assert_true(a == ListEntry.symlink("l", "t"))
    _differ(a, ListEntry.symlink("l", "u"), "target")


def test_tree_lists_differ_in_length_and_in_any_entry() raises:
    var one = List[ListEntry]()
    one.append(_file_entry())
    var a = TreeList(one.copy())
    assert_true(a == TreeList(one.copy()))
    _differ(a, TreeList(), "length")
    var other = one.copy()
    other[0].mode = 0o600
    _differ(a, TreeList(other^), "entry")


def test_list_kinds_and_entries_write_their_names() raises:
    assert_equal(String(ListKind.FILE), "file")
    assert_equal(String(ListKind.DIR), "dir")
    assert_equal(String(ListKind.SYMLINK), "symlink")
    assert_equal(String(_file_entry()), "file a/b")


# --- version 2 lists and their image -------------------------------------------


def test_list_ranges_differ_in_each_field_and_write_key_offset_len() raises:
    var base = ListRange(1, 10, 20)
    assert_true(base == ListRange(1, 10, 20))
    _differ(base, ListRange(2, 10, 20), "key")
    _differ(base, ListRange(1, 11, 20), "offset")
    _differ(base, ListRange(1, 10, 21), "len")
    assert_equal(String(base), "1 10+20")


def test_list_spans_differ_in_each_field_and_write_themselves() raises:
    var d = _digest("x")
    var base = ListSpan(0, 4, 3, d)
    assert_true(base == ListSpan(0, 4, 3, d))
    _differ(base, ListSpan(1, 4, 3, d), "key")
    _differ(base, ListSpan(0, 5, 3, d), "offset")
    _differ(base, ListSpan(0, 4, 2, d), "size")
    _differ(base, ListSpan(0, 4, 3, _digest("y")), "digest")
    assert_equal(String(base), "0 4+3 " + d.hex())


def test_image_ranges_differ_in_each_end_and_write_start_dot_dot_end() raises:
    var base = ImageRange(2, 5)
    assert_true(base == ImageRange(2, 5))
    _differ(base, ImageRange(3, 5), "start")
    _differ(base, ImageRange(2, 6), "end")
    assert_equal(String(base), "2..5")


def _image_file() -> ImageEntry:
    return ImageEntry(
        3,
        UInt32(1),
        "f",
        ImageKind.FILE,
        0o644,
        0,
        0,
        5,
        _digest("five!"),
        BlobSource("pack/0", 0),
        String(),
    )


def test_image_entries_differ_in_each_field() raises:
    var base = _image_file()
    assert_true(base == base.copy())
    var e = base.copy()
    e.index = 4
    _differ(base, e, "index")
    e = base.copy()
    e.name = "g"
    _differ(base, e, "name")
    e = base.copy()
    e.kind = ImageKind.DIR
    _differ(base, e, "kind")
    e = base.copy()
    e.mode = 0o600
    _differ(base, e, "mode")
    e = base.copy()
    e.first = 1
    _differ(base, e, "first")
    e = base.copy()
    e.end = 1
    _differ(base, e, "end")
    e = base.copy()
    e.size = 6
    _differ(base, e, "size")
    e = base.copy()
    e.sha256 = _digest("other")
    _differ(base, e, "digest")
    e = base.copy()
    e.target = "t"
    _differ(base, e, "target")
    e = base.copy()
    e.parent = None
    _differ(base, e, "parent absent")
    e = base.copy()
    e.parent = UInt32(2)
    _differ(base, e, "parent")
    e = base.copy()
    e.source = None
    _differ(base, e, "source absent")
    e = base.copy()
    e.source = BlobSource("pack/1", 0)
    _differ(base, e, "source key")


def test_image_entries_without_parent_or_source_are_equal_and_write() raises:
    var root = _image_file()
    root.index = 0
    root.parent = None
    root.name = String()
    root.kind = ImageKind.DIR
    root.source = None
    assert_true(root == root.copy())
    assert_equal(String(root), 'dir 0 ""')
    assert_equal(String(_image_file()), 'file 3 "f"')


# --- L2 lists -----------------------------------------------------------------


def test_l2_shapes_differ_in_each_field_and_write_every_field() raises:
    var base = L2Shape(9, 3, 70, 3, 4, 120)
    assert_true(base == L2Shape(9, 3, 70, 3, 4, 120))
    _differ(base, L2Shape(8, 3, 70, 3, 4, 120), "entries")
    _differ(base, L2Shape(9, 2, 70, 3, 4, 120), "files")
    _differ(base, L2Shape(9, 3, 71, 3, 4, 120), "file_bytes")
    _differ(base, L2Shape(9, 3, 70, 2, 4, 120), "max_depth")
    _differ(base, L2Shape(9, 3, 70, 3, 5, 120), "max_children")
    _differ(base, L2Shape(9, 3, 70, 3, 4, 121), "path_bytes")
    assert_equal(
        String(base),
        "entries 9 files 3 file_bytes 70 max_depth 3 max_children 4"
        " path_bytes 120",
    )


def test_node_kinds_write_their_names() raises:
    assert_equal(String(NodeKind.FILE), "file")
    assert_equal(String(NodeKind.DIR), "dir")
    assert_equal(String(NodeKind.SYMLINK), "symlink")


def _node_file() -> Node:
    return Node(1, "f", 0o644, NodeKind.FILE, 0, 0, UInt32(2), 16, 5, String())


def test_nodes_differ_in_each_field_and_write_kind_and_name() raises:
    var base = _node_file()
    assert_true(base == base.copy())
    var n = base.copy()
    n.parent = 2
    _differ(base, n, "parent")
    n = base.copy()
    n.name = "g"
    _differ(base, n, "name")
    n = base.copy()
    n.mode = 0o600
    _differ(base, n, "mode")
    n = base.copy()
    n.kind = NodeKind.SYMLINK
    _differ(base, n, "kind")
    n = base.copy()
    n.first = 1
    _differ(base, n, "first")
    n = base.copy()
    n.count = 1
    _differ(base, n, "count")
    n = base.copy()
    n.offset = 17
    _differ(base, n, "offset")
    n = base.copy()
    n.size = 6
    _differ(base, n, "size")
    n = base.copy()
    n.target = "t"
    _differ(base, n, "target")
    n = base.copy()
    n.pack = None
    _differ(base, n, "pack absent")
    n = base.copy()
    n.pack = UInt32(3)
    _differ(base, n, "pack")
    assert_equal(String(base), "file f")
    var link = Node.symlink(0, "l", "t")
    assert_true(link == Node.symlink(0, "l", "t"))


def test_node_and_pack_ranges_differ_in_each_field_and_write() raises:
    var nodes = NodeRange(1, 4)
    assert_true(nodes == NodeRange(1, 4))
    _differ(nodes, NodeRange(0, 4), "start")
    _differ(nodes, NodeRange(1, 5), "end")
    assert_equal(String(nodes), "1..4")
    var packs = PackRange(0, 8, 9)
    assert_true(packs == PackRange(0, 8, 9))
    _differ(packs, PackRange(1, 8, 9), "pack")
    _differ(packs, PackRange(0, 7, 9), "offset")
    _differ(packs, PackRange(0, 8, 10), "len")
    assert_equal(String(packs), "0 8+9")


def test_pack_records_differ_in_each_field_and_write_their_key() raises:
    var base = PackRecord("out/0", 100, 0, 1, 20, 1)
    assert_true(base == base.copy())
    _differ(base, PackRecord("out/1", 100, 0, 1, 20, 1), "key")
    _differ(base, PackRecord("out/0", 101, 0, 1, 20, 1), "pack_size")
    _differ(base, PackRecord("out/0", 100, 1, 1, 20, 1), "cell_first")
    _differ(base, PackRecord("out/0", 100, 0, 2, 20, 1), "cell_count")
    _differ(base, PackRecord("out/0", 100, 0, 1, 21, 1), "cell_shift")
    _differ(base, PackRecord("out/0", 100, 0, 1, 20, 3), "pack_flags")
    assert_equal(String(base), "out/0")


def test_pack_cells_differ_in_size_count_and_each_digest() raises:
    var base = PackCells.of(String("abc").as_bytes())
    assert_true(base == PackCells.of(String("abc").as_bytes()))
    _differ(base, PackCells(4, base.digests.copy()), "size")
    var two = base.digests.copy()
    two.append(_digest("x"))
    _differ(base, PackCells(3, two^), "count")
    _differ(base, PackCells.of(String("abd").as_bytes()), "digest")


# --- manifests ---------------------------------------------------------------


def test_tree_children_differ_in_each_field() raises:
    var base = TreeChild.file(
        "f", _digest("x"), 5, False, BlobSource("pack/0", 0)
    )
    assert_true(base == base.copy())
    var c = base.copy()
    c.name = "g"
    _differ(base, c, "name")
    c = base.copy()
    c.kind = ManifestKind.SYMLINK
    _differ(base, c, "kind")
    c = base.copy()
    c.digest = _digest("y")
    _differ(base, c, "digest")
    c = base.copy()
    c.size = 6
    _differ(base, c, "size")
    c = base.copy()
    c.exec = True
    _differ(base, c, "exec")
    c = base.copy()
    c.target = "t"
    _differ(base, c, "target")
    c = base.copy()
    c.source = None
    _differ(base, c, "source absent")
    c = base.copy()
    c.source = BlobSource("pack/0", 1)
    _differ(base, c, "source offset")
    assert_true(TreeChild.symlink("l", "t") == TreeChild.symlink("l", "t"))


def test_tree_entries_differ_in_index_child_and_parent_and_write() raises:
    var child = TreeChild.dir("d", _digest("m"), 40)
    var base = TreeEntry(2, UInt32(0), child.copy())
    assert_true(base == base.copy())
    _differ(base, TreeEntry(3, UInt32(0), child.copy()), "index")
    _differ(
        base,
        TreeEntry(2, UInt32(0), TreeChild.dir("e", _digest("m"), 40)),
        "child",
    )
    _differ(base, TreeEntry(2, None, child.copy()), "parent absent")
    _differ(base, TreeEntry(2, UInt32(1), child.copy()), "parent")
    var root = TreeEntry(0, None, child.copy())
    assert_true(root == TreeEntry(0, None, child.copy()))
    assert_equal(String(base), '2 dir "d"')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# tstr_codec/tests/test_build_tree.mojo — what the builder makes: the tree
# digest, what it depends on and what it does not, and the records and files
# a build lists.
# =============================================================================
#
# The cases are tierstore's own tests of its builder
# (`crates/tierstore/src/tree_record_tests.rs` of komira-ai/tierstore), with
# Mojo values for its `Mode::parse_octal` texts. Each test holds that:
#   * the order of the entries, the sources of the files, and a subtree sent
#     flat or as a tree entry by its digest leave the digest as it is;
#   * every name, kind, mode, link target, content digest, size and the
#     root's mode changes it;
#   * a mode left out is the default before hashing (0644 for a file, 0755
#     for a directory and the root), and an explicit directory entry gives
#     its mode whether it comes before or after its children;
#   * no entries is one empty root;
#   * records come children first, the root's last, each distinct record
#     once, each with its own digest, each read back by `decode`; files come
#     sorted by path, bytewise, with their sources;
#   * equal directories share one record; a tree entry is a directory by its
#     digest with no record made here;
#   * names and files sort bytewise, and a directory of many children is in
#     order whatever order its entries came in;
#   * OCI whiteout names are names like any other;
#   * the default limits are the format's.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import (
    MAX_DEPTH,
    MAX_DIR_ENTRIES,
    MAX_ENTRIES,
    BlobSource,
    BuiltFile,
    BuiltTree,
    ChildKind,
    FolderChild,
    FolderRecord,
    NewEntry,
    TreeDigest,
    TreeLimits,
    build_tree,
)


def _sha(text: String) -> TreeDigest:
    return TreeDigest.of(text.as_bytes())


def _file(path: String, content: String) raises -> NewEntry:
    return NewEntry.file(path, _sha(content), UInt64(len(content.as_bytes())))


def _file_with(
    path: String,
    content: String,
    mode: Optional[UInt16],
    source: Optional[BlobSource],
) raises -> NewEntry:
    return NewEntry.file(
        path,
        _sha(content),
        UInt64(len(content.as_bytes())),
        mode=mode,
        source=source,
    )


def _dir(path: String, mode: Optional[UInt16] = None) raises -> NewEntry:
    return NewEntry.dir(path, mode=mode)


def _link(path: String, target: String) -> NewEntry:
    return NewEntry.symlink(path, target)


def _build(entries: List[NewEntry]) raises -> BuiltTree:
    return build_tree(None, entries, TreeLimits())


def _root(entries: List[NewEntry]) raises -> String:
    return _build(entries).root.hex()


def _reversed(entries: List[NewEntry]) -> List[NewEntry]:
    var out = List[NewEntry]()
    for k in range(len(entries)):
        out.append(entries[len(entries) - 1 - k].copy())
    return out^


def _names(record: FolderRecord) -> List[String]:
    var out = List[String]()
    var children = record.children()
    for i in range(len(children)):
        out.append(children[i].name)
    return out^


def _assert_list(got: List[String], want: List[String], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": at " + String(i))


def test_tree_digest_ignores_order_sources_and_grouping() raises:
    var flat = List[NewEntry]()
    flat.append(
        _file_with("bin/cc", "compiler", UInt16(0o755), BlobSource("cas/d/a", 0))
    )
    flat.append(_file("bin/ld", "linker"))
    flat.append(_file("include/empty.h", ""))
    flat.append(_link("lib", "bin"))
    var expected = _root(flat)

    assert_equal(_root(_reversed(flat)), expected)

    var elsewhere = List[NewEntry]()
    elsewhere.append(
        _file_with(
            "bin/cc", "compiler", UInt16(0o755), BlobSource("cas/d/other", 4096)
        )
    )
    elsewhere.append(
        _file_with("bin/ld", "linker", None, BlobSource("cas/d/other", 9))
    )
    elsewhere.append(_file("include/empty.h", ""))
    elsewhere.append(_link("lib", "bin"))
    assert_equal(_root(elsewhere), expected)

    var bin_entries = List[NewEntry]()
    bin_entries.append(_file_with("cc", "compiler", UInt16(0o755), None))
    bin_entries.append(_file("ld", "linker"))
    var bin = _build(bin_entries).root
    var grouped = List[NewEntry]()
    grouped.append(NewEntry.tree("bin", bin))
    grouped.append(_file("include/empty.h", ""))
    grouped.append(_link("lib", "bin"))
    assert_equal(_root(grouped), expected)


def _base() raises -> List[NewEntry]:
    var out = List[NewEntry]()
    out.append(_file("a", "x"))
    out.append(_link("l", "t"))
    out.append(_dir("d"))
    return out^


def test_tree_digest_covers_every_name_kind_mode_target_digest_and_size() raises:
    var base = _root(_base())
    var changed = List[List[NewEntry]]()
    for variant in range(10):
        var entries = _base()
        if variant == 0:
            entries[0] = _file("b", "x")
        elif variant == 1:
            entries[0] = _file("a", "y")
        elif variant == 2:
            entries[0] = _file_with("a", "x", UInt16(0o600), None)
        elif variant == 3:
            entries[1] = _link("l", "u")
        elif variant == 4:
            entries[1] = _link("m", "t")
        elif variant == 5:
            entries[2] = _dir("d", UInt16(0o700))
        elif variant == 6:
            entries[2] = _dir("e")
        elif variant == 7:
            entries[2] = _file("d", "")
        elif variant == 8:
            _ = entries.pop()
        else:
            # The right content digest with the wrong size.
            entries[0] = NewEntry.file("a", _sha("x"), 2)
        changed.append(entries^)
    for i in range(len(changed)):
        assert_true(_root(changed[i]) != base, "case " + String(i))
    var with_root_mode = build_tree(UInt16(0o700), _base(), TreeLimits())
    assert_true(with_root_mode.root.hex() != base)


def test_mode_defaults_apply_before_hashing() raises:
    var plain_entries = List[NewEntry]()
    plain_entries.append(_file("d/f", "x"))
    var plain = _build(plain_entries)
    var written_entries = List[NewEntry]()
    written_entries.append(_dir("d", UInt16(0o755)))
    written_entries.append(_file_with("d/f", "x", UInt16(0o644), None))
    var written = build_tree(UInt16(0o755), written_entries, TreeLimits())
    assert_true(written.root == plain.root)

    assert_equal(Int(plain.records[1].record.mode()), 0o755)
    ref child_record = plain.records[0].record
    assert_equal(Int(child_record.mode()), 0o755)
    var children = child_record.children()
    assert_equal(len(children), 1)
    assert_true(children[0] == FolderChild.file("f", 0o644, 1, _sha("x")))


def test_explicit_directory_sets_its_mode_before_or_after_its_children() raises:
    var before = List[NewEntry]()
    before.append(_dir("d", UInt16(0o1777)))
    before.append(_file("d/f", "x"))
    var after = List[NewEntry]()
    after.append(_file("d/f", "x"))
    after.append(_dir("d", UInt16(0o1777)))
    var implied = List[NewEntry]()
    implied.append(_file("d/f", "x"))
    assert_equal(_root(before), _root(after))
    assert_true(_root(before) != _root(implied))
    assert_equal(Int(_build(after).records[0].record.mode()), 0o1777)

    var empty = List[NewEntry]()
    empty.append(_dir("empty", UInt16(0o700)))
    var built = _build(empty)
    assert_equal(len(built.records), 2)
    assert_equal(built.records[0].record.child_count(), 0)
    assert_equal(Int(built.records[0].record.mode()), 0o700)


def test_no_entries_is_an_empty_root() raises:
    var built = _build(List[NewEntry]())
    assert_equal(len(built.records), 1)
    assert_true(built.records[0].digest == built.root)
    assert_equal(built.records[0].record.child_count(), 0)
    assert_equal(Int(built.records[0].record.mode()), 0o755)
    assert_equal(len(built.files), 0)
    assert_true(built.root == FolderRecord(0o755, List[FolderChild]()).digest())


def test_records_are_bottom_up_once_each_and_decode_back() raises:
    var entries = List[NewEntry]()
    entries.append(_file_with("b/two", "2", None, BlobSource("cas/d/p", 10)))
    entries.append(_file("a/one", "1"))
    entries.append(_file("c/one", "1"))
    entries.append(_file("c/deeper/x", "x"))
    entries.append(_file("z", "zed"))
    var built = _build(entries)
    # Five directories, no two alike: the root, a, b, c and c/deeper.
    assert_equal(len(built.records), 5)
    assert_true(built.records[len(built.records) - 1].digest == built.root)
    for i in range(len(built.records)):
        ref one = built.records[i]
        assert_true(one.record.digest() == one.digest)
        var bytes = one.record.encode()
        assert_true(FolderRecord.decode(Span(bytes)) == one.record)
        for k in range(i):
            assert_true(built.records[k].digest != one.digest)
        # Every directory child of a record is listed before it.
        var children = one.record.children()
        for c in range(len(children)):
            if children[c].kind == ChildKind.DIR:
                var listed_before = False
                for k in range(i):
                    if built.records[k].digest == children[c].digest:
                        listed_before = True
                assert_true(listed_before, "a child listed after its parent")
    var paths = List[String]()
    for i in range(len(built.files)):
        paths.append(built.files[i].path)
    var want = List[String]()
    want.append("a/one")
    want.append("b/two")
    want.append("c/deeper/x")
    want.append("c/one")
    want.append("z")
    _assert_list(paths, want, "files")
    assert_true(
        built.files[1]
        == BuiltFile("b/two", _sha("2"), 1, BlobSource("cas/d/p", 10))
    )
    assert_false(
        built.files[1]
        == BuiltFile("b/two", _sha("2"), 1, BlobSource("cas/d/p", 11))
    )
    assert_false(built.files[1] == BuiltFile("b/two", _sha("2"), 1, None))
    assert_false(built.files[0] == BuiltFile("a/one", _sha("1"), 2, None))
    assert_false(built.files[0] == BuiltFile("a/one", _sha("2"), 1, None))
    assert_false(built.files[0] == BuiltFile("a/onf", _sha("1"), 1, None))
    assert_true(built.files[0] == BuiltFile("a/one", _sha("1"), 1, None))


def test_equal_directories_share_one_record() raises:
    var entries = List[NewEntry]()
    entries.append(_file("a/f", "x"))
    entries.append(_file("b/f", "x"))
    var built = _build(entries)
    assert_equal(len(built.records), 2)
    var children = built.records[1].record.children()
    assert_equal(children[0].name, "a")
    assert_equal(children[1].name, "b")
    assert_true(children[0].digest == children[1].digest)
    assert_true(children[0].digest == built.records[0].digest)


def test_tree_entry_is_a_directory_by_digest_with_no_record_here() raises:
    var child = _sha("some earlier tree")
    var entries = List[NewEntry]()
    entries.append(NewEntry.tree("toolchain", child))
    var built = _build(entries)
    assert_equal(len(built.records), 1)
    var children = built.records[0].record.children()
    assert_equal(len(children), 1)
    assert_true(children[0] == FolderChild.dir("toolchain", child))
    assert_equal(len(built.files), 0)


def test_children_and_files_sort_bytewise() raises:
    var entries = List[NewEntry]()
    entries.append(_file("b", "1"))
    entries.append(_file("a", "1"))
    entries.append(_file("B", "1"))
    entries.append(_file("é", "1"))
    entries.append(_file("z", "1"))
    entries.append(_file("ab", "1"))
    entries.append(_file("a.b/c", "1"))
    var built = _build(entries)
    var want = List[String]()
    want.append("B")
    want.append("a")
    want.append("a.b")
    want.append("ab")
    want.append("b")
    want.append("z")
    want.append("é")
    _assert_list(_names(built.records[1].record), want, "names")
    var paths = List[String]()
    for i in range(len(built.files)):
        paths.append(built.files[i].path)
    var files = List[String]()
    files.append("B")
    files.append("a")
    files.append("a.b/c")
    files.append("ab")
    files.append("b")
    files.append("z")
    files.append("é")
    _assert_list(paths, files, "files")


def test_many_children_in_any_order_come_out_sorted() raises:
    # 1,000 names, sent in an order far from sorted (a multiplicative
    # shuffle), and the same names sent in reverse: one record, in order.
    var count = 1000
    var shuffled = List[NewEntry]()
    var backwards = List[NewEntry]()
    for i in range(count):
        var n = (i * 617) % count
        shuffled.append(_file("n" + String(n), "x"))
        backwards.append(_file("n" + String(count - 1 - i), "x"))
    var built = _build(shuffled)
    assert_equal(built.root.hex(), _root(backwards))
    var names = _names(built.records[0].record)
    assert_equal(len(names), count)
    for i in range(1, count):
        var a = names[i - 1].as_bytes()
        var b = names[i].as_bytes()
        var before = False
        var decided = False
        for k in range(min(len(a), len(b))):
            if not decided and a[k] != b[k]:
                before = a[k] < b[k]
                decided = True
        if not decided:
            before = len(a) < len(b)
        assert_true(before, names[i - 1] + " before " + names[i])
    assert_equal(len(built.files), count)
    assert_equal(built.files[0].path, "n0")
    assert_equal(built.files[1].path, "n1")
    assert_equal(built.files[2].path, "n10")


def test_whiteout_names_are_built_and_read_back() raises:
    var entries = List[NewEntry]()
    entries.append(_file("bin/app", "app"))
    entries.append(_file("etc/.wh.ssl", ""))
    entries.append(_file("etc/ssl/certs/.wh..wh..opq", ""))
    var built = _build(entries)
    var paths = List[String]()
    for i in range(len(built.files)):
        paths.append(built.files[i].path)
    var want = List[String]()
    want.append("bin/app")
    want.append("etc/.wh.ssl")
    want.append("etc/ssl/certs/.wh..wh..opq")
    _assert_list(paths, want, "files")
    var seen = List[String]()
    for i in range(len(built.records)):
        ref one = built.records[i]
        var bytes = one.record.encode()
        var read = FolderRecord.decode(Span(bytes))
        assert_true(read == one.record)
        assert_true(read.digest() == one.digest)
        var again = FolderRecord(read.mode(), read.children())
        assert_true(again == one.record)
        var names = _names(read)
        for k in range(len(names)):
            if names[k].startswith(".wh."):
                seen.append(names[k])
    # Bottom-up: etc/ssl/certs's record before etc's.
    var whiteouts = List[String]()
    whiteouts.append(".wh..wh..opq")
    whiteouts.append(".wh.ssl")
    _assert_list(seen, whiteouts, "whiteouts, as the records list them")


def test_the_default_limits_are_the_formats() raises:
    var limits = TreeLimits()
    assert_equal(limits.max_entries, MAX_ENTRIES)
    assert_equal(limits.max_entries, UInt64(16_777_215))
    assert_equal(limits.max_depth, MAX_DEPTH)
    assert_equal(limits.max_depth, 4096)
    assert_equal(limits.max_dir_entries, MAX_DIR_ENTRIES)
    var stricter = TreeLimits(max_depth=2)
    assert_equal(stricter.max_depth, 2)
    assert_equal(stricter.max_entries, MAX_ENTRIES)


def test_entry_constructors_keep_what_they_are_given() raises:
    var file = NewEntry.file(
        "f", _sha("x"), 1, mode=UInt16(0o600), source=BlobSource("k", 7)
    )
    assert_equal(file.path, "f")
    assert_equal(Int(file.mode.value()), 0o600)
    assert_true(file.digest == _sha("x"))
    assert_equal(file.size, UInt64(1))
    assert_true(file.source.value() == BlobSource("k", 7))
    assert_false(file.source.value() == BlobSource("k", 8))
    assert_false(file.source.value() == BlobSource("j", 7))
    var plain = NewEntry.file("f", _sha("x"), 1)
    assert_false(Bool(plain.mode))
    assert_false(Bool(plain.source))
    var dir = NewEntry.dir("d")
    assert_false(Bool(dir.mode))
    var link = NewEntry.symlink("l", "../t")
    assert_equal(link.target, "../t")
    var tree = NewEntry.tree("t", _sha("t"))
    assert_true(tree.digest == _sha("t"))
    assert_true(file.kind != dir.kind and link.kind != tree.kind)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# tstr_codec/tests/test_build_refusals.mojo — every refusal of the builder,
# by name, with tierstore's message, and each limit at its edge.
# =============================================================================
#
# The cases are tierstore's own tests of its builder's refusals
# (`crates/tierstore/src/tree_record_tests.rs` of komira-ai/tierstore). Each
# refusal is checked by its `TstrRefusal` and by its whole message. Each test
# holds that:
#   * a tree entry at the root is refused `ROOT_TREE`;
#   * every path with a name that is not one component is refused
#     `UNSUPPORTED_NAME` with the whole path, wherever the bad name is;
#   * a second entry at one path is refused `DUPLICATE`, whatever its kind,
#     and so is a second directory entry for one directory;
#   * a path below a file, a link or a tree entry, and a non-directory entry
#     where the paths made a directory, are refused `FILE_AND_DIRECTORY`
#     with the path of the entry that met the other;
#   * a source of an empty file is refused, and a source range ending past
#     2^64 is refused while one ending at 2^64 is not;
#   * the depth, entry and per-directory limits hold at their edge, the entry
#     count includes the directories the paths imply (and not a directory
#     entry naming one), and the per-directory limit counts implied
#     directories too;
#   * a mode above 07777 is refused for a file, a directory and the root, by
#     the constructors and by the build of an entry made field by field; an
#     unknown entry kind is refused `UNKNOWN_KIND`;
#   * each new refusal writes its name.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import (
    BlobSource,
    NewEntry,
    NewKind,
    TreeDigest,
    TreeLimits,
    TstrError,
    TstrRefusal,
    build_tree,
)


def _sha(text: String) -> TreeDigest:
    return TreeDigest.of(text.as_bytes())


def _file(path: String, content: String) raises -> NewEntry:
    return NewEntry.file(path, _sha(content), UInt64(len(content.as_bytes())))


def _refusal_under(
    limits: TreeLimits, entries: List[NewEntry], root_mode: Optional[UInt16]
) raises -> TstrError:
    """The error the build raises; fails when it builds."""
    try:
        _ = build_tree(root_mode, entries, limits)
    except e:
        return e.copy()
    raise Error("test: the entries built a tree")


def _assert_refused(
    entries: List[NewEntry],
    refusal: TstrRefusal,
    message: String,
    limits: TreeLimits = TreeLimits(),
    root_mode: Optional[UInt16] = None,
) raises:
    var e = _refusal_under(limits, entries, root_mode)
    assert_equal(String(e.refusal), String(refusal), message)
    assert_equal(e.message, message)


def _two(var a: NewEntry, var b: NewEntry) -> List[NewEntry]:
    var out = List[NewEntry]()
    out.append(a^)
    out.append(b^)
    return out^


def _one(var a: NewEntry) -> List[NewEntry]:
    var out = List[NewEntry]()
    out.append(a^)
    return out^


def _builds(entries: List[NewEntry], limits: TreeLimits) raises:
    _ = build_tree(None, entries, limits)


def test_tree_entry_at_the_root_refused() raises:
    _assert_refused(
        _one(NewEntry.tree("", _sha("t"))),
        TstrRefusal.ROOT_TREE,
        "a tree entry may not be the root",
    )


def test_bad_names_refused_with_the_whole_path() raises:
    var nul = String("a") + chr(0) + "b"
    var paths = List[String]()
    paths.append("")
    paths.append("/")
    paths.append("/a")
    paths.append("a/")
    paths.append("a//b")
    paths.append(".")
    paths.append("..")
    paths.append("a/./b")
    paths.append("a/../b")
    paths.append(nul)
    var quoted = List[String]()
    quoted.append('""')
    quoted.append('"/"')
    quoted.append('"/a"')
    quoted.append('"a/"')
    quoted.append('"a//b"')
    quoted.append('"."')
    quoted.append('".."')
    quoted.append('"a/./b"')
    quoted.append('"a/../b"')
    quoted.append('"a\\0b"')
    for i in range(len(paths)):
        _assert_refused(
            _one(_file(paths[i], "x")),
            TstrRefusal.UNSUPPORTED_NAME,
            "unsupported entry name in " + quoted[i],
        )
    # A directory entry and a link with a bad name, and a bad name below a
    # good one, are refused the same way.
    _assert_refused(
        _one(NewEntry.dir("d/..")),
        TstrRefusal.UNSUPPORTED_NAME,
        'unsupported entry name in "d/.."',
    )
    _assert_refused(
        _one(NewEntry.symlink("", "t")),
        TstrRefusal.UNSUPPORTED_NAME,
        'unsupported entry name in ""',
    )
    _assert_refused(
        _one(NewEntry.tree("t/", _sha("t"))),
        TstrRefusal.UNSUPPORTED_NAME,
        'unsupported entry name in "t/"',
    )
    # `...` and a name with a dot inside are names.
    var good = List[NewEntry]()
    good.append(_file("...", "x"))
    good.append(_file("a.b/..c", "x"))
    _builds(good, TreeLimits())


def test_a_path_used_twice_is_a_duplicate() raises:
    for second in range(4):
        var again: NewEntry
        if second == 0:
            again = _file("a", "y")
        elif second == 1:
            again = NewEntry.symlink("a", "t")
        elif second == 2:
            again = NewEntry.tree("a", _sha("t"))
        else:
            again = NewEntry.dir("a")
        _assert_refused(
            _two(_file("a", "x"), again^),
            TstrRefusal.DUPLICATE,
            'duplicate path "a"',
        )
    _assert_refused(
        _two(NewEntry.dir("d"), NewEntry.dir("d")),
        TstrRefusal.DUPLICATE,
        'duplicate path "d"',
    )
    _assert_refused(
        _two(NewEntry.tree("t", _sha("t")), NewEntry.dir("t")),
        TstrRefusal.DUPLICATE,
        'duplicate path "t"',
    )
    # A directory the paths imply may be named once, before or after.
    var named_after = List[NewEntry]()
    named_after.append(_file("d/f", "x"))
    named_after.append(NewEntry.dir("d"))
    named_after.append(NewEntry.dir("d"))
    _assert_refused(named_after, TstrRefusal.DUPLICATE, 'duplicate path "d"')


def test_a_file_that_is_also_a_directory_is_refused() raises:
    var cases = List[List[NewEntry]]()
    var paths = List[String]()
    cases.append(_two(_file("a", "x"), _file("a/b", "y")))
    paths.append("a/b")
    cases.append(_two(_file("a/b", "y"), _file("a", "x")))
    paths.append("a")
    cases.append(_two(NewEntry.tree("a", _sha("t")), _file("a/b", "y")))
    paths.append("a/b")
    cases.append(_two(NewEntry.symlink("a", "t"), _file("a/b", "y")))
    paths.append("a/b")
    cases.append(_two(NewEntry.dir("a"), _file("a", "x")))
    paths.append("a")
    cases.append(_two(NewEntry.dir("a"), NewEntry.tree("a", _sha("t"))))
    paths.append("a")
    cases.append(_two(_file("a/b", "y"), NewEntry.symlink("a", "t")))
    paths.append("a")
    cases.append(_two(_file("x/a", "x"), _file("x/a/b/c", "y")))
    paths.append("x/a/b/c")
    for i in range(len(cases)):
        _assert_refused(
            cases[i],
            TstrRefusal.FILE_AND_DIRECTORY,
            'file and directory at one path "' + paths[i] + '"',
        )


def test_a_source_of_an_empty_file_is_refused() raises:
    _assert_refused(
        _one(NewEntry.file("e", _sha(""), 0, source=BlobSource("cas/d/p", 0))),
        TstrRefusal.EMPTY_FILE_WITH_SOURCE,
        'file "e" has size 0 and a source',
    )
    # An empty file with no source is a file.
    _builds(_one(NewEntry.file("e", _sha(""), 0)), TreeLimits())


def _at(offset: UInt64) raises -> List[NewEntry]:
    return _one(
        NewEntry.file("f", _sha("xy"), 2, source=BlobSource("cas/d/p", offset))
    )


def test_a_source_range_past_2_to_the_64_is_refused_and_one_ending_there_is_not() raises:
    _assert_refused(
        _at(UInt64.MAX - 1),
        TstrRefusal.RANGE_OVERFLOW,
        'range overflow in the source of "f"',
    )
    _assert_refused(
        _at(UInt64.MAX),
        TstrRefusal.RANGE_OVERFLOW,
        'range overflow in the source of "f"',
    )
    _builds(_at(UInt64.MAX - 2), TreeLimits())


def test_depth_is_the_names_on_a_path() raises:
    var limits = TreeLimits(max_depth=2)
    _builds(_one(_file("a/b", "x")), limits)
    _assert_refused(
        _one(_file("a/b/c", "x")),
        TstrRefusal.TOO_DEEP,
        'tree too deep at "a/b/c"',
        limits,
    )
    # Depth is judged before the names: a path too deep is refused as deep.
    _assert_refused(
        _one(_file("a//c", "x")),
        TstrRefusal.TOO_DEEP,
        'tree too deep at "a//c"',
        limits,
    )


def test_entries_count_implied_directories_and_stop_at_the_limit() raises:
    var limits = TreeLimits(max_entries=3)
    # a, a/b, a/b/c: three.
    _builds(_one(_file("a/b/c", "x")), limits)
    _assert_refused(
        _two(_file("a/b/c", "x"), _file("a/b/d", "x")),
        TstrRefusal.TOO_MANY_ENTRIES,
        "tree too large: more than 3 entries",
        limits,
    )
    # A directory entry that names an implied directory adds none.
    var named = List[NewEntry]()
    named.append(_file("a/b/c", "x"))
    named.append(NewEntry.dir("a/b", mode=UInt16(0o700)))
    named.append(NewEntry.dir("a"))
    _builds(named, limits)
    # A tree entry is one entry, whatever it holds.
    var shared = List[NewEntry]()
    shared.append(NewEntry.tree("t", _sha("a big tree")))
    shared.append(_file("u/v", "x"))
    _builds(shared, limits)
    shared.append(NewEntry.symlink("w", "t"))
    _assert_refused(
        shared,
        TstrRefusal.TOO_MANY_ENTRIES,
        "tree too large: more than 3 entries",
        limits,
    )


def test_a_directory_has_at_most_the_limit_of_children() raises:
    var limits = TreeLimits(max_dir_entries=2)
    _builds(_two(_file("a", "x"), _file("b", "x")), limits)
    var three = _two(_file("a", "x"), _file("b", "x"))
    three.append(_file("c", "x"))
    _assert_refused(
        three,
        TstrRefusal.DIRECTORY_TOO_LARGE,
        'directory too large at "c"',
        limits,
    )
    var implied = _two(_file("a/x", "x"), _file("b/x", "x"))
    implied.append(_file("c/x", "x"))
    _assert_refused(
        implied,
        TstrRefusal.DIRECTORY_TOO_LARGE,
        'directory too large at "c/x"',
        limits,
    )


def test_modes_above_07777_are_refused() raises:
    var refusals = 0
    try:
        _ = NewEntry.file("f", _sha("x"), 1, mode=UInt16(0o10000))
    except e:
        assert_equal(String(e.refusal), "MODE_TOO_LARGE")
        assert_equal(e.message, "bad mode 10000: bits above 07777")
        refusals += 1
    try:
        _ = NewEntry.dir("d", mode=UInt16(0o177777))
    except e:
        assert_equal(String(e.refusal), "MODE_TOO_LARGE")
        assert_equal(e.message, "bad mode 177777: bits above 07777")
        refusals += 1
    assert_equal(refusals, 2)
    _assert_refused(
        List[NewEntry](),
        TstrRefusal.MODE_TOO_LARGE,
        "bad mode 10000: bits above 07777",
        root_mode=UInt16(0o10000),
    )
    # 07777 itself is a mode, for each.
    var top = List[NewEntry]()
    top.append(NewEntry.file("f", _sha("x"), 1, mode=UInt16(0o7777)))
    top.append(NewEntry.dir("d", mode=UInt16(0o7777)))
    _ = build_tree(UInt16(0o7777), top, TreeLimits())
    # An entry made field by field, past the constructors' check, is still
    # refused: a file when its child is made, a directory when its record is.
    var file = NewEntry(
        NewKind.FILE, "f", UInt16(0o10000), _sha("x"), 1, None, String()
    )
    _assert_refused(
        _one(file^),
        TstrRefusal.MODE_TOO_LARGE,
        "bad mode 10000: bits above 07777",
    )
    var dir = NewEntry(
        NewKind.DIR, "d", UInt16(0o20000), TreeDigest(), 0, None, String()
    )
    _assert_refused(
        _one(dir^),
        TstrRefusal.MODE_TOO_LARGE,
        "bad mode 20000: bits above 07777",
    )


def test_an_unknown_entry_kind_is_refused() raises:
    var odd = NewEntry(NewKind(9), "k", None, TreeDigest(), 0, None, String())
    _assert_refused(
        _one(odd^), TstrRefusal.UNKNOWN_KIND, "unsupported entry kind 9"
    )


def test_the_builders_refusals_write_their_names() raises:
    assert_equal(String(TstrRefusal.DUPLICATE), "DUPLICATE")
    assert_equal(String(TstrRefusal.FILE_AND_DIRECTORY), "FILE_AND_DIRECTORY")
    assert_equal(String(TstrRefusal.ROOT_TREE), "ROOT_TREE")
    assert_equal(
        String(TstrRefusal.EMPTY_FILE_WITH_SOURCE), "EMPTY_FILE_WITH_SOURCE"
    )
    assert_equal(String(TstrRefusal.RANGE_OVERFLOW), "RANGE_OVERFLOW")
    assert_equal(String(TstrRefusal.TOO_MANY_ENTRIES), "TOO_MANY_ENTRIES")
    assert_equal(String(TstrRefusal.TOO_DEEP), "TOO_DEEP")
    assert_equal(String(TstrRefusal.MALFORMED_DIGEST), "MALFORMED_DIGEST")
    assert_true(TstrRefusal.TOO_DEEP != TstrRefusal.TOO_MANY_ENTRIES)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

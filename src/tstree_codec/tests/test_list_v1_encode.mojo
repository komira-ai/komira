# =============================================================================
# tstree_codec/tests/test_list_v1_encode.mojo — a version 1 tree list is
# written in one canonical form, reads back to what was written, and becomes
# the entries of a tree request.
# =============================================================================
#
# Each test holds:
#   * a list with no entry encodes to the header line alone, and reads back;
#   * entries are written sorted by path, bytewise, whatever order they were
#     given in: two orders of the same entries give the same bytes;
#   * the members of a line are in tierstore's order: path, kind, then for a
#     file mode, size, key, offset and sha256, for a directory mode, for a
#     link target;
#   * a file of size 0 with no sha256 writes no key, offset or sha256; one
#     with a sha256 writes only that; a file with a source and no sha256
#     writes the key and the offset only;
#   * a quote and a backslash are written with a backslash, every character
#     below 0x20 as `\u00xx` in lower case, and DEL, `é` and an emoji as
#     themselves, in a path, a target and a key;
#   * a size of 2^64 - 1 at offset 0 is written in full;
#   * parse(encode(list)) equals the list, for a list with a deep path, mode
#     07777, a file of 2^64 - 1 bytes, escapes and a long link target;
#   * `into_entries` gives the request's entries in the list's order, with
#     each mode, the SHA-256 of no bytes for an empty file with none given,
#     and refuses a file of size above 0 with no sha256 `MISSING_SHA256` with
#     the whole message and index -1;
#   * the `ListEntry.file` and `ListEntry.dir` constructors refuse a mode
#     above 07777 `BAD_MODE` (index -1, the value in the message) and accept
#     07777 and 0.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import BlobSource, NewKind, TreeDigest
from tstree_codec import (
    ListEntry,
    ListKind,
    TreeList,
    TstreeError,
    parse_tree_list,
)


comptime HEADER = "{\"format\":\"tierstore.tree-list\",\"version\":1}\n"
comptime EMPTY_SHA256 = (
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)
comptime U64_MAX = UInt64(18446744073709551615)


def _repeat(unit: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += unit
    return out^


def _sha(digit: String) raises -> TreeDigest:
    return TreeDigest.from_hex(_repeat(digit, 64))


def _bytes_of(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for c in text.as_bytes():
        out.append(c)
    return out^


def _assert_encodes_to(list: TreeList, want: String, what: String) raises:
    var got = list.encode()
    var expected = _bytes_of(want)
    assert_equal(len(got), len(expected), what + ": length")
    for i in range(len(expected)):
        assert_equal(
            Int(got[i]), Int(expected[i]), what + ": byte at offset " + String(i)
        )


def _one(var entry: ListEntry) -> TreeList:
    var entries = List[ListEntry]()
    entries.append(entry^)
    return TreeList(entries^)


def _parse(bytes: List[UInt8]) raises -> TreeList:
    try:
        return parse_tree_list(Span(bytes), TreeDigest.of(Span(bytes)))
    except e:
        raise Error("refused: " + String(e))


def _into_refusal(list: TreeList) raises -> TstreeError:
    try:
        _ = list.into_entries()
    except e:
        return e.copy()
    raise Error("into_entries accepted the list")


def _file_refusal(mode: UInt16) raises -> TstreeError:
    try:
        _ = ListEntry.file("a", mode, 0)
    except e:
        return e.copy()
    raise Error("ListEntry.file accepted mode " + String(mode))


def _dir_refusal(mode: UInt16) raises -> TstreeError:
    try:
        _ = ListEntry.dir("a", mode)
    except e:
        return e.copy()
    raise Error("ListEntry.dir accepted mode " + String(mode))


def _assert_bad_mode(err: TstreeError, message: String) raises:
    assert_equal(String(err.refusal), "BAD_MODE")
    assert_equal(err.message, message)
    assert_equal(err.index, -1)


def test_list_with_no_entry_encodes_to_the_header_line_alone() raises:
    var list = TreeList()
    assert_equal(len(list.entries), 0)
    _assert_encodes_to(list, HEADER, "empty list")
    var back = _parse(list.encode())
    assert_equal(len(back.entries), 0)
    assert_true(back == list)
    assert_equal(len(list.into_entries()), 0)


def test_entries_are_written_sorted_by_path_bytewise_in_any_order() raises:
    var want = (
        String(HEADER)
        + "{\"path\":\"a\",\"kind\":\"file\",\"mode\":420,\"size\":0}\n"
        + "{\"path\":\"a-b\",\"kind\":\"dir\",\"mode\":493}\n"
        + "{\"path\":\"a/b\",\"kind\":\"symlink\",\"target\":\"t\"}\n"
        + "{\"path\":\"b\",\"kind\":\"file\",\"mode\":420,\"size\":0}\n"
    )
    var forward = List[ListEntry]()
    forward.append(ListEntry.file("a", 0o644, 0))
    forward.append(ListEntry.dir("a-b", 0o755))
    forward.append(ListEntry.symlink("a/b", "t"))
    forward.append(ListEntry.file("b", 0o644, 0))
    var backward = List[ListEntry]()
    backward.append(ListEntry.file("b", 0o644, 0))
    backward.append(ListEntry.symlink("a/b", "t"))
    backward.append(ListEntry.dir("a-b", 0o755))
    backward.append(ListEntry.file("a", 0o644, 0))
    _assert_encodes_to(TreeList(forward^), want, "ascending order")
    _assert_encodes_to(TreeList(backward^), want, "descending order")


def test_a_file_line_has_its_members_in_the_reference_order() raises:
    var sha = _repeat("a", 64)
    var list = _one(
        ListEntry.file(
            "f", 0o755, 5, BlobSource("out/k", 7), TreeDigest.from_hex(sha)
        )
    )
    var want = (
        String(HEADER)
        + "{\"path\":\"f\",\"kind\":\"file\",\"mode\":493,\"size\":5,"
        + "\"key\":\"out/k\",\"offset\":7,\"sha256\":\""
        + sha
        + "\"}\n"
    )
    _assert_encodes_to(list, want, "file with a source and a sha256")


def test_a_directory_line_holds_its_mode_and_a_link_line_its_target() raises:
    var entries = List[ListEntry]()
    entries.append(ListEntry.dir("d", 0o1777))
    entries.append(ListEntry.symlink("l", "../d"))
    var want = (
        String(HEADER)
        + "{\"path\":\"d\",\"kind\":\"dir\",\"mode\":1023}\n"
        + "{\"path\":\"l\",\"kind\":\"symlink\",\"target\":\"../d\"}\n"
    )
    _assert_encodes_to(TreeList(entries^), want, "dir and link")


def test_an_empty_file_with_no_sha256_writes_no_key_offset_or_sha256() raises:
    var want = (
        String(HEADER)
        + "{\"path\":\"e\",\"kind\":\"file\",\"mode\":420,\"size\":0}\n"
    )
    _assert_encodes_to(_one(ListEntry.file("e", 0o644, 0)), want, "empty file")


def test_an_empty_file_with_a_sha256_writes_only_the_sha256() raises:
    var sha = _repeat("b", 64)
    var list = _one(
        ListEntry.file("e", 0o600, 0, None, TreeDigest.from_hex(sha))
    )
    var want = (
        String(HEADER)
        + "{\"path\":\"e\",\"kind\":\"file\",\"mode\":384,\"size\":0,"
        + "\"sha256\":\""
        + sha
        + "\"}\n"
    )
    _assert_encodes_to(list, want, "empty file with a sha256")


def test_a_file_with_a_source_and_no_sha256_writes_key_and_offset_only() raises:
    var list = _one(ListEntry.file("f", 0o644, 9, BlobSource("k", 3)))
    var want = (
        String(HEADER)
        + "{\"path\":\"f\",\"kind\":\"file\",\"mode\":420,\"size\":9,"
        + "\"key\":\"k\",\"offset\":3}\n"
    )
    _assert_encodes_to(list, want, "file with no sha256")


def test_quote_backslash_and_control_characters_are_escaped_in_a_path() raises:
    # chr(1) and chr(31) are written \u0001 and \u001f; chr(10) and chr(9) in
    # lower case hex too (\u000a, \u0009).
    var path = "a\"b\\c" + chr(1) + chr(31) + chr(10) + chr(9)
    var want = (
        String(HEADER)
        + "{\"path\":\"a\\\"b\\\\c\\u0001\\u001f\\u000a\\u0009\","
        + "\"kind\":\"dir\",\"mode\":493}\n"
    )
    _assert_encodes_to(_one(ListEntry.dir(path, 0o755)), want, "escaped path")


def test_del_and_non_ascii_characters_are_written_as_themselves() raises:
    var path = "d" + chr(127) + "é😀"
    var want = (
        String(HEADER)
        + "{\"path\":\"d"
        + chr(127)
        + "é😀\",\"kind\":\"dir\",\"mode\":493}\n"
    )
    _assert_encodes_to(_one(ListEntry.dir(path, 0o755)), want, "unescaped path")


def test_a_link_target_and_a_key_are_escaped_like_a_path() raises:
    var target = "t\"\\" + chr(2) + chr(127) + "é😀"
    var key = "k\"\\" + chr(31) + "😀"
    var entries = List[ListEntry]()
    entries.append(
        ListEntry.file("f", 0o644, 1, BlobSource(key, 0), _sha("c"))
    )
    entries.append(ListEntry.symlink("l", target))
    var want = (
        String(HEADER)
        + "{\"path\":\"f\",\"kind\":\"file\",\"mode\":420,\"size\":1,"
        + "\"key\":\"k\\\"\\\\\\u001f😀\",\"offset\":0,\"sha256\":\""
        + _repeat("c", 64)
        + "\"}\n"
        + "{\"path\":\"l\",\"kind\":\"symlink\",\"target\":\"t\\\"\\\\\\u0002"
        + chr(127)
        + "é😀\"}\n"
    )
    _assert_encodes_to(TreeList(entries^), want, "escaped key and target")


def test_a_file_of_the_largest_size_at_offset_zero_is_written_in_full() raises:
    var list = _one(
        ListEntry.file("big", 0o644, U64_MAX, BlobSource("k", 0), _sha("d"))
    )
    var want = (
        String(HEADER)
        + "{\"path\":\"big\",\"kind\":\"file\",\"mode\":420,"
        + "\"size\":18446744073709551615,\"key\":\"k\",\"offset\":0,"
        + "\"sha256\":\""
        + _repeat("d", 64)
        + "\"}\n"
    )
    _assert_encodes_to(list, want, "largest file")


def _varied_list() raises -> TreeList:
    """A list in path order: a deep path, mode 07777, a file of 2^64 - 1
    bytes, a file of no bytes, a long link target, and escapes."""
    var entries = List[ListEntry]()
    entries.append(
        ListEntry.file(
            "a/b/c/d/e/f/g/h/deep.txt",
            0o7777,
            3,
            BlobSource("cas/l/" + _repeat("1", 64), 9),
            _sha("e"),
        )
    )
    entries.append(
        ListEntry.file("big", 0o644, U64_MAX, BlobSource("out/big", 0), _sha("f"))
    )
    entries.append(ListEntry.dir("dir", 0o7777))
    entries.append(ListEntry.file("empty", 0o600, 0))
    entries.append(ListEntry.symlink("link", _repeat("ab/", 1300)))
    entries.append(
        ListEntry.file(
            "z\"q\\" + chr(1),
            0o600,
            1,
            BlobSource("k\"\\" + chr(2), 4),
            _sha("0"),
        )
    )
    entries.append(ListEntry.symlink("é/😀", "é\"" + chr(31)))
    return TreeList(entries^)


def test_parse_of_encode_gives_back_a_varied_list() raises:
    var list = _varied_list()
    var back = _parse(list.encode())
    assert_equal(len(back.entries), 7)
    assert_true(back == list)
    assert_equal(Int(back.entries[0].mode), 0o7777)
    assert_true(back.entries[1].size == U64_MAX)
    assert_equal(len(back.entries[4].target.as_bytes()), 3900)
    assert_true(back.entries[5].kind == ListKind.FILE)


def test_encoding_a_parsed_list_gives_the_same_bytes() raises:
    var first = _varied_list().encode()
    var second = _parse(first).encode()
    assert_equal(len(first), len(second))
    for i in range(len(first)):
        assert_equal(Int(first[i]), Int(second[i]), "byte at offset " + String(i))


def test_into_entries_keeps_the_list_order_modes_and_empty_digest() raises:
    var entries = List[ListEntry]()
    entries.append(
        ListEntry.file("z", 0o755, 5, BlobSource("out/z", 11), _sha("a"))
    )
    entries.append(ListEntry.file("a/b", 0o600, 0))
    entries.append(ListEntry.dir("m", 0o1700))
    entries.append(ListEntry.symlink("l", "../z"))
    var request = TreeList(entries^).into_entries()
    assert_equal(len(request), 4)

    assert_true(request[0].kind == NewKind.FILE)
    assert_equal(request[0].path, "z")
    assert_equal(Int(request[0].mode.value()), 0o755)
    assert_equal(Int(request[0].size), 5)
    assert_equal(request[0].digest.hex(), _repeat("a", 64))
    assert_equal(request[0].source.value().key, "out/z")
    assert_equal(Int(request[0].source.value().offset), 11)

    assert_true(request[1].kind == NewKind.FILE)
    assert_equal(request[1].path, "a/b")
    assert_equal(Int(request[1].mode.value()), 0o600)
    assert_equal(Int(request[1].size), 0)
    assert_equal(request[1].digest.hex(), EMPTY_SHA256)
    assert_false(Bool(request[1].source))

    assert_true(request[2].kind == NewKind.DIR)
    assert_equal(request[2].path, "m")
    assert_equal(Int(request[2].mode.value()), 0o1700)

    assert_true(request[3].kind == NewKind.SYMLINK)
    assert_equal(request[3].path, "l")
    assert_equal(request[3].target, "../z")


def test_into_entries_refuses_a_file_with_bytes_and_no_sha256() raises:
    var entries = List[ListEntry]()
    entries.append(ListEntry.file("ok", 0o644, 0))
    entries.append(ListEntry.file("a/b", 0o644, 7, BlobSource("k", 0)))
    var err = _into_refusal(TreeList(entries^))
    assert_equal(String(err.refusal), "MISSING_SHA256")
    assert_equal(err.message, "file \"a/b\" has no sha256")
    assert_equal(err.index, -1)


def test_into_entries_refuses_a_file_with_bytes_and_neither_source_nor_sha256() raises:
    var err = _into_refusal(_one(ListEntry.file("a/b", 0o644, 1)))
    assert_equal(String(err.refusal), "MISSING_SHA256")
    assert_equal(err.message, "file \"a/b\" has no sha256")
    assert_equal(err.index, -1)


def test_file_constructor_refuses_a_mode_above_07777() raises:
    _assert_bad_mode(_file_refusal(0o10000), "bad mode 4096")
    _assert_bad_mode(_file_refusal(0xFFFF), "bad mode 65535")


def test_dir_constructor_refuses_a_mode_above_07777() raises:
    _assert_bad_mode(_dir_refusal(0o10000), "bad mode 4096")
    _assert_bad_mode(_dir_refusal(0xFFFF), "bad mode 65535")


def test_constructors_accept_mode_07777_and_mode_0() raises:
    assert_equal(Int(ListEntry.file("a", 0o7777, 0).mode), 0o7777)
    assert_equal(Int(ListEntry.dir("a", 0o7777).mode), 0o7777)
    assert_equal(Int(ListEntry.file("a", 0, 0).mode), 0)
    assert_equal(Int(ListEntry.dir("a", 0).mode), 0)
    assert_equal(Int(ListEntry.symlink("a", "t").mode), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

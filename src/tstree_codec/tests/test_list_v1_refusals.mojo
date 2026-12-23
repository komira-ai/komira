# =============================================================================
# tstree_codec/tests/test_list_v1_refusals.mojo — every refusal of
# `parse_tree_list`, by name, line and message, and what it still accepts.
# =============================================================================
#
#   * bytes read under another digest are refused `DIGEST_MISMATCH` before the
#     lines are read; an object of 256 MiB and one byte is refused
#     `TOO_LARGE` before its digest is judged, and one of 256 MiB is judged
#     by its digest;
#   * an object that does not end in a newline is refused `NO_END` with the
#     number of its last line (the empty object: line 1), before any line is
#     read;
#   * a line that is not JSON, not an object, lacks `path` or `kind`, names a
#     member twice, or holds a member of the wrong type (path, kind, mode,
#     size, offset, key, sha256, target) is refused `MALFORMED_LINE`; a mode
#     that is negative, fractional, in exponent form or over 2^64 - 1 is too;
#     every type fault comes before any other fault of its line;
#   * a header without `format` or `version` (or with either null), a file
#     without mode, size or sha256, a directory without mode and a symlink
#     without target are refused `MISSING`;
#   * a format that is not `tierstore.tree-list` is `UNKNOWN_FORMAT`, quoted;
#     a version other than the integer 1 (2, 1.0, "1", true) is
#     `UNSUPPORTED_VERSION`; a kind other than file, dir, symlink is
#     `UNKNOWN_KIND`;
#   * a path that is empty, rooted, ends in or holds an empty name, a `.` or
#     `..` name or a NUL, a name of 256 bytes or a path of 4097 bytes is
#     `BAD_PATH` (255 and 4096 are read); a symlink target that is empty, of
#     4097 bytes or holds a NUL is `BAD_TARGET` (4096 is read);
#   * a mode above 07777 is `BAD_MODE` with the value as read (07777 is read);
#   * a sha256 that is not 64 lowercase hex digits is `MALFORMED_DIGEST`;
#   * a file of size 0 with a key or an offset, and a larger file with one of
#     them or neither, is `KEY_AND_OFFSET`; offset + size over 2^64 - 1 is
#     `RANGE_OVERFLOW` (offset 0 with size 2^64 - 1 is read);
#   * a path twice is `DUPLICATE`, a path before the one it should follow is
#     `UNSORTED`; the order is that of the path's bytes ("a.b" before "a/b",
#     "z" before "é", "B" before "a");
#   * a null key, offset, sha256, mode, size or target is an absent one, and
#     members that are not the format's are ignored, of any JSON type;
#   * the first faulty line is the one reported, however faulty the lines
#     after it.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import TreeDigest
from tstree_codec import (
    MAX_TREE_LIST_BYTES,
    ListKind,
    TreeList,
    TstreeError,
    parse_tree_list,
)


comptime HDR = '{"format":"tierstore.tree-list","version":1}'
comptime SHA = "2222222222222222222222222222222222222222222222222222222222222222"
comptime MAX_U64 = "18446744073709551615"
comptime OVER_U64 = "18446744073709551616"
comptime INTEGER = "expected an integer from 0 to 2^64 - 1"


def _rep(s: String, n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += s
    return out^


def _q(s: String) -> String:
    return '"' + s + '"'


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _object(lines: String) -> String:
    """The header line, then `lines` (each already ends in a newline)."""
    return HDR + "\n" + lines


def _refusal(text: String) -> Optional[TstreeError]:
    """The error `parse_tree_list` raises for `text` read under its own
    digest, or None when it is accepted."""
    var bytes = _bytes(text)
    var digest = TreeDigest.of(Span(bytes))
    try:
        _ = parse_tree_list(Span(bytes), digest)
    except e:
        return e.copy()
    return None


def _assert_refused(
    text: String, refusal: StaticString, index: Int, message: String
) raises:
    var got = _refusal(text)
    if not got:
        raise Error("accepted: " + text)
    var err = got.value().copy()
    assert_equal(String(err.refusal), String(refusal))
    assert_equal(err.index, index)
    assert_equal(err.message, message)
    assert_equal(String(err), message)


def _assert_line2(
    line: String, refusal: StaticString, rest: String
) raises:
    """`line` as the only entry (line 2) is refused with `rest` after the
    `tree list line 2: ` prefix."""
    _assert_refused(
        _object(line + "\n"), refusal, 2, "tree list line 2: " + rest
    )


def _assert_header(
    header: String, refusal: StaticString, rest: String
) raises:
    _assert_refused(header + "\n", refusal, 1, "tree list line 1: " + rest)


def _parse(text: String) raises -> TreeList:
    var bytes = _bytes(text)
    return parse_tree_list(Span(bytes), TreeDigest.of(Span(bytes)))


def _assert_accepted(entries: String, count: Int) raises:
    var list = _parse(_object(entries))
    assert_equal(len(list.entries), count)


def _dir(path: String) -> String:
    return '{"path":"' + path + '","kind":"dir","mode":493}'


def _file0(path: String) -> String:
    return '{"path":"' + path + '","kind":"file","mode":420,"size":0}'


def _file(path: String, size: String, source: String) -> String:
    """A file of `size` with sha256 and `source` (members, or empty)."""
    return (
        '{"path":"'
        + path
        + '","kind":"file","mode":420,"size":'
        + size
        + source
        + ',"sha256":"'
        + SHA
        + '"}'
    )


def _link(path: String, target: String) -> String:
    return '{"path":"' + path + '","kind":"symlink","target":"' + target + '"}'


def _with_mode(kind: String, mode: String) -> String:
    var tail = ',"size":0}' if kind == "file" else "}"
    return '{"path":"a","kind":"' + kind + '","mode":' + mode + tail


# --- the object as a whole ---------------------------------------------------



def _refused_under(
    bytes: List[UInt8], digest: TreeDigest
) raises -> TstreeError:
    """The refusal of `bytes` read under `digest`; raises if they are
    read."""
    var err = _parse_error(bytes, digest)
    if not err:
        raise Error("accepted")
    return err.value().copy()


def _parse_error(
    bytes: List[UInt8], digest: TreeDigest
) -> Optional[TstreeError]:
    try:
        _ = parse_tree_list(Span(bytes), digest)
    except e:
        return e.copy()
    return None


def test_bytes_under_another_digest_refused_with_both_digests() raises:
    var bytes = _bytes(_object(_dir("a") + "\n"))
    var other = TreeDigest.of(Span(_bytes("other")))
    var actual = TreeDigest.of(Span(bytes))
    var message = (
        "tree list digest mismatch: expected "
        + other.hex()
        + ", the bytes hash to "
        + actual.hex()
    )
    var err = _refused_under(bytes, other)
    assert_equal(String(err.refusal), "DIGEST_MISMATCH")
    assert_equal(err.index, -1)
    assert_equal(err.message, message)


def test_an_object_over_256_mib_is_refused_too_large_before_its_digest() raises:
    var bytes = List[UInt8](length=MAX_TREE_LIST_BYTES + 1, fill=0x20)
    var other = TreeDigest.of(Span(_bytes("other")))
    var err = _refused_under(bytes, other)
    assert_equal(String(err.refusal), "TOO_LARGE")
    assert_equal(err.index, -1)
    assert_equal(
        err.message, "tree list too large: 268435457 bytes, at most 268435456"
    )
    assert_equal(String(err), err.message)
    # One byte less is within the bound: its digest is judged.
    _ = bytes.pop()
    var at_bound = _refused_under(bytes, other)
    assert_equal(String(at_bound.refusal), "DIGEST_MISMATCH")


def test_digest_is_checked_before_the_missing_final_newline() raises:
    var bytes = _bytes(HDR)
    var other = TreeDigest.of(Span(_bytes("x")))
    var err = _refused_under(bytes, other)
    assert_equal(String(err.refusal), "DIGEST_MISMATCH")
    assert_equal(err.index, -1)


def test_no_final_newline_names_the_last_line() raises:
    var rest = "no newline at the end"
    # One piece: the header alone.
    _assert_refused(HDR, "NO_END", 1, "tree list line 1: " + rest)
    # Two pieces.
    _assert_refused(
        HDR + "\n" + _dir("a"), "NO_END", 2, "tree list line 2: " + rest
    )
    # Three pieces.
    _assert_refused(
        HDR + "\n" + _dir("a") + "\n" + _dir("b"),
        "NO_END",
        3,
        "tree list line 3: " + rest,
    )


def test_empty_object_is_refused_no_end_at_line_one() raises:
    _assert_refused("", "NO_END", 1, "tree list line 1: no newline at the end")


def test_no_final_newline_is_refused_before_a_bad_line_is_read() raises:
    _assert_refused(
        HDR + "\nnot json\n" + _dir("a"),
        "NO_END",
        3,
        "tree list line 3: no newline at the end",
    )


def test_header_alone_is_an_empty_list() raises:
    var list = _parse(HDR + "\n")
    assert_equal(len(list.entries), 0)


# --- malformed lines ---------------------------------------------------------


def test_line_that_is_not_json_is_malformed_with_the_parsers_text() raises:
    var got = _refusal(_object("not json\n"))
    if not got:
        raise Error("accepted")
    var err = got.value().copy()
    assert_equal(String(err.refusal), "MALFORMED_LINE")
    assert_equal(err.index, 2)
    var prefix = "tree list line 2: malformed: JsonError: "
    assert_true(err.message.startswith(prefix), err.message)
    assert_equal(String(err), err.message)


def test_blank_line_is_malformed() raises:
    var got = _refusal(_object("\n"))
    if not got:
        raise Error("accepted")
    var err = got.value().copy()
    assert_equal(String(err.refusal), "MALFORMED_LINE")
    assert_equal(err.index, 2)
    assert_true(
        err.message.startswith("tree list line 2: malformed: JsonError: ")
    )


def test_line_that_is_not_an_object_is_malformed() raises:
    var rest = "malformed: not a JSON object"
    _assert_line2("[1]", "MALFORMED_LINE", rest)
    _assert_line2('"a"', "MALFORMED_LINE", rest)
    _assert_line2("5", "MALFORMED_LINE", rest)
    _assert_line2("null", "MALFORMED_LINE", rest)


def test_header_that_is_not_an_object_is_malformed_at_line_one() raises:
    _assert_header("[1]", "MALFORMED_LINE", "malformed: not a JSON object")


def test_entry_without_path_or_kind_is_malformed() raises:
    _assert_line2(
        '{"kind":"dir","mode":493}',
        "MALFORMED_LINE",
        "malformed: missing field `path`",
    )
    _assert_line2(
        '{"path":"a","mode":493}',
        "MALFORMED_LINE",
        "malformed: missing field `kind`",
    )


def test_entry_naming_a_member_twice_is_malformed() raises:
    _assert_line2(
        '{"path":"a","kind":"dir","mode":493,"path":"b"}',
        "MALFORMED_LINE",
        "malformed: duplicate field `path`",
    )
    _assert_line2(
        '{"path":"a","kind":"dir","mode":493,"mode":1}',
        "MALFORMED_LINE",
        "malformed: duplicate field `mode`",
    )
    _assert_line2(
        '{"path":"a","kind":"dir","kind":"dir","mode":493}',
        "MALFORMED_LINE",
        "malformed: duplicate field `kind`",
    )


def test_path_and_kind_that_are_not_strings_are_malformed() raises:
    var path = "malformed: field `path`: expected a string"
    _assert_line2('{"path":5,"kind":"dir","mode":493}', "MALFORMED_LINE", path)
    _assert_line2(
        '{"path":null,"kind":"dir","mode":493}', "MALFORMED_LINE", path
    )
    _assert_line2(
        '{"path":["a"],"kind":"dir","mode":493}', "MALFORMED_LINE", path
    )
    var kind = "malformed: field `kind`: expected a string"
    _assert_line2('{"path":"a","kind":1,"mode":493}', "MALFORMED_LINE", kind)
    _assert_line2(
        '{"path":"a","kind":null,"mode":493}', "MALFORMED_LINE", kind
    )


def test_numbers_that_are_not_u64_integers_are_malformed() raises:
    var mode = "malformed: field `mode`: " + INTEGER
    _assert_line2(_with_mode("dir", '"493"'), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("dir", "-1"), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("dir", "1.5"), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("dir", "1e3"), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("dir", "true"), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("dir", OVER_U64), "MALFORMED_LINE", mode)
    _assert_line2(_with_mode("file", "-1"), "MALFORMED_LINE", mode)
    var size = "malformed: field `size`: " + INTEGER
    _assert_line2(_file("a", '"1"', ""), "MALFORMED_LINE", size)
    _assert_line2(_file("a", OVER_U64, ""), "MALFORMED_LINE", size)
    _assert_line2(_file("a", "-1", ""), "MALFORMED_LINE", size)
    _assert_line2(_file("a", "1.0", ""), "MALFORMED_LINE", size)
    var offset = "malformed: field `offset`: " + INTEGER
    _assert_line2(
        _file("a", "1", ',"key":"k","offset":"0"'), "MALFORMED_LINE", offset
    )
    _assert_line2(
        _file("a", "1", ',"key":"k","offset":-1'), "MALFORMED_LINE", offset
    )
    _assert_line2(
        _file("a", "1", ',"key":"k","offset":' + OVER_U64),
        "MALFORMED_LINE",
        offset,
    )


def test_strings_that_are_numbers_are_malformed() raises:
    _assert_line2(
        _file("a", "1", ',"key":5,"offset":0'),
        "MALFORMED_LINE",
        "malformed: field `key`: expected a string",
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420,"size":0,"sha256":5}',
        "MALFORMED_LINE",
        "malformed: field `sha256`: expected a string",
    )
    _assert_line2(
        '{"path":"l","kind":"symlink","target":5}',
        "MALFORMED_LINE",
        "malformed: field `target`: expected a string",
    )


def test_header_format_that_is_not_a_string_is_malformed() raises:
    _assert_header(
        '{"format":1,"version":1}',
        "MALFORMED_LINE",
        "malformed: field `format`: expected a string",
    )


def test_type_faults_come_before_semantic_faults_of_the_line() raises:
    # An empty path and a string mode: the mode's type is refused first.
    _assert_line2(
        '{"path":"","kind":"dir","mode":"x"}',
        "MALFORMED_LINE",
        "malformed: field `mode`: " + INTEGER,
    )
    # An unknown kind and a fractional size.
    _assert_line2(
        '{"path":"a","kind":"fifo","size":1.5}',
        "MALFORMED_LINE",
        "malformed: field `size`: " + INTEGER,
    )
    # A mode over 07777 and a non-string key.
    _assert_line2(
        '{"path":"a","kind":"file","mode":4096,"size":0,"key":1}',
        "MALFORMED_LINE",
        "malformed: field `key`: expected a string",
    )


# --- missing members ---------------------------------------------------------


def test_header_without_format_or_version_is_missing() raises:
    _assert_header('{"version":1}', "MISSING", "header without format")
    _assert_header(
        '{"format":null,"version":1}', "MISSING", "header without format"
    )
    _assert_header(
        '{"format":"tierstore.tree-list"}', "MISSING", "header without version"
    )
    _assert_header(
        '{"format":"tierstore.tree-list","version":null}',
        "MISSING",
        "header without version",
    )
    _assert_header("{}", "MISSING", "header without format")


def test_file_without_mode_size_or_sha256_is_missing() raises:
    _assert_line2(
        '{"path":"a","kind":"file","size":0}', "MISSING", "file without mode"
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":null,"size":0}',
        "MISSING",
        "file without mode",
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420}', "MISSING", "file without size"
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420,"size":null}',
        "MISSING",
        "file without size",
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420,"size":1,"key":"k","offset":0}',
        "MISSING",
        "file without sha256",
    )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420,"size":1,"key":"k","offset":0,'
        + '"sha256":null}',
        "MISSING",
        "file without sha256",
    )


def test_dir_without_mode_and_symlink_without_target_are_missing() raises:
    _assert_line2('{"path":"a","kind":"dir"}', "MISSING", "dir without mode")
    _assert_line2(
        '{"path":"a","kind":"dir","mode":null}', "MISSING", "dir without mode"
    )
    _assert_line2(
        '{"path":"l","kind":"symlink"}', "MISSING", "symlink without target"
    )
    _assert_line2(
        '{"path":"l","kind":"symlink","target":null}',
        "MISSING",
        "symlink without target",
    )


# --- format, version, kind ---------------------------------------------------


def test_other_format_is_refused_quoted() raises:
    _assert_header(
        '{"format":"other","version":1}',
        "UNKNOWN_FORMAT",
        'unknown format "other"',
    )
    _assert_header(
        '{"format":"","version":1}', "UNKNOWN_FORMAT", 'unknown format ""'
    )
    _assert_header(
        '{"format":"Tierstore.tree-list","version":1}',
        "UNKNOWN_FORMAT",
        'unknown format "Tierstore.tree-list"',
    )


def test_format_with_a_quote_is_quoted_with_it_escaped() raises:
    _assert_header(
        '{"format":"a\\"b","version":1}',
        "UNKNOWN_FORMAT",
        'unknown format "a\\"b"',
    )
    _assert_header(
        '{"format":"a\\\\b","version":1}',
        "UNKNOWN_FORMAT",
        'unknown format "a\\\\b"',
    )


def test_version_other_than_the_integer_one_is_unsupported() raises:
    var base = '{"format":"tierstore.tree-list","version":'
    var rest = "unsupported version"
    _assert_header(base + "2}", "UNSUPPORTED_VERSION", rest)
    _assert_header(base + "0}", "UNSUPPORTED_VERSION", rest)
    _assert_header(base + "1.0}", "UNSUPPORTED_VERSION", rest)
    _assert_header(base + '"1"}', "UNSUPPORTED_VERSION", rest)
    _assert_header(base + "true}", "UNSUPPORTED_VERSION", rest)
    _assert_header(base + "[1]}", "UNSUPPORTED_VERSION", rest)


def test_unknown_kind_is_refused_quoted() raises:
    _assert_line2(
        '{"path":"a","kind":"fifo","mode":420}',
        "UNKNOWN_KIND",
        'unknown kind "fifo"',
    )
    _assert_line2(
        '{"path":"a","kind":"File","mode":420,"size":0}',
        "UNKNOWN_KIND",
        'unknown kind "File"',
    )
    _assert_line2(
        '{"path":"a","kind":"","mode":420}', "UNKNOWN_KIND", 'unknown kind ""'
    )


# --- paths and targets -------------------------------------------------------


def test_bad_paths_are_refused_quoted() raises:
    var paths: List[String] = [
        "",
        "/a",
        "a/",
        "a//b",
        ".",
        "..",
        "a/./b",
        "a/../b",
        "./a",
        "a/..",
    ]
    for p in paths:
        _assert_line2(_dir(p), "BAD_PATH", "bad path " + _q(p))


def test_name_with_a_nul_is_a_bad_path() raises:
    _assert_line2(_dir("a\\u0000b"), "BAD_PATH", 'bad path "a\\0b"')
    _assert_line2(_dir("d/a\\u0000"), "BAD_PATH", 'bad path "d/a\\0"')


def test_name_of_256_bytes_is_refused_and_255_is_read() raises:
    var long = _rep("n", 256)
    _assert_line2(_dir(long), "BAD_PATH", "bad path " + _q(long))
    var nested = "d/" + long
    _assert_line2(_dir(nested), "BAD_PATH", "bad path " + _q(nested))
    _assert_accepted(_dir(_rep("n", 255)) + "\n", 1)
    _assert_accepted(_dir("d/" + _rep("n", 255)) + "\n", 1)


def test_multibyte_name_is_measured_in_bytes() raises:
    # 128 two-byte characters are 256 bytes; 127 are 254.
    var wide = _rep("é", 128)
    _assert_line2(_dir(wide), "BAD_PATH", "bad path " + _q(wide))
    _assert_accepted(_dir(_rep("é", 127)) + "\n", 1)


def test_path_of_4097_bytes_is_refused_and_4096_is_read() raises:
    # "a/" 2048 times then "a" is 4097 bytes; "a/" 2047 times then "aa" is 4096.
    var long = _rep("a/", 2048) + "a"
    assert_equal(long.byte_length(), 4097)
    _assert_line2(_dir(long), "BAD_PATH", "bad path " + _q(long))
    var edge = _rep("a/", 2047) + "aa"
    assert_equal(edge.byte_length(), 4096)
    _assert_accepted(_dir(edge) + "\n", 1)


def test_path_is_refused_before_its_kind() raises:
    _assert_line2(
        '{"path":"","kind":"fifo"}', "BAD_PATH", 'bad path ""'
    )


def test_bad_targets_are_refused_naming_the_path() raises:
    var rest = 'bad target of "l"'
    _assert_line2(_link("l", ""), "BAD_TARGET", rest)
    _assert_line2(_link("l", _rep("t", 4097)), "BAD_TARGET", rest)
    _assert_line2(_link("l", "x\\u0000y"), "BAD_TARGET", rest)
    _assert_line2(_link("l", "\\u0000"), "BAD_TARGET", rest)


def test_target_of_4096_bytes_is_read_and_any_text_is_a_target() raises:
    _assert_accepted(_link("l", _rep("t", 4096)) + "\n", 1)
    # Targets are not checked as paths.
    _assert_accepted(
        _link("l", "/abs//..") + "\n" + _link("m", ".") + "\n", 2
    )


# --- modes -------------------------------------------------------------------


def test_mode_above_07777_is_refused_with_the_value_as_read() raises:
    _assert_line2(
        _with_mode("file", "4096"), "BAD_MODE", "bad mode 4096"
    )
    _assert_line2(_with_mode("dir", "4096"), "BAD_MODE", "bad mode 4096")
    _assert_line2(_with_mode("dir", "70000"), "BAD_MODE", "bad mode 70000")
    _assert_line2(
        _with_mode("file", MAX_U64), "BAD_MODE", "bad mode " + MAX_U64
    )
    _assert_line2(
        _with_mode("dir", MAX_U64), "BAD_MODE", "bad mode " + MAX_U64
    )


def test_mode_07777_and_0_are_read() raises:
    var low = _parse(_object(_with_mode("file", "0") + "\n"))
    assert_equal(Int(low.entries[0].mode), 0)
    var dir = _parse(_object(_with_mode("dir", "4095") + "\n"))
    assert_equal(Int(dir.entries[0].mode), 4095)
    var top = _parse(_object(_with_mode("file", "4095") + "\n"))
    assert_equal(Int(top.entries[0].mode), 4095)
    assert_equal(top.entries[0].kind, ListKind.FILE)


# --- digests, sources --------------------------------------------------------


def test_sha256_that_is_not_64_lowercase_hex_is_malformed_digest() raises:
    var rest = "malformed digest"
    var bad: List[String] = [
        _rep("2", 63),
        _rep("2", 65),
        "",
        _rep("A", 64),
        _rep("2", 63) + "g",
        _rep("2", 63) + "F",
        " " + _rep("2", 63),
    ]
    for s in bad:
        _assert_line2(
            '{"path":"a","kind":"file","mode":420,"size":0,"sha256":"'
            + s
            + '"}',
            "MALFORMED_DIGEST",
            rest,
        )
    _assert_line2(
        '{"path":"a","kind":"file","mode":420,"size":1,"key":"k","offset":0,'
        + '"sha256":"'
        + _rep("2", 63)
        + '"}',
        "MALFORMED_DIGEST",
        rest,
    )


def test_file_with_key_or_offset_not_matching_its_size_is_refused() raises:
    var rest = (
        "a file of size 0 has no key or offset, and a larger one has both"
    )
    var f0 = '{"path":"a","kind":"file","mode":420,"size":0'
    _assert_line2(f0 + ',"key":"k"}', "KEY_AND_OFFSET", rest)
    _assert_line2(f0 + ',"offset":0}', "KEY_AND_OFFSET", rest)
    _assert_line2(f0 + ',"key":"k","offset":0}', "KEY_AND_OFFSET", rest)
    _assert_line2(_file("a", "1", ',"key":"k"'), "KEY_AND_OFFSET", rest)
    _assert_line2(_file("a", "1", ',"offset":0'), "KEY_AND_OFFSET", rest)
    _assert_line2(_file("a", "1", ""), "KEY_AND_OFFSET", rest)
    _assert_line2(_file("a", MAX_U64, ""), "KEY_AND_OFFSET", rest)


def test_offset_plus_size_over_u64_is_a_range_overflow() raises:
    var rest = "range overflow"
    _assert_line2(
        _file("a", MAX_U64, ',"key":"k","offset":1'), "RANGE_OVERFLOW", rest
    )
    _assert_line2(
        _file("a", "1", ',"key":"k","offset":' + MAX_U64),
        "RANGE_OVERFLOW",
        rest,
    )
    _assert_line2(
        _file("a", MAX_U64, ',"key":"k","offset":' + MAX_U64),
        "RANGE_OVERFLOW",
        rest,
    )


def test_range_ending_at_u64_max_is_read() raises:
    var list = _parse(
        _object(
            _file("a", MAX_U64, ',"key":"k","offset":0')
            + "\n"
            + _file("b", "1", ',"key":"k","offset":' + String(UInt64.MAX - 1))
            + "\n"
        )
    )
    assert_equal(len(list.entries), 2)
    assert_equal(list.entries[0].size, UInt64.MAX)
    assert_equal(list.entries[0].source.value().offset, UInt64(0))
    assert_equal(list.entries[0].source.value().key, "k")
    assert_equal(list.entries[1].source.value().offset, UInt64.MAX - 1)


def test_null_key_offset_sha256_and_target_are_absent() raises:
    var list = _parse(
        _object(
            '{"path":"a","kind":"file","mode":420,"size":0,"key":null,'
            + '"offset":null,"sha256":null}\n'
            + '{"path":"b","kind":"dir","mode":493,"target":null}\n'
        )
    )
    assert_equal(len(list.entries), 2)
    assert_true(not list.entries[0].source)
    assert_true(not list.entries[0].sha256)
    assert_equal(list.entries[1].kind, ListKind.DIR)
    # A null offset with a key is a key without an offset.
    _assert_line2(
        '{"path":"c","kind":"file","mode":420,"size":3,"key":"k",'
        + '"offset":null,"sha256":"'
        + SHA
        + '"}',
        "KEY_AND_OFFSET",
        "a file of size 0 has no key or offset, and a larger one has both",
    )
    _assert_line2(
        '{"path":"c","kind":"file","mode":420,"size":3,"key":null,'
        + '"offset":0,"sha256":"'
        + SHA
        + '"}',
        "KEY_AND_OFFSET",
        "a file of size 0 has no key or offset, and a larger one has both",
    )


def test_unknown_members_of_any_type_are_ignored() raises:
    var extra = (
        ',"x":{"a":[1,{"b":null}]},"y":[1,"2",null],"z":true,"w":1.5e3,'
        + '"s":"s","n":null,"neg":-1'
    )
    var header = (
        '{"format":"tierstore.tree-list","version":1,"extra":{"k":[1]},'
        + '"flag":false,"note":"n"}\n'
    )
    var text = (
        header
        + '{"path":"d","kind":"dir","mode":493'
        + extra
        + "}\n"
        + '{"path":"d/f","kind":"file","mode":420,"size":2,"key":"k",'
        + '"offset":7,"sha256":"'
        + SHA
        + '"'
        + extra
        + "}\n"
        + '{"path":"l","kind":"symlink","target":"d"'
        + extra
        + "}\n"
    )
    var list = _parse(text)
    assert_equal(len(list.entries), 3)
    assert_equal(list.entries[1].path, "d/f")
    assert_equal(list.entries[1].source.value().offset, UInt64(7))
    assert_equal(list.entries[2].target, "d")


# --- order -------------------------------------------------------------------


def test_same_path_twice_is_a_duplicate() raises:
    _assert_refused(
        _object(_dir("a") + "\n" + _dir("a") + "\n"),
        "DUPLICATE",
        3,
        'tree list line 3: duplicate path "a"',
    )
    _assert_refused(
        _object(_dir("a") + "\n" + _file0("a") + "\n"),
        "DUPLICATE",
        3,
        'tree list line 3: duplicate path "a"',
    )
    _assert_refused(
        _object(_dir("a/b") + "\n" + _link("a/b", "t") + "\n"),
        "DUPLICATE",
        3,
        'tree list line 3: duplicate path "a/b"',
    )


def test_path_before_the_one_it_should_follow_is_unsorted() raises:
    _assert_refused(
        _object(_dir("b") + "\n" + _dir("a") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "a" follows "b"',
    )
    _assert_refused(
        _object(_dir("a") + "\n" + _dir("c") + "\n" + _dir("b") + "\n"),
        "UNSORTED",
        4,
        'tree list line 4: not sorted: "b" follows "c"',
    )
    # Only the line before counts: "a" after "b" after "a" is unsorted, not a
    # duplicate of the first.
    _assert_refused(
        _object(_dir("a") + "\n" + _dir("b") + "\n" + _dir("a") + "\n"),
        "UNSORTED",
        4,
        'tree list line 4: not sorted: "a" follows "b"',
    )


def test_order_is_that_of_the_bytes_of_the_path() raises:
    # '.' (0x2e) sorts before '/' (0x2f).
    _assert_accepted(_dir("a.b") + "\n" + _dir("a/b") + "\n", 2)
    _assert_refused(
        _object(_dir("a/b") + "\n" + _dir("a.b") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "a.b" follows "a/b"',
    )
    # "é" is the bytes c3 a9, after "z" (0x7a).
    _assert_accepted(_dir("z") + "\n" + _dir("é") + "\n", 2)
    _assert_refused(
        _object(_dir("é") + "\n" + _dir("z") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "z" follows "é"',
    )
    # Uppercase sorts before lowercase.
    _assert_accepted(_dir("B") + "\n" + _dir("a") + "\n", 2)
    _assert_refused(
        _object(_dir("a") + "\n" + _dir("B") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "B" follows "a"',
    )
    # A directory before its own children, a prefix before what extends it.
    _assert_accepted(_dir("a") + "\n" + _dir("a/b") + "\n" + _dir("a0") + "\n", 3)
    _assert_refused(
        _object(_dir("a/b") + "\n" + _dir("a") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "a" follows "a/b"',
    )


def test_unsorted_message_quotes_both_paths() raises:
    _assert_refused(
        _object(_dir("b\\tc") + "\n" + _dir("a\\\"") + "\n"),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "a\\"" follows "b\\tc"',
    )


# --- the first fault ---------------------------------------------------------


def test_first_faulty_line_is_the_one_reported() raises:
    # Line 2 has a bad path, line 3 is not JSON.
    _assert_refused(
        _object(_dir("a//b") + "\nnot json\n"),
        "BAD_PATH",
        2,
        'tree list line 2: bad path "a//b"',
    )
    # Line 2 is not JSON, line 3 has an unknown kind.
    var got = _refusal(_object('{"path":\n{"path":"a","kind":"fifo"}\n'))
    if not got:
        raise Error("accepted")
    assert_equal(got.value().index, 2)
    assert_equal(String(got.value().refusal), "MALFORMED_LINE")
    # Line 3 is unsorted, line 4 is malformed and line 5 is a bad mode.
    _assert_refused(
        _object(
            _dir("b")
            + "\n"
            + _dir("a")
            + "\n[1]\n"
            + _with_mode("dir", "4096")
            + "\n"
        ),
        "UNSORTED",
        3,
        'tree list line 3: not sorted: "a" follows "b"',
    )
    # A good first line does not hide a fault of the second.
    _assert_refused(
        _object(_dir("a") + "\n" + _link("b", "") + "\n" + _dir("0") + "\n"),
        "BAD_TARGET",
        3,
        'tree list line 3: bad target of "b"',
    )


def test_bad_header_is_reported_before_the_entries() raises:
    _assert_refused(
        '{"format":"other","version":1}\nnot json\n',
        "UNKNOWN_FORMAT",
        1,
        'tree list line 1: unknown format "other"',
    )
    _assert_refused(
        '{"format":"tierstore.tree-list","version":2}\n' + _dir("") + "\n",
        "UNSUPPORTED_VERSION",
        1,
        "tree list line 1: unsupported version",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

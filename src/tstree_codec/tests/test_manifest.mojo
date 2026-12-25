# =============================================================================
# tstree_codec/tests/test_manifest.mojo — a tree manifest is read to its
# children, or refused by name with tierstore's message.
# =============================================================================
#
#   * komira-ai/tierstore's stored manifest fixture hashes to its pinned
#     digest and reads to its four children; `size()` is its byte length; the
#     same bytes under another digest are refused `DIGEST_MISMATCH`;
#   * a directory, a file (executable, with a source) and a link are read with
#     their attributes; `exec` absent, false and null is false, a null source
#     is none; a directory's size is kept as written; members that are not
#     known are ignored, in the top object, in each kind and in a source;
#   * a manifest of exactly 64 MiB is read, one byte more is refused
#     `MANIFEST_TOO_LARGE` before its digest is looked at;
#   * `MALFORMED`: not JSON, an empty text, trailing bytes, text that is not
#     UTF-8, not an object, a member named twice, no `v`, no `children`,
#     `children` not an array,
#     a child with no kind, a kind that is not a string, a missing or mistyped
#     name, digest, size, target, `exec`, `source`, `source.key` or
#     `source.offset`; a malformed child after an earlier semantic fault is
#     reported first;
#   * `UNSUPPORTED_VERSION` for 2, 0, "1", 1.0, 1.5 and null, judged before
#     the children are looked at; `UNKNOWN_KIND` whatever other members the
#     child has, or lacks;
#   * `UNSUPPORTED_NAME` for "", ".", "..", a `/` and a NUL in a child of
#     every kind, quoted as tierstore writes it; names near them (`...`,
#     whiteouts) are accepted;
#   * `UNSORTED` and `DUPLICATE` by bytes (uppercase first, a prefix first,
#     UTF-8 bytes decide); `MALFORMED_DIGEST` for a directory and a file;
#     `EMPTY_FILE_WITH_SOURCE`; `SOURCE_OVERFLOW` at its exact edge;
#   * the order of the checks within a child: name, digest, empty file with
#     source, source overflow, then order against the child before.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import BlobSource, TreeDigest
from tstree_codec import (
    MAX_MANIFEST_BYTES,
    ManifestKind,
    TreeChild,
    TreeManifest,
    TstreeError,
    parse_manifest,
)


comptime FIXTURE = "src/tstree_codec/tests/fixtures/tree_manifest_v1.json"
comptime FIXTURE_DIGEST = (
    "e5ece36930f22ab106798ba275bfbb69a1d1fd6638f5ac652c792b76226237e3"
)
comptime SHA_A = (
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
)
comptime SHA_1 = (
    "1111111111111111111111111111111111111111111111111111111111111111"
)
comptime SHA_2 = (
    "2222222222222222222222222222222222222222222222222222222222222222"
)
comptime EMPTY_SHA = (
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)
comptime LIMIT = 67108864
comptime U64_MAX = "18446744073709551615"


def _list(text: String) -> List[UInt8]:
    var b = text.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _join(parts: List[String]) -> String:
    var out = String()
    for i in range(len(parts)):
        if i > 0:
            out += ","
        out += parts[i]
    return out^


def _dir(name: String, digest: String) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"dir\",\"sha256\":\""
        + digest
        + "\",\"size\":1}"
    )


def _file(name: String, size: String) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"file\",\"sha256\":\""
        + SHA_A
        + "\",\"size\":"
        + size
        + "}"
    )


def _file_with(name: String, size: String, extra: String) -> String:
    """A file child with one more member, `extra`, written as JSON."""
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"file\",\"sha256\":\""
        + SHA_A
        + "\",\"size\":"
        + size
        + ","
        + extra
        + "}"
    )


def _link(name: String, target: String) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"symlink\",\"target\":\""
        + target
        + "\"}"
    )


def _manifest(children: List[String]) -> String:
    return "{\"v\":1,\"children\":[" + _join(children) + "]}"


def _wrap(child: String) -> String:
    return "{\"v\":1,\"children\":[" + child + "]}"


def _try(text: String) -> Optional[TstreeError]:
    """The error `parse_manifest` raises for `text` under its own digest, or
    none when it is accepted."""
    var bytes = _list(text)
    try:
        _ = parse_manifest(Span(bytes), TreeDigest.of(Span(bytes)))
    except e:
        return e.copy()
    return None


def _assert_refused(
    text: String, refusal: StaticString, message: String
) raises:
    var found = _try(text)
    if not found:
        raise Error("accepted: " + text)
    var err = found.value().copy()
    assert_equal(String(err.refusal), String(refusal), text)
    assert_equal(err.message, message, text)
    assert_equal(err.index, -1, text)
    assert_equal(String(err), message, text)


def _assert_malformed(text: String, detail_has: String) raises:
    """Refused `MALFORMED`: the message begins as tierstore's does and its
    detail names `detail_has`."""
    var found = _try(text)
    if not found:
        raise Error("accepted: " + text)
    var err = found.value().copy()
    assert_equal(String(err.refusal), "MALFORMED", text)
    assert_true(err.message.startswith("malformed manifest: "), err.message)
    assert_true(detail_has in err.message, err.message)
    assert_equal(err.index, -1, text)


def _parse(text: String) raises -> TreeManifest:
    var bytes = _list(text)
    return parse_manifest(Span(bytes), TreeDigest.of(Span(bytes)))


def _is_file(child: TreeChild) -> Bool:
    return child.kind == ManifestKind.FILE


def _manifest_error(
    data: Span[UInt8, _], digest: TreeDigest
) raises -> TstreeError:
    """The refusal of `data` read as a manifest under `digest`; raises if
    the manifest is read."""
    var found = _manifest_fault(data, digest)
    if not found:
        raise Error("test: the manifest was read")
    return found.value().copy()


def _manifest_fault(
    data: Span[UInt8, _], digest: TreeDigest
) -> Optional[TstreeError]:
    try:
        _ = parse_manifest(data, digest)
    except e:
        return e.copy()
    return None


def test_stored_manifest_hashes_to_its_digest_and_reads_to_four_children() raises:
    var bytes = _read(FIXTURE)
    assert_equal(TreeDigest.of(Span(bytes)).hex(), FIXTURE_DIGEST)
    var digest = TreeDigest.from_hex(FIXTURE_DIGEST)
    var manifest = parse_manifest(Span(bytes), digest)
    assert_equal(manifest.size(), UInt64(len(bytes)))
    assert_equal(len(manifest.children), 4)
    var one = TreeDigest.from_hex(SHA_1)
    var two = TreeDigest.from_hex(SHA_2)
    var empty = TreeDigest.from_hex(EMPTY_SHA)
    var source = BlobSource("cas/d/n7/b2/0000000000000041", 524288)
    assert_true(manifest.children[0] == TreeChild.dir("bin", one, 812))
    assert_true(
        manifest.children[1]
        == TreeChild.file("cc", two, 1048576, True, Optional(source))
    )
    assert_true(
        manifest.children[2]
        == TreeChild.file("empty.h", empty, 0, False, None)
    )
    assert_true(manifest.children[3] == TreeChild.symlink("lib", "bin"))
    assert_equal(manifest.children[0].name, "bin")
    assert_true(manifest.children[0].kind == ManifestKind.DIR)
    assert_equal(manifest.children[0].size, UInt64(812))
    assert_equal(manifest.children[1].name, "cc")
    assert_true(_is_file(manifest.children[1]))
    assert_true(manifest.children[1].exec)
    assert_equal(manifest.children[1].source.value().key, source.key)
    assert_equal(manifest.children[1].source.value().offset, UInt64(524288))
    assert_true(not manifest.children[2].exec)
    assert_true(not manifest.children[2].source)
    assert_true(manifest.children[3].kind == ManifestKind.SYMLINK)
    assert_equal(manifest.children[3].target, "bin")


def test_stored_manifest_under_another_digest_is_refused() raises:
    var bytes = _read(FIXTURE)
    var other = TreeDigest.from_hex(String("0") * 64)
    var err = _manifest_error(Span(bytes), other)
    assert_equal(String(err.refusal), "DIGEST_MISMATCH")
    assert_equal(
        err.message,
        "manifest digest mismatch: expected "
        + String("0") * 64
        + ", the bytes hash to "
        + FIXTURE_DIGEST,
    )
    assert_equal(err.index, -1)


def test_digest_mismatch_names_both_digests() raises:
    var text = _manifest(List[String]())
    var bytes = _list(text)
    var other = List[UInt8]()
    other.append(UInt8(111))
    var wrong = TreeDigest.of(Span(other))
    var right = TreeDigest.of(Span(bytes))
    var err = _manifest_error(Span(bytes), wrong)
    assert_equal(String(err.refusal), "DIGEST_MISMATCH")
    assert_equal(
        err.message,
        "manifest digest mismatch: expected "
        + wrong.hex()
        + ", the bytes hash to "
        + right.hex(),
    )
    assert_equal(err.index, -1)


def test_empty_manifest_has_no_children_and_its_size() raises:
    var text = _manifest(List[String]())
    var manifest = _parse(text)
    assert_equal(len(manifest.children), 0)
    assert_equal(manifest.size(), UInt64(len(text.as_bytes())))


def test_every_kind_is_read_with_its_attributes() raises:
    var children: List[String] = [
        _dir("bin", SHA_1),
        _file_with(
            "cc",
            "1048576",
            "\"exec\":true,\"source\":{\"key\":\"k/1\",\"offset\":524288}",
        ),
        _file("empty.h", "0"),
        _link("lib", "bin"),
    ]
    var manifest = _parse(_manifest(children))
    assert_equal(len(manifest.children), 4)
    assert_true(manifest.children[0].kind == ManifestKind.DIR)
    assert_equal(manifest.children[0].digest.hex(), SHA_1)
    assert_equal(manifest.children[0].size, UInt64(1))
    assert_true(manifest.children[1].exec)
    assert_equal(manifest.children[1].digest.hex(), SHA_A)
    assert_equal(manifest.children[1].size, UInt64(1048576))
    assert_equal(manifest.children[1].source.value().key, "k/1")
    assert_equal(manifest.children[1].source.value().offset, UInt64(524288))
    assert_true(not manifest.children[2].exec)
    assert_true(not manifest.children[2].source)
    assert_equal(manifest.children[2].size, UInt64(0))
    assert_equal(manifest.children[3].target, "bin")


def test_exec_is_false_unless_it_is_true() raises:
    var extras: List[String] = [
        "\"x\":0",
        "\"exec\":false",
        "\"exec\":null",
        "\"exec\":true",
    ]
    var want: List[Bool] = [False, False, False, True]
    for i in range(len(extras)):
        var manifest = _parse(_wrap(_file_with("f", "3", extras[i])))
        assert_equal(manifest.children[0].exec, want[i], extras[i])


def test_a_null_source_reads_as_no_source() raises:
    var manifest = _parse(_wrap(_file_with("f", "3", "\"source\":null")))
    assert_true(not manifest.children[0].source)
    var absent = _parse(_wrap(_file("f", "3")))
    assert_true(not absent.children[0].source)


def test_a_directory_size_is_kept_as_written_and_not_checked() raises:
    var zero = "{\"name\":\"d\",\"kind\":\"dir\",\"sha256\":\"" + SHA_1
    var text = _wrap(zero + "\",\"size\":0}")
    assert_equal(_parse(text).children[0].size, UInt64(0))
    text = _wrap(zero + "\",\"size\":" + U64_MAX + "}")
    assert_equal(_parse(text).children[0].size, UInt64.MAX)


def test_members_that_are_not_known_are_ignored_everywhere() raises:
    var children: List[String] = [
        "{\"name\":\"a\",\"kind\":\"dir\",\"sha256\":\""
        + SHA_A
        + "\",\"size\":1,\"acl\":\"x\"}",
        _file_with(
            "b",
            "1",
            "\"mtime\":5,\"source\":{\"key\":\"k\",\"offset\":0,\"pack\":7}",
        ),
        "{\"name\":\"c\",\"kind\":\"symlink\",\"target\":\"a\",\"flags\":[]}",
    ]
    var text = (
        "{\"v\":1,\"future\":{\"a\":[1,2]},\"children\":["
        + _join(children)
        + "]}"
    )
    var manifest = _parse(text)
    assert_equal(len(manifest.children), 3)
    assert_equal(manifest.children[1].source.value().key, "k")


def test_a_manifest_of_exactly_64_mib_is_read_and_one_byte_more_is_refused() raises:
    assert_equal(Int(MAX_MANIFEST_BYTES), LIMIT)
    var bytes = _list(_manifest(List[String]()))
    var head = len(bytes)
    for _ in range(LIMIT - head):
        bytes.append(UInt8(32))
    assert_equal(len(bytes), LIMIT)
    var manifest = parse_manifest(Span(bytes), TreeDigest.of(Span(bytes)))
    assert_equal(manifest.size(), UInt64(LIMIT))
    assert_equal(len(manifest.children), 0)
    # One byte more is refused by its length, whatever digest it is given.
    bytes.append(UInt8(32))
    var unrelated = List[UInt8]()
    unrelated.append(UInt8(1))
    var err = _manifest_error(Span(bytes), TreeDigest.of(Span(unrelated)))
    assert_equal(String(err.refusal), "MANIFEST_TOO_LARGE")
    assert_equal(
        err.message, "manifest too large: 67108865 bytes, at most 67108864"
    )
    assert_equal(err.index, -1)


def test_text_that_is_not_json_is_malformed() raises:
    var bad: List[String] = [
        "",
        "not json",
        "{\"v\":1,\"children\":[]} x",
        "{\"v\":1,\"children\":[]}{\"v\":1,\"children\":[]}",
        "{\"v\":1,\"children\":[",
    ]
    for i in range(len(bad)):
        _assert_malformed(bad[i], "")
    var found = _try("not json")
    assert_true(found.value().message.startswith("malformed manifest: JsonError: "))


def test_bytes_that_are_not_utf8_are_malformed() raises:
    var bytes = _list(_wrap(_link("a", "t")))
    # The name's `a` becomes the byte 0xff, which no UTF-8 text holds.
    var at = 0
    for i in range(len(bytes)):
        if bytes[i] == UInt8(97) and bytes[i - 1] == UInt8(34):
            at = i
            break
    bytes[at] = UInt8(255)
    var err = _manifest_error(Span(bytes), TreeDigest.of(Span(bytes)))
    assert_equal(String(err.refusal), "MALFORMED")
    assert_true(err.message.startswith("malformed manifest: "))
    assert_equal(err.index, -1)


def test_a_value_that_is_not_an_object_is_malformed() raises:
    _assert_refused("[]", "MALFORMED", "malformed manifest: not a JSON object")
    _assert_refused("7", "MALFORMED", "malformed manifest: not a JSON object")
    _assert_refused(
        "\"v\"", "MALFORMED", "malformed manifest: not a JSON object"
    )


def test_a_missing_version_or_children_is_malformed() raises:
    _assert_refused(
        "{\"children\":[]}",
        "MALFORMED",
        "malformed manifest: missing field `v`",
    )
    _assert_refused(
        "{\"v\":1}",
        "MALFORMED",
        "malformed manifest: missing field `children`",
    )


def test_children_that_are_not_an_array_are_malformed() raises:
    var bad: List[String] = ["{}", "\"x\"", "null", "7", "true"]
    for i in range(len(bad)):
        _assert_refused(
            "{\"v\":1,\"children\":" + bad[i] + "}",
            "MALFORMED",
            "malformed manifest: field `children`: expected an array",
        )


def test_a_child_that_is_not_an_object_is_malformed() raises:
    _assert_malformed("{\"v\":1,\"children\":[1]}", "")
    _assert_malformed("{\"v\":1,\"children\":[\"a\"]}", "")
    _assert_malformed("{\"v\":1,\"children\":[[]]}", "")


def test_a_child_with_no_kind_or_a_kind_that_is_no_string_is_malformed() raises:
    _assert_refused(
        _wrap("{\"name\":\"a\"}"),
        "MALFORMED",
        "malformed manifest: missing field `kind`",
    )
    _assert_refused(
        _wrap("{\"name\":\"a\",\"kind\":7}"),
        "MALFORMED",
        "malformed manifest: field `kind`: expected a string",
    )
    _assert_refused(
        _wrap("{\"name\":\"a\",\"kind\":null}"),
        "MALFORMED",
        "malformed manifest: field `kind`: expected a string",
    )


def test_a_child_with_a_missing_member_is_malformed_by_name() raises:
    _assert_refused(
        _wrap("{\"kind\":\"symlink\",\"target\":\"t\"}"),
        "MALFORMED",
        "malformed manifest: missing field `name`",
    )
    _assert_refused(
        _wrap("{\"name\":\"a\",\"kind\":\"dir\",\"sha256\":\"" + SHA_1 + "\"}"),
        "MALFORMED",
        "malformed manifest: missing field `size`",
    )
    _assert_refused(
        _wrap("{\"name\":\"a\",\"kind\":\"symlink\"}"),
        "MALFORMED",
        "malformed manifest: missing field `target`",
    )
    _assert_malformed(
        _wrap("{\"name\":\"a\",\"kind\":\"file\",\"size\":1}"), "sha256"
    )


def test_a_member_named_twice_is_malformed_by_name() raises:
    _assert_refused(
        _wrap(_file_with("a", "3", "\"size\":4")),
        "MALFORMED",
        "malformed manifest: duplicate field `size`",
    )
    _assert_refused(
        "{\"v\":1,\"v\":1,\"children\":[]}",
        "MALFORMED",
        "malformed manifest: duplicate field `v`",
    )


def test_a_member_of_the_wrong_type_is_malformed_by_name() raises:
    _assert_refused(
        _wrap(
            "{\"name\":\"a\",\"kind\":\"file\",\"sha256\":5,\"size\":1}"
        ),
        "MALFORMED",
        "malformed manifest: field `sha256`: expected a string",
    )
    _assert_refused(
        _wrap(_file_with("a", "1", "\"exec\":\"yes\"")),
        "MALFORMED",
        "malformed manifest: field `exec`: expected a bool",
    )
    _assert_refused(
        _wrap(_file_with("a", "1", "\"source\":5")),
        "MALFORMED",
        "malformed manifest: field `source`: expected an object",
    )
    _assert_malformed(_wrap("{\"name\":5,\"kind\":\"symlink\",\"target\":\"t\"}"), "name")
    _assert_malformed(
        _wrap("{\"name\":\"a\",\"kind\":\"symlink\",\"target\":3}"), "target"
    )


def test_a_size_that_is_no_unsigned_integer_is_malformed() raises:
    var sizes: List[String] = [
        "\"3\"",
        "-1",
        "1.5",
        "1e3",
        "null",
        "true",
        "18446744073709551616",
    ]
    for i in range(len(sizes)):
        _assert_malformed(_wrap(_file("a", sizes[i])), "size")
        _assert_malformed(
            _wrap(
                "{\"name\":\"a\",\"kind\":\"dir\",\"sha256\":\""
                + SHA_1
                + "\",\"size\":"
                + sizes[i]
                + "}"
            ),
            "size",
        )


def test_a_source_with_a_bad_key_or_offset_is_malformed() raises:
    _assert_malformed(
        _wrap(_file_with("a", "1", "\"source\":{\"key\":\"k\",\"offset\":\"0\"}")),
        "offset",
    )
    _assert_malformed(
        _wrap(_file_with("a", "1", "\"source\":{\"key\":\"k\",\"offset\":-1}")),
        "offset",
    )
    _assert_malformed(
        _wrap(_file_with("a", "1", "\"source\":{\"key\":\"k\"}")), "offset"
    )
    _assert_malformed(
        _wrap(_file_with("a", "1", "\"source\":{\"offset\":0}")), "key"
    )
    _assert_malformed(
        _wrap(_file_with("a", "1", "\"source\":{\"key\":3,\"offset\":0}")), "key"
    )


def test_a_malformed_later_child_is_reported_before_an_earlier_semantic_fault() raises:
    var children: List[String] = [
        _link("..", "t"),
        "{\"name\":\"b\"}",
    ]
    _assert_refused(
        _manifest(children),
        "MALFORMED",
        "malformed manifest: missing field `kind`",
    )
    children = [_link("b", "t"), _link("a", "t"), "{\"name\":\"c\",\"kind\":9}"]
    _assert_refused(
        _manifest(children),
        "MALFORMED",
        "malformed manifest: field `kind`: expected a string",
    )


def test_a_version_other_than_the_integer_1_is_refused_by_name() raises:
    var bad: List[String] = [
        "{\"v\":2,\"children\":[{\"name\":\"a\",\"kind\":\"newkind\"}]}",
        "{\"v\":2,\"entries\":\"another shape\"}",
        "{\"v\":0,\"children\":[]}",
        "{\"v\":\"1\",\"children\":[]}",
        "{\"v\":1.0,\"children\":[]}",
        "{\"v\":1.5,\"children\":[]}",
        "{\"v\":null,\"children\":[]}",
        "{\"v\":true,\"children\":[]}",
        "{\"v\":[1],\"children\":[]}",
    ]
    for i in range(len(bad)):
        _assert_refused(bad[i], "UNSUPPORTED_VERSION", "unsupported manifest version")


def test_an_unknown_kind_is_refused_whatever_else_the_child_has() raises:
    var bad: List[String] = [
        "{\"name\":\"a\",\"kind\":\"device\",\"major\":1}",
        "{\"name\":\"a\",\"kind\":\"hardlink\",\"size\":\"big\",\"target\":3}",
        "{\"kind\":\"fifo\"}",
        "{\"name\":\"a\",\"kind\":\"\"}",
        "{\"name\":\"a\",\"kind\":\"DIR\"}",
    ]
    for i in range(len(bad)):
        _assert_refused(_wrap(bad[i]), "UNKNOWN_KIND", "unsupported entry kind")


def test_a_name_that_cannot_be_an_entry_is_refused_in_every_kind() raises:
    # JSON as written, and the name as tierstore quotes it in a message.
    var json: List[String] = [
        "",
        ".",
        "..",
        "a/b",
        "/",
        "a/",
        "a\\u0000b",
        "\\u0000",
    ]
    var shown: List[String] = [
        "\"\"",
        "\".\"",
        "\"..\"",
        "\"a/b\"",
        "\"/\"",
        "\"a/\"",
        "\"a\\0b\"",
        "\"\\0\"",
    ]
    for i in range(len(json)):
        var children: List[String] = [
            _dir(json[i], SHA_1),
            _file(json[i], "1"),
            _link(json[i], "t"),
        ]
        for k in range(len(children)):
            _assert_refused(
                _wrap(children[k]),
                "UNSUPPORTED_NAME",
                "unsupported entry name " + shown[i],
                )


def test_names_near_the_forbidden_ones_are_accepted() raises:
    # In byte order: `...`, `.w`, `.wh`, whiteouts, `a b`, `a\b`, `~`, `é`.
    var names: List[String] = [
        "...",
        ".w",
        ".wh",
        ".wh.",
        ".wh..wh..opq",
        ".wh.ssl",
        ".whx",
        "a b",
        "a\\\\b",
        "~",
        "é",
    ]
    var children = List[String]()
    for i in range(len(names)):
        children.append(_link(names[i], "t"))
    var manifest = _parse(_manifest(children))
    assert_equal(len(manifest.children), 11)
    assert_equal(manifest.children[4].name, ".wh..wh..opq")
    assert_equal(manifest.children[8].name, "a\\b")
    assert_equal(manifest.children[10].name, "é")


def test_whiteout_names_are_entries_of_every_kind() raises:
    var children: List[String] = [
        _dir(".wh..wh..opq", SHA_1),
        _file(".wh.ssl", "0"),
        _link(".wh.x", "t"),
    ]
    var manifest = _parse(_manifest(children))
    assert_equal(len(manifest.children), 3)
    assert_equal(manifest.children[0].name, ".wh..wh..opq")
    assert_true(manifest.children[0].kind == ManifestKind.DIR)
    assert_equal(manifest.children[1].name, ".wh.ssl")
    assert_true(_is_file(manifest.children[1]))
    assert_equal(manifest.children[2].name, ".wh.x")
    assert_true(manifest.children[2].kind == ManifestKind.SYMLINK)


def test_a_child_that_sorts_before_the_one_ahead_is_refused_unsorted() raises:
    var children: List[String] = [_link("b", "t"), _link("a", "t")]
    _assert_refused(
        _manifest(children),
        "UNSORTED",
        "entries not sorted by name: \"a\" follows \"b\"",
    )
    # A repeat that is not next to its first is out of order, not a duplicate.
    children = [_link("a", "t"), _link("b", "t"), _link("a", "t")]
    _assert_refused(
        _manifest(children),
        "UNSORTED",
        "entries not sorted by name: \"a\" follows \"b\"",
    )


def test_a_repeated_name_next_to_its_first_is_refused_duplicate() raises:
    var children: List[String] = [_link("a", "t"), _file("a", "1")]
    _assert_refused(
        _manifest(children), "DUPLICATE", "duplicate entry name \"a\""
    )
    children = [_dir("a", SHA_1), _dir("a", SHA_1)]
    _assert_refused(
        _manifest(children), "DUPLICATE", "duplicate entry name \"a\""
    )


def test_order_is_by_bytes_not_by_characters() raises:
    var children: List[String] = [
        _link("B", "t"),
        _link("a", "t"),
        _link("a.b", "t"),
        _link("ab", "t"),
        _link("é", "t"),
    ]
    assert_equal(len(_parse(_manifest(children)).children), 5)
    children = [_link("a", "t"), _link("B", "t")]
    _assert_refused(
        _manifest(children),
        "UNSORTED",
        "entries not sorted by name: \"B\" follows \"a\"",
    )
    # U+FF5E (EF BD 9E) then U+10000 (F0 90 80 80): ascending by UTF-8 bytes,
    # where UTF-16 code units would put the second first.
    children = [_link("～", "t"), _link("𐀀", "t")]
    assert_equal(len(_parse(_manifest(children)).children), 2)
    children = [_link("𐀀", "t"), _link("～", "t")]
    _assert_refused(
        _manifest(children),
        "UNSORTED",
        "entries not sorted by name: \"～\" follows \"𐀀\"",
    )


def test_a_digest_that_is_not_64_lowercase_hex_is_refused_in_dir_and_file() raises:
    var bad: List[String] = [
        "",
        "aa",
        String("A") * 64,
        String("g") * 64,
        String("a") * 63,
        String("a") * 65,
        String("a") * 62 + "é",
    ]
    for i in range(len(bad)):
        var dir = (
            "{\"name\":\"x\",\"kind\":\"dir\",\"sha256\":\""
            + bad[i]
            + "\",\"size\":1}"
        )
        var file = (
            "{\"name\":\"x\",\"kind\":\"file\",\"sha256\":\""
            + bad[i]
            + "\",\"size\":1}"
        )
        _assert_refused(
            _wrap(dir), "MALFORMED_DIGEST", "malformed digest of entry \"x\""
        )
        _assert_refused(
            _wrap(file), "MALFORMED_DIGEST", "malformed digest of entry \"x\""
        )


def test_an_empty_file_with_a_source_is_refused() raises:
    var source = "\"source\":{\"key\":\"k\",\"offset\":0}"
    _assert_refused(
        _wrap(_file_with("f", "0", source)),
        "EMPTY_FILE_WITH_SOURCE",
        "file \"f\" has size 0 and a source",
    )
    assert_equal(len(_parse(_wrap(_file_with("f", "1", source))).children), 1)


def test_a_source_that_runs_past_2_to_the_64_is_refused_at_the_edge() raises:
    var past = "runs past 2^64"
    _assert_refused(
        _wrap(
            _file_with(
                "f",
                "1",
                "\"source\":{\"key\":\"k\",\"offset\":" + U64_MAX + "}",
            )
        ),
        "SOURCE_OVERFLOW",
        "source of file \"f\" " + past,
    )
    _assert_refused(
        _wrap(
            _file_with(
                "f", U64_MAX, "\"source\":{\"key\":\"k\",\"offset\":1}"
            )
        ),
        "SOURCE_OVERFLOW",
        "source of file \"f\" " + past,
    )
    var at_edge = _parse(
        _wrap(
            _file_with(
                "f", U64_MAX, "\"source\":{\"key\":\"k\",\"offset\":0}"
            )
        )
    )
    assert_equal(at_edge.children[0].size, UInt64.MAX)
    assert_equal(at_edge.children[0].source.value().offset, UInt64(0))
    var last = _parse(
        _wrap(
            _file_with(
                "f",
                "1",
                "\"source\":{\"key\":\"k\",\"offset\":18446744073709551614}",
            )
        )
    )
    assert_equal(last.children[0].source.value().offset, UInt64.MAX - 1)


def test_a_name_is_checked_before_a_digest() raises:
    var child = (
        "{\"name\":\"\",\"kind\":\"dir\",\"sha256\":\"zz\",\"size\":1}"
    )
    _assert_refused(
        _wrap(child), "UNSUPPORTED_NAME", "unsupported entry name \"\""
    )


def test_a_digest_is_checked_before_an_empty_file_with_a_source() raises:
    var child = (
        "{\"name\":\"f\",\"kind\":\"file\",\"sha256\":\"zz\",\"size\":0,"
        "\"source\":{\"key\":\"k\",\"offset\":0}}"
    )
    _assert_refused(
        _wrap(child), "MALFORMED_DIGEST", "malformed digest of entry \"f\""
    )


def test_a_child_is_checked_whole_before_the_next_is_looked_at() raises:
    var bad_digest = (
        "{\"name\":\"a\",\"kind\":\"dir\",\"sha256\":\"zz\",\"size\":1}"
    )
    var children: List[String] = [bad_digest, _link("c", "t"), _link("b", "t")]
    _assert_refused(
        _manifest(children),
        "MALFORMED_DIGEST",
        "malformed digest of entry \"a\"",
    )
    children = [_link("c", "t"), _link("b", "t"), _link("", "t")]
    _assert_refused(
        _manifest(children),
        "UNSORTED",
        "entries not sorted by name: \"b\" follows \"c\"",
    )


def test_a_name_in_a_message_is_quoted_as_tierstore_writes_it() raises:
    var children: List[String] = [
        _link("a\\\"b", "t"),
        _link("a\\\"b", "t"),
    ]
    _assert_refused(
        _manifest(children),
        "DUPLICATE",
        "duplicate entry name \"a\\\"b\"",
    )
    children = [_link("a\\\\b", "t"), _link("a\\\\b", "t")]
    _assert_refused(
        _manifest(children),
        "DUPLICATE",
        "duplicate entry name \"a\\\\b\"",
    )
    children = [_link("a\\tb", "t"), _link("a\\tb", "t")]
    _assert_refused(
        _manifest(children),
        "DUPLICATE",
        "duplicate entry name \"a\\tb\"",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

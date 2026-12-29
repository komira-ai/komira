# =============================================================================
# tstree_codec/tests/test_list_v1_fixtures.mojo — tierstore's version 1 tree
# list fixtures are read to their entries and written back byte for byte.
# =============================================================================
#
# The fixtures are copies of komira-ai/tierstore's
# `crates/tierstore/tests/stored_formats/fixtures/tree_list_v1.jsonl`,
# `tree_list_v1_newer.jsonl` and `tree_manifest_v1.json`
# (tests/fixtures/README.md names each origin and SHA-256). Each test holds:
#   * the v1 fixture hashes to its pinned digest and is stored under
#     `cas/l/<digest>`;
#   * it reads to its five entries (an executable file with a source and a
#     digest, an empty file, a link, a whole object, a sticky directory), and
#     those entries encode to exactly the fixture's bytes;
#   * the newer fixture (members this reader does not know) hashes to its
#     pinned digest and reads to the same entries;
#   * a tree manifest is refused as a list at line 1 (`MISSING`, a header
#     without a format), and a list is refused as a manifest (`MALFORMED`);
#   * the entries of the list build, through tstr_codec, to a tree whose files
#     and records are the ones the paths imply, the same tree for the newer
#     fixture;
#   * `tree_list_digest` reads the digest of a `cas/l/<64 lowercase hex>` key
#     and gives none for another prefix, upper-case hex, 63 or 65 digits, or
#     a key with anything after the digits.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import BlobSource, NewKind, TreeDigest, TreeLimits, build_tree
from tstree_codec import (
    ListEntry,
    ListKind,
    TreeList,
    TstreeError,
    parse_manifest,
    parse_tree_list,
    tree_list_digest,
    tree_list_key,
)


comptime V1_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime NEWER_PATH = "src/tstree_codec/tests/fixtures/tree_list_v1_newer.jsonl"
comptime MANIFEST_PATH = "src/tstree_codec/tests/fixtures/tree_manifest_v1.json"
comptime V1_DIGEST = (
    "023648314980adbd93d7c8645877befef1fe92c36b0cd3cc61d84ec2e31f1c40"
)
comptime NEWER_DIGEST = (
    "5bca3ac6856eea5726d3bb6cc39ea9d5f428d206dd9c2a4b9a8ee8bdb6b7d3e2"
)


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _digest(text: String) raises -> TreeDigest:
    return TreeDigest.from_hex(text)


def _repeat(unit: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += unit
    return out^


def _upper(text: String) -> String:
    """`text` with each ASCII lower-case letter in upper case."""
    var out = String()
    for c in text.as_bytes():
        if c >= 97 and c <= 122:
            out += chr(Int(c) - 32)
        else:
            out += chr(Int(c))
    return out^


def _entries() raises -> List[ListEntry]:
    """The entries of both fixtures, in the order the fixtures list them."""
    var out = List[ListEntry]()
    out.append(
        ListEntry.file(
            "bin/cc",
            0o755,
            1048576,
            BlobSource("out/a1/0", 524288),
            _digest(_repeat("2", 64)),
        )
    )
    out.append(ListEntry.file("include/empty.h", 0o644, 0))
    out.append(ListEntry.symlink("lib", "bin"))
    out.append(
        ListEntry.file(
            "share/doc.txt",
            0o644,
            12,
            BlobSource("cas/l/" + _repeat("3", 64), 0),
            _digest(_repeat("4", 64)),
        )
    )
    out.append(ListEntry.dir("tmp", 0o1777))
    return out^


def _parse(bytes: List[UInt8]) raises -> TreeList:
    try:
        return parse_tree_list(Span(bytes), TreeDigest.of(Span(bytes)))
    except e:
        raise Error("refused: " + String(e))


def _list_refusal(bytes: List[UInt8]) raises -> TstreeError:
    """The error `parse_tree_list` raises for `bytes`, given their own
    digest."""
    try:
        _ = parse_tree_list(Span(bytes), TreeDigest.of(Span(bytes)))
    except e:
        return e.copy()
    raise Error("the list was accepted")


def _manifest_refusal(bytes: List[UInt8]) raises -> TstreeError:
    try:
        _ = parse_manifest(Span(bytes), TreeDigest.of(Span(bytes)))
    except e:
        return e.copy()
    raise Error("the manifest was accepted")


def _assert_same_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            Int(got[i]), Int(want[i]), what + ": byte at offset " + String(i)
        )


def test_v1_fixture_hashes_to_its_digest_and_is_stored_under_it() raises:
    var v1 = _read(V1_PATH)
    assert_equal(TreeDigest.of(Span(v1)).hex(), V1_DIGEST)
    assert_equal(tree_list_key(Span(v1)), "cas/l/" + String(V1_DIGEST))


def test_v1_fixture_reads_to_its_five_entries() raises:
    var v1 = _read(V1_PATH)
    var list = _parse(v1)
    assert_equal(len(list.entries), 5)
    var paths: List[String] = [
        "bin/cc",
        "include/empty.h",
        "lib",
        "share/doc.txt",
        "tmp",
    ]
    for i in range(5):
        assert_equal(list.entries[i].path, paths[i])
    assert_true(list.entries[0].kind == ListKind.FILE)
    assert_equal(Int(list.entries[0].mode), 0o755)
    assert_equal(Int(list.entries[0].size), 1048576)
    assert_equal(list.entries[0].source.value().key, "out/a1/0")
    assert_equal(Int(list.entries[0].source.value().offset), 524288)
    assert_equal(list.entries[0].sha256.value().hex(), _repeat("2", 64))
    assert_equal(Int(list.entries[1].size), 0)
    assert_false(Bool(list.entries[1].source))
    assert_false(Bool(list.entries[1].sha256))
    assert_true(list.entries[2].kind == ListKind.SYMLINK)
    assert_equal(list.entries[2].target, "bin")
    assert_equal(
        list.entries[3].source.value().key, "cas/l/" + _repeat("3", 64)
    )
    assert_true(list.entries[4].kind == ListKind.DIR)
    assert_equal(Int(list.entries[4].mode), 0o1777)
    assert_true(list == TreeList(_entries()))


def test_v1_fixture_is_written_back_byte_for_byte() raises:
    var v1 = _read(V1_PATH)
    var list = _parse(v1)
    _assert_same_bytes(list.encode(), v1, "encode of the parsed fixture")
    _assert_same_bytes(TreeList(_entries()).encode(), v1, "encode of entries")


def test_newer_v1_list_with_unknown_members_reads_to_the_same_entries() raises:
    var newer = _read(NEWER_PATH)
    assert_equal(TreeDigest.of(Span(newer)).hex(), NEWER_DIGEST)
    var list = _parse(newer)
    assert_true(list == TreeList(_entries()))
    var v1 = _read(V1_PATH)
    _assert_same_bytes(list.encode(), v1, "encode of the newer list")


def test_tree_manifest_is_refused_as_a_tree_list_at_line_one() raises:
    var manifest = _read(MANIFEST_PATH)
    var err = _list_refusal(manifest)
    assert_equal(String(err.refusal), "MISSING")
    assert_equal(err.message, "tree list line 1: header without format")
    assert_equal(err.index, 1)


def test_tree_list_is_refused_as_a_manifest_as_malformed() raises:
    var v1 = _read(V1_PATH)
    var err = _manifest_refusal(v1)
    assert_equal(String(err.refusal), "MALFORMED")
    assert_true(err.message.startswith("malformed manifest: "), err.message)
    assert_equal(err.index, -1)


def test_v1_entries_build_to_a_tree_of_their_files_and_directories() raises:
    var v1 = _read(V1_PATH)
    var built = build_tree(
        None, _parse(v1).into_entries(), TreeLimits()
    )
    # Files, sorted by path, with their sources; the link and `tmp` are no files.
    assert_equal(len(built.files), 3)
    assert_equal(built.files[0].path, "bin/cc")
    assert_equal(Int(built.files[0].size), 1048576)
    assert_equal(built.files[0].source.value().key, "out/a1/0")
    assert_equal(built.files[1].path, "include/empty.h")
    assert_equal(Int(built.files[1].size), 0)
    assert_false(Bool(built.files[1].source))
    # The empty file's digest is the SHA-256 of no bytes.
    assert_equal(
        built.files[1].sha256.hex(),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    )
    assert_equal(built.files[2].path, "share/doc.txt")
    # The directories bin, include, share and tmp, and the root last.
    assert_equal(len(built.records), 5)
    assert_equal(built.records[4].digest.hex(), built.root.hex())


def test_newer_v1_list_builds_the_same_tree_as_the_v1_list() raises:
    var v1 = _read(V1_PATH)
    var newer = _read(NEWER_PATH)
    var a = build_tree(None, _parse(v1).into_entries(), TreeLimits())
    var b = build_tree(None, _parse(newer).into_entries(), TreeLimits())
    assert_equal(a.root.hex(), b.root.hex())
    assert_equal(len(a.records), len(b.records))


def test_v1_entries_carry_their_modes_into_the_request() raises:
    var entries = TreeList(_entries()).into_entries()
    assert_equal(len(entries), 5)
    assert_true(entries[0].kind == NewKind.FILE)
    assert_equal(Int(entries[0].mode.value()), 0o755)
    assert_true(entries[2].kind == NewKind.SYMLINK)
    assert_equal(entries[2].target, "bin")
    assert_true(entries[4].kind == NewKind.DIR)
    assert_equal(Int(entries[4].mode.value()), 0o1777)


def test_tree_list_digest_reads_the_key_of_the_fixture() raises:
    var v1 = _read(V1_PATH)
    var key = tree_list_key(Span(v1))
    var got = tree_list_digest(key)
    assert_true(Bool(got))
    assert_equal(got.value().hex(), V1_DIGEST)
    assert_true(got.value() == TreeDigest.of(Span(v1)))


def test_tree_list_digest_is_none_for_a_key_that_is_not_a_list_key() raises:
    var hex = String(V1_DIGEST)
    assert_false(Bool(tree_list_digest("cas/m/" + hex)))
    assert_false(Bool(tree_list_digest("cas/l2/" + hex)))
    assert_false(Bool(tree_list_digest(hex)))
    assert_false(Bool(tree_list_digest("")))
    assert_false(Bool(tree_list_digest("cas/l/")))
    assert_false(Bool(tree_list_digest("cas/l/" + _upper(hex))))
    assert_false(Bool(tree_list_digest("cas/l/" + String(hex[byte=0:63]))))
    assert_false(Bool(tree_list_digest("cas/l/" + hex + "0")))
    assert_false(Bool(tree_list_digest("cas/l/" + hex + "/")))
    assert_false(Bool(tree_list_digest(" cas/l/" + hex)))
    assert_false(Bool(tree_list_digest("cas/l/" + _repeat("g", 64))))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

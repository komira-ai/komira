# =============================================================================
# tstr_codec/tests/test_build_fixture_tree.mojo — the builder makes
# tierstore's version 1 fixture tree: its digest and its two records, byte
# for byte.
# =============================================================================
#
# The fixtures are copies of tierstore's `tree_record_v1_root.bin` and
# `tree_record_v1_child.bin`; tests/fixtures/README.md names their origin and
# SHA-256. The tree they hold is a root (mode 0755) with the directory `bin`
# (mode 01777, holding the file `a.txt`), the files `cc`, `empty.h` and `su`
# and the symbolic link `lib`. Each test holds that:
#   * the copies are tierstore's bytes: each hashes to its pinned SHA-256,
#     which is also the digest of the record it is;
#   * a request for that tree, its entries in tierstore's test's order with a
#     source on one file, builds the child's record and then the root's, each
#     equal to its fixture byte for byte, and the root's digest names the
#     tree;
#   * every one of the 720 orders of those six entries builds the same tree;
#   * `bin` sent as a tree entry by the child's digest builds the same root,
#     with only the root's record made here;
#   * the default modes written out (0644, 0755 and the root's 0755) build the
#     same tree, and any other root mode does not.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import (
    BlobSource,
    BuiltFile,
    BuiltTree,
    FolderRecord,
    NewEntry,
    TreeDigest,
    TreeLimits,
    build_tree,
)


comptime ROOT_PATH = "src/tstr_codec/tests/fixtures/tree_record_v1_root.bin"
comptime CHILD_PATH = "src/tstr_codec/tests/fixtures/tree_record_v1_child.bin"
comptime ROOT_DIGEST = (
    "704da45d28e77b0205d40810455f478caa92ca0b7d31271b49c0794ae901d899"
)
comptime CHILD_DIGEST = (
    "2713448e8faaa0c012486a0b2546a74aabff7052a8d1b2cc71e423e574c0100a"
)


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _repeat(byte_hex: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += byte_hex
    return out^


def _sha(text: String) -> TreeDigest:
    return TreeDigest.of(text.as_bytes())


def _entries() raises -> List[NewEntry]:
    """The request of tierstore's test for the fixture tree, in its order:
    the link, `su` with a source, `empty.h` and `cc`, then `bin/a.txt` before
    the entry that gives `bin` its mode."""
    var out = List[NewEntry]()
    out.append(NewEntry.symlink("lib", "bin"))
    out.append(
        NewEntry.file(
            "su",
            TreeDigest.from_hex(_repeat("33", 32)),
            16,
            mode=UInt16(0o4755),
            source=BlobSource("cas/d/n7/b2/0000000000000041", 524_288),
        )
    )
    out.append(NewEntry.file("empty.h", _sha(""), 0))
    out.append(
        NewEntry.file(
            "cc",
            TreeDigest.from_hex(_repeat("22", 32)),
            1_048_576,
            mode=UInt16(0o755),
        )
    )
    out.append(NewEntry.file("bin/a.txt", _sha("abc"), 3))
    out.append(NewEntry.dir("bin", mode=UInt16(0o1777)))
    return out^


def _build(entries: List[NewEntry]) raises -> BuiltTree:
    return build_tree(None, entries, TreeLimits())


def _assert_same_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    """Every byte equal, naming the first offset that differs."""
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            Int(got[i]), Int(want[i]), what + ": byte at offset " + String(i)
        )


def test_fixture_copies_hash_to_their_pinned_digests() raises:
    var root = _read(ROOT_PATH)
    var child = _read(CHILD_PATH)
    assert_equal(len(root), 178)
    assert_equal(len(child), 50)
    assert_equal(TreeDigest.of(Span(root)).hex(), ROOT_DIGEST)
    assert_equal(TreeDigest.of(Span(child)).hex(), CHILD_DIGEST)
    assert_equal(FolderRecord.decode(Span(root)).digest().hex(), ROOT_DIGEST)
    assert_equal(FolderRecord.decode(Span(child)).digest().hex(), CHILD_DIGEST)


def test_request_builds_the_fixture_records_byte_for_byte() raises:
    var root = _read(ROOT_PATH)
    var child = _read(CHILD_PATH)
    var built = _build(_entries())
    assert_equal(built.root.hex(), ROOT_DIGEST)
    assert_equal(len(built.records), 2)
    assert_equal(built.records[0].digest.hex(), CHILD_DIGEST)
    assert_equal(built.records[1].digest.hex(), ROOT_DIGEST)
    _assert_same_bytes(built.records[0].record.encode(), child, "child")
    _assert_same_bytes(built.records[1].record.encode(), root, "root")
    assert_true(built.records[1].record == FolderRecord.decode(Span(root)))
    assert_true(built.records[0].record == FolderRecord.decode(Span(child)))
    # The files, by path, bytewise; the source is kept for the fetch.
    assert_equal(len(built.files), 4)
    assert_equal(built.files[0].path, "bin/a.txt")
    assert_equal(built.files[1].path, "cc")
    assert_equal(built.files[2].path, "empty.h")
    assert_true(
        built.files[3]
        == BuiltFile(
            "su",
            TreeDigest.from_hex(_repeat("33", 32)),
            16,
            BlobSource("cas/d/n7/b2/0000000000000041", 524_288),
        )
    )
    assert_false(Bool(built.files[1].source))


def _permutations(n: Int) -> List[List[Int]]:
    """Every order of 0 to n-1."""
    var out = List[List[Int]]()
    if n == 0:
        out.append(List[Int]())
        return out^
    var shorter = _permutations(n - 1)
    for i in range(len(shorter)):
        for at in range(n):
            var order = List[Int]()
            for k in range(at):
                order.append(shorter[i][k])
            order.append(n - 1)
            for k in range(at, n - 1):
                order.append(shorter[i][k])
            out.append(order^)
    return out^


def test_every_order_of_the_entries_builds_the_fixture_tree() raises:
    var entries = _entries()
    var orders = _permutations(len(entries))
    assert_equal(len(orders), 720)
    for i in range(len(orders)):
        var shuffled = List[NewEntry]()
        for k in range(len(entries)):
            shuffled.append(entries[orders[i][k]].copy())
        var built = _build(shuffled)
        assert_equal(built.root.hex(), ROOT_DIGEST, "order " + String(i))
        assert_equal(built.records[0].digest.hex(), CHILD_DIGEST)
        assert_equal(len(built.records), 2)


def test_bin_as_a_tree_entry_builds_the_same_root() raises:
    var root = _read(ROOT_PATH)
    var entries = List[NewEntry]()
    entries.append(NewEntry.tree("bin", TreeDigest.from_hex(CHILD_DIGEST)))
    var all = _entries()
    for i in range(len(all)):
        if not all[i].path.startswith("bin"):
            entries.append(all[i].copy())
    var built = _build(entries)
    assert_equal(built.root.hex(), ROOT_DIGEST)
    assert_equal(len(built.records), 1)
    _assert_same_bytes(built.records[0].record.encode(), root, "root")
    assert_equal(len(built.files), 3)


def test_default_modes_written_out_build_the_same_tree() raises:
    var entries = List[NewEntry]()
    entries.append(NewEntry.symlink("lib", "bin"))
    entries.append(
        NewEntry.file(
            "su",
            TreeDigest.from_hex(_repeat("33", 32)),
            16,
            mode=UInt16(0o4755),
        )
    )
    entries.append(NewEntry.file("empty.h", _sha(""), 0, mode=UInt16(0o644)))
    entries.append(
        NewEntry.file(
            "cc",
            TreeDigest.from_hex(_repeat("22", 32)),
            1_048_576,
            mode=UInt16(0o755),
        )
    )
    entries.append(NewEntry.dir("bin", mode=UInt16(0o1777)))
    entries.append(NewEntry.file("bin/a.txt", _sha("abc"), 3, mode=UInt16(0o644)))
    var written = build_tree(UInt16(0o755), entries, TreeLimits())
    assert_equal(written.root.hex(), ROOT_DIGEST)
    var other = build_tree(UInt16(0o700), entries, TreeLimits())
    assert_true(other.root != written.root)
    assert_equal(Int(other.records[1].record.mode()), 0o700)
    assert_equal(other.records[0].digest.hex(), CHILD_DIGEST)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

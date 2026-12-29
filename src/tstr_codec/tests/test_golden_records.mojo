# =============================================================================
# tstr_codec/tests/test_golden_records.mojo — tierstore's version 1 folder
# records, byte for byte.
# =============================================================================
#
# The bytes are tierstore's fixtures `tree_record_v1_root.bin` and
# `tree_record_v1_child.bin` (`crates/tierstore/tests/stored_formats/fixtures/`
# of komira-ai/tierstore), written here as hex, with the digests tierstore pins
# for them. Each test holds that:
#   * each fixture hashes to its pinned digest;
#   * each decodes to the directory tierstore's own test states (the root:
#     mode 0755 with the dir `bin`, the files `cc`, `empty.h` and `su`, the
#     symlink `lib`; the child: mode 01777 with the file `a.txt`);
#   * that directory, built here, encodes to the same bytes, every one of them,
#     and its digest is the pinned one;
#   * the root names the child by the child's digest, so the two are one tree.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import (
    ChildKind,
    FolderChild,
    FolderRecord,
    TreeDigest,
)


comptime ROOT_HEX = (
    "545354520101ed05020362696e2713448e8faaa0c012486a0b2546a74aabff70"
    "52a8d1b2cc71e423e574c0100a0102636301ed80804022222222222222222222"
    "222222222222222222222222222222222222222222220107656d7074792e6801"
    "a400e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852"
    "b85503036c69620362696e0102737509ed103333333333333333333333333333"
    "333333333333333333333333333333333333"
)
comptime CHILD_HEX = (
    "545354520103ff010105612e74787401a403ba7816bf8f01cfea414140de5dae"
    "2223b00361a396177a9cb410ff61f20015ad"
)
comptime ROOT_DIGEST = (
    "704da45d28e77b0205d40810455f478caa92ca0b7d31271b49c0794ae901d899"
)
comptime CHILD_DIGEST = (
    "2713448e8faaa0c012486a0b2546a74aabff7052a8d1b2cc71e423e574c0100a"
)
comptime ABC_SHA256 = (
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
)
comptime EMPTY_SHA256 = (
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)


def _bytes(hex: String) raises -> List[UInt8]:
    """The bytes the hex text spells (an even count of lowercase digits)."""
    var b = hex.as_bytes()
    var out = List[UInt8]()
    for i in range(0, len(b), 2):
        out.append(UInt8(_nibble(b[i]) * 16 + _nibble(b[i + 1])))
    return out^


def _nibble(c: UInt8) raises -> Int:
    var v = Int(c)
    if v >= 48 and v <= 57:
        return v - 48
    if v >= 97 and v <= 102:
        return v - 87
    raise Error("test: not a lowercase hex digit: " + String(v))


def _repeat(byte_hex: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += byte_hex
    return out^


def _child_record() raises -> FolderRecord:
    var children = List[FolderChild]()
    children.append(
        FolderChild.file("a.txt", 0o644, 3, TreeDigest.from_hex(ABC_SHA256))
    )
    return FolderRecord(0o1777, children^)


def _root_record() raises -> FolderRecord:
    var children = List[FolderChild]()
    children.append(FolderChild.dir("bin", TreeDigest.from_hex(CHILD_DIGEST)))
    children.append(
        FolderChild.file(
            "cc", 0o755, 1_048_576, TreeDigest.from_hex(_repeat("22", 32))
        )
    )
    children.append(
        FolderChild.file("empty.h", 0o644, 0, TreeDigest.from_hex(EMPTY_SHA256))
    )
    children.append(FolderChild.symlink("lib", "bin"))
    children.append(
        FolderChild.file(
            "su", 0o4755, 16, TreeDigest.from_hex(_repeat("33", 32))
        )
    )
    return FolderRecord(0o755, children^)


def _assert_same_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    """Every byte equal, naming the first offset that differs."""
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            Int(got[i]), Int(want[i]), what + ": byte at offset " + String(i)
        )


def test_golden_records_byte_equal() raises:
    var root = _bytes(ROOT_HEX)
    var child = _bytes(CHILD_HEX)
    assert_equal(TreeDigest.of(Span(root)).hex(), ROOT_DIGEST)
    assert_equal(TreeDigest.of(Span(child)).hex(), CHILD_DIGEST)
    _assert_same_bytes(_root_record().encode(), root, "root encode")
    _assert_same_bytes(_child_record().encode(), child, "child encode")
    assert_true(FolderRecord.decode(Span(root)) == _root_record())
    assert_true(FolderRecord.decode(Span(child)) == _child_record())
    assert_equal(_root_record().digest().hex(), ROOT_DIGEST)
    assert_equal(_child_record().digest().hex(), CHILD_DIGEST)


def test_golden_root_decodes_to_its_fields() raises:
    var root = _bytes(ROOT_HEX)
    var record = FolderRecord.decode(Span(root))
    assert_equal(Int(record.mode()), 0o755)
    assert_equal(record.child_count(), 5)
    var children = record.children()
    assert_true(children[0].kind == ChildKind.DIR)
    assert_equal(children[0].name, "bin")
    assert_equal(children[0].digest.hex(), CHILD_DIGEST)
    assert_true(children[1].kind == ChildKind.FILE)
    assert_equal(children[1].name, "cc")
    assert_equal(Int(children[1].mode), 0o755)
    assert_equal(children[1].size, UInt64(1_048_576))
    assert_equal(children[1].digest.hex(), _repeat("22", 32))
    assert_equal(children[2].name, "empty.h")
    assert_equal(children[2].size, UInt64(0))
    assert_equal(children[2].digest.hex(), EMPTY_SHA256)
    assert_true(children[3].kind == ChildKind.SYMLINK)
    assert_equal(children[3].name, "lib")
    assert_equal(children[3].target, "bin")
    assert_equal(children[4].name, "su")
    assert_equal(Int(children[4].mode), 0o4755)
    assert_equal(children[4].size, UInt64(16))


def test_golden_root_names_the_child_by_its_digest() raises:
    var child = _bytes(CHILD_HEX)
    var root_bytes = _bytes(ROOT_HEX)
    var root = FolderRecord.decode(Span(root_bytes))
    var bin = root.children()[0].copy()
    assert_true(bin.digest == TreeDigest.of(Span(child)))
    assert_true(bin.digest == FolderRecord.decode(Span(child)).digest())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# tar/tests/test_reproducible_fixture.mojo — the reproducible packer.
# =============================================================================
#
# Holds that the fixture tree of jobscheduler's Rust bundle packer
# (`crates/js-bundle/tests/layer/mod.rs`, `fixture`) packs, through
# `pack_reproducible`, to the bytes of tests/golden/rust_packer_fixture.tar,
# whose SHA-256 is the Rust packer's pinned diff id (`GOLDEN_DIFF_ID` in
# `crates/js-bundle/tests/pack.rs`): 15 entries, 12288 bytes before the two
# end blocks, GNU long-name records for the path and the target over 100
# bytes. Holds too that the order the entries are given in does not move a
# byte; that content, the execute bit, a link target and a name each do;
# that every header has owner 0:0, time 0, no user or group name and the
# fixed modes; and that a path given twice is refused.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from crypto import hex_lower_array_32, sha256
from tar import (
    TarError,
    TarErrorKind,
    TarKind,
    TarReader,
    TreeEntry,
    pack_reproducible,
)

comptime _GOLDEN = "src/tar/tests/golden/rust_packer_fixture.tar"
comptime _RUST_DIFF_ID = "e5d28da58a054f8bf03297248d8d68d22b16e829ac35bed5bf5f6ed9910a0125"
"""`GOLDEN_DIFF_ID` of the Rust packer's tests, without `sha256:`."""


def _bytes(text: String) -> List[UInt8]:
    var view = text.as_bytes()
    var out = List[UInt8](capacity=len(view))
    for i in range(len(view)):
        out.append(view[i])
    return out^


def _deep() -> String:
    """The 136-byte directory of the fixture (`deep_dir` in the Rust
    helpers)."""
    return String("deep/", String("a") * 40, "/", String("b") * 40, "/", String("c") * 40)


def _fixture() -> List[TreeEntry]:
    """The Rust fixture tree, every directory listed, in the order the Rust
    helper creates it (which is not the sorted order)."""
    var deep = _deep()
    var out = List[TreeEntry]()
    out.append(TreeEntry.directory("bin"))
    out.append(
        TreeEntry.file("bin/tool", _bytes("#!/bin/sh\necho tool\n"), True)
    )
    out.append(TreeEntry.symlink("bin/alias", "tool"))
    out.append(TreeEntry.directory("lib"))
    out.append(TreeEntry.file("lib/data.txt", _bytes("hello\n"), False))
    out.append(TreeEntry.file("lib/empty.bin", List[UInt8](), False))
    out.append(TreeEntry.symlink("lib/current", "../bin"))
    out.append(TreeEntry.directory("share"))
    out.append(TreeEntry.directory("share/empty"))
    out.append(TreeEntry.directory("deep"))
    out.append(TreeEntry.directory(String("deep/", String("a") * 40)))
    out.append(TreeEntry.directory(String("deep/", String("a") * 40, "/", String("b") * 40)))
    out.append(TreeEntry.directory(deep))
    out.append(
        TreeEntry.file(String(deep, "/file.txt"), _bytes("deep\n"), False)
    )
    out.append(
        TreeEntry.symlink("lib/long-link", String("../", deep, "/file.txt"))
    )
    return out^


def _reversed(entries: List[TreeEntry]) -> List[TreeEntry]:
    var out = List[TreeEntry]()
    var i = len(entries) - 1
    while i >= 0:
        out.append(entries[i].copy())
        i -= 1
    return out^


def _assert_same_bytes(got: List[UInt8], want: List[UInt8]) raises:
    """Equal bytes; on a difference, names the first offset that differs."""
    var n = min(len(got), len(want))
    for i in range(n):
        if got[i] != want[i]:
            raise Error(
                String(
                    "the bytes differ at offset ",
                    i,
                    ": got ",
                    Int(got[i]),
                    ", want ",
                    Int(want[i]),
                )
            )
    assert_equal(len(got), len(want))


def _same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _golden() raises -> List[UInt8]:
    with open(_GOLDEN, "r") as f:
        return f.read_bytes()


def test_fixture_tree_packs_to_the_rust_packer_bytes() raises:
    var packed = pack_reproducible(_fixture())
    _assert_same_bytes(packed, _golden())
    assert_equal(hex_lower_array_32(sha256(Span(packed))), _RUST_DIFF_ID)
    # 12288 bytes of entries and records, then the two end blocks.
    assert_equal(len(packed), 12288 + 1024)
    for i in range(12288, len(packed)):
        assert_equal(Int(packed[i]), 0)


def test_the_order_entries_are_given_in_does_not_move_a_byte() raises:
    var forward = pack_reproducible(_fixture())
    var backward = pack_reproducible(_reversed(_fixture()))
    assert_true(_same(forward, backward))
    # Interleaved: every odd entry first, then every even one.
    var fixture = _fixture()
    var mixed = List[TreeEntry]()
    for i in range(1, len(fixture), 2):
        mixed.append(fixture[i].copy())
    for i in range(0, len(fixture), 2):
        mixed.append(fixture[i].copy())
    assert_true(_same(forward, pack_reproducible(mixed^)))


def test_content_execute_bit_target_and_name_change_the_bytes() raises:
    var base = pack_reproducible(_fixture())
    # A byte of content.
    var content = _fixture()
    content[4] = TreeEntry.file("lib/data.txt", _bytes("hello!\n"), False)
    assert_false(_same(base, pack_reproducible(content^)))
    # The execute bit.
    var exec_bit = _fixture()
    exec_bit[4] = TreeEntry.file("lib/data.txt", _bytes("hello\n"), True)
    assert_false(_same(base, pack_reproducible(exec_bit^)))
    # A link target.
    var target = _fixture()
    target[2] = TreeEntry.symlink("bin/alias", "./tool")
    assert_false(_same(base, pack_reproducible(target^)))
    # A name.
    var name = _fixture()
    name[4] = TreeEntry.file("lib/data2.txt", _bytes("hello\n"), False)
    assert_false(_same(base, pack_reproducible(name^)))


def test_headers_carry_owner_zero_time_zero_and_the_fixed_modes() raises:
    var packed = pack_reproducible(_fixture())
    var reader = TarReader(packed.copy())
    var paths = List[String]()
    while True:
        var next = reader.next()
        if not next:
            break
        var entry = next.value().copy()
        if entry.kind == TarKind.DIRECTORY:
            assert_equal(entry.mode, 0o755)
        elif entry.kind == TarKind.SYMLINK:
            assert_equal(entry.mode, 0o777)
        else:
            assert_equal(entry.kind, TarKind.REGULAR)
            assert_true(entry.mode == 0o644 or entry.mode == 0o755)
        paths.append(entry.path_text())
    assert_equal(len(paths), 15)
    for i in range(1, len(paths)):
        assert_true(paths[i - 1] < paths[i])
    # Every header block: uid and gid "0000000\0", mtime "00000000000\0",
    # empty user and group names, the GNU magic "ustar  \0".
    var at = 0
    var headers = 0
    while at < 12288:
        var size = _octal(packed, at + 124, 12)
        assert_equal(_text(packed, at + 108, 8), "0000000\0")
        assert_equal(_text(packed, at + 116, 8), "0000000\0")
        assert_equal(_text(packed, at + 136, 12), "00000000000\0")
        for i in range(265, 329):
            assert_equal(Int(packed[at + i]), 0)
        assert_equal(_text(packed, at + 257, 8), "ustar  \0")
        headers += 1
        at += 512 + (size + 511) // 512 * 512
    # 15 entries and 3 long-name records (two paths and one target).
    assert_equal(headers, 18)


def test_a_path_given_twice_is_refused() raises:
    var entries = _fixture()
    entries.append(TreeEntry.file("lib/data.txt", _bytes("again\n"), False))
    try:
        _ = pack_reproducible(entries^)
    except e:
        assert_equal(e.kind, TarErrorKind.DUPLICATE_PATH)
        assert_equal(
            String(e), "tar: the path 'lib/data.txt' is given twice"
        )
        return
    raise Error("a path given twice was packed")


def test_an_empty_tree_is_the_two_end_blocks() raises:
    var packed = pack_reproducible(List[TreeEntry]())
    assert_equal(len(packed), 1024)
    for i in range(len(packed)):
        assert_equal(Int(packed[i]), 0)


def _text(bytes: List[UInt8], start: Int, count: Int) -> String:
    var out = List[UInt8](capacity=count)
    for i in range(start, start + count):
        out.append(bytes[i])
    return String(from_utf8_lossy=out)


def _octal(bytes: List[UInt8], start: Int, count: Int) -> Int:
    var value = 0
    for i in range(start, start + count):
        var c = Int(bytes[i])
        if c >= 48 and c <= 55:
            value = value * 8 + c - 48
    return value


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# tstr_codec/tests/test_refusals.mojo — every form of a record that is not the
# one canonical encoding is refused, by name, with tierstore's message.
# =============================================================================
#
#   * tierstore's two fixtures cut at every length are refused `TRUNCATED`;
#     a length that runs past the end is too;
#   * a count above `MAX_DIR_ENTRIES` (one above it, and 2^64 - 1) is refused
#     `DIRECTORY_TOO_LARGE` before any child is read; a count of exactly the
#     limit is not refused for its count;
#   * another magic, a version other than 1, bytes after the last child;
#   * a varint not in its shortest form (the count, a size), and one over 64
#     bits; a size of 2^64 - 1 is read and written back;
#   * a kind byte other than 1, 2, 3 (once its name is read: a cut name is
#     `TRUNCATED`), by decode and by the constructor;
#   * text that is not UTF-8 as RFC 3629 and Rust define it (a stray or cut
#     sequence, an overlong form, a surrogate, a code point above U+10FFFF),
#     in a name and in a target; the edges of each range are read;
#   * the constructor keeps each child as its kind makes it: a field a kind
#     does not carry is dropped, so the record round-trips;
#   * a mode with a bit above 07777, on the directory or a file, by decode
#     and by the constructors; 07777 itself is accepted;
#   * a name that is empty, `.`, `..`, or holds a `/` or a NUL, by decode and
#     by the constructor; `...` is a name; a bad name is refused before the
#     order is checked;
#   * a name in a message is quoted as tierstore writes it: a quote, a
#     backslash, NUL, tab, newline, carriage return and other ASCII control
#     characters escaped.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import (
    MAX_DIR_ENTRIES,
    ChildKind,
    FolderChild,
    FolderRecord,
    TreeDigest,
    TstrError,
    TstrRefusal,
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
comptime HEAD = "545354520101ed"
"""The magic, version 1 and mode 0755: a record up to its count."""
comptime SHA = (
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
)
comptime TRUNCATED = "tree record is truncated"


def _bytes(hex: String) raises -> List[UInt8]:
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


def _refusal(bytes: List[UInt8], end: Int) -> TstrError:
    """The error `decode` raises for `bytes[:end]`, or one whose message is
    `accepted`."""
    try:
        _ = FolderRecord.decode(Span(bytes)[0:end])
    except e:
        return e.copy()
    return TstrError(TstrRefusal.TRUNCATED, "accepted")


def _decode_refusal(hex: String) raises -> TstrError:
    var bytes = _bytes(hex)
    return _refusal(bytes, len(bytes))


def _assert_refused(
    hex: String, refusal: StaticString, message: String
) raises:
    var err = _decode_refusal(hex)
    assert_equal(String(err.refusal), String(refusal), hex)
    assert_equal(err.message, message, hex)


def _build_refusal(mode: UInt16, var children: List[FolderChild]) -> TstrError:
    try:
        _ = FolderRecord(mode, children^)
    except e:
        return e.copy()
    return TstrError(TstrRefusal.TRUNCATED, "accepted")


def _links(names: List[String]) -> List[FolderChild]:
    var out = List[FolderChild]()
    for i in range(len(names)):
        out.append(FolderChild.symlink(names[i], "t"))
    return out^


def test_truncated_record_refused_by_name() raises:
    var fixtures: List[String] = [String(ROOT_HEX), String(CHILD_HEX)]
    for f in range(len(fixtures)):
        var bytes = _bytes(fixtures[f])
        for end in range(len(bytes)):
            var err = _refusal(bytes, end)
            assert_equal(String(err.refusal), "TRUNCATED", "cut at " + String(end))
            assert_equal(err.message, TRUNCATED, "cut at " + String(end))
        assert_equal(_refusal(bytes, len(bytes)).message, "accepted")
    # A name whose length runs past the end, up to 2^64 - 1.
    _assert_refused(HEAD + "01" + "0305616263", "TRUNCATED", TRUNCATED)
    _assert_refused(
        HEAD + "01" + "03ffffffffffffffffff01", "TRUNCATED", TRUNCATED
    )


def test_huge_entry_count_refused() raises:
    _assert_refused(
        HEAD + "c1843d",
        "DIRECTORY_TOO_LARGE",
        "directory too large: 1000001 children, at most 1000000",
    )
    _assert_refused(
        HEAD + "ffffffffffffffffff01",
        "DIRECTORY_TOO_LARGE",
        "directory too large: 18446744073709551615 children, at most 1000000",
    )
    # The limit itself is not refused for its count: the children are missing.
    assert_equal(MAX_DIR_ENTRIES, 1_000_000)
    _assert_refused(HEAD + "c0843d", "TRUNCATED", TRUNCATED)


def test_bad_magic_version_and_trailing_bytes_refused() raises:
    _assert_refused(
        "7473747201" + "01ed00", "BAD_MAGIC", "not a tree record: bad magic"
    )
    _assert_refused(
        "5453545301" + "01ed00", "BAD_MAGIC", "not a tree record: bad magic"
    )
    _assert_refused(
        "5453545200" + "01ed00",
        "UNSUPPORTED_VERSION",
        "unsupported tree version 0",
    )
    _assert_refused(
        "5453545202" + "01ed00",
        "UNSUPPORTED_VERSION",
        "unsupported tree version 2",
    )
    _assert_refused(
        HEAD + "0000", "TRAILING_BYTES", "tree record has trailing bytes"
    )
    _assert_refused(
        CHILD_HEX + "00", "TRAILING_BYTES", "tree record has trailing bytes"
    )


def test_varints_not_shortest_or_over_64_bits_refused() raises:
    var long_form = "tree record has a varint that is not in its shortest form"
    _assert_refused(HEAD + "8000", "NON_MINIMAL_VARINT", long_form)
    # A file "a" of mode 0644 whose size 3 is written in two bytes.
    _assert_refused(
        HEAD + "01" + "010161" + "01a4" + "8300" + SHA,
        "NON_MINIMAL_VARINT",
        long_form,
    )
    var over = "tree record has a varint over 64 bits"
    _assert_refused(HEAD + "ffffffffffffffffff02", "VARINT_OVERFLOW", over)
    _assert_refused(HEAD + "ffffffffffffffffff81", "VARINT_OVERFLOW", over)
    # 2^64 - 1, the largest size, is read and written back.
    var max_size = HEAD + "01" + "010161" + "01a4" + "ffffffffffffffffff01" + SHA
    var bytes = _bytes(max_size)
    var record = FolderRecord.decode(Span(bytes))
    assert_equal(record.children()[0].size, UInt64.MAX)
    var written = record.encode()
    assert_equal(len(written), len(bytes))
    for i in range(len(bytes)):
        assert_equal(Int(written[i]), Int(bytes[i]))


def test_unknown_kind_and_text_not_utf8_refused() raises:
    _assert_refused(
        HEAD + "01" + "000161", "UNKNOWN_KIND", "unsupported entry kind 0"
    )
    _assert_refused(
        HEAD + "01" + "040161", "UNKNOWN_KIND", "unsupported entry kind 4"
    )
    # The name is read before the kind is judged: a cut name is truncated.
    _assert_refused(HEAD + "01" + "090561", "TRUNCATED", TRUNCATED)
    var not_utf8 = "tree record has text that is not UTF-8"
    _assert_refused(HEAD + "01" + "0301ff0174", "NOT_UTF8", not_utf8)
    _assert_refused(HEAD + "01" + "03016101ff", "NOT_UTF8", not_utf8)
    _assert_refused(HEAD + "01" + "0302c3280174", "NOT_UTF8", not_utf8)


def test_mode_above_07777_refused() raises:
    _assert_refused(
        "5453545201" + "1000" + "00",
        "MODE_TOO_LARGE",
        "bad mode 10000: bits above 07777",
    )
    _assert_refused(
        "5453545201" + "ffff" + "00",
        "MODE_TOO_LARGE",
        "bad mode 177777: bits above 07777",
    )
    _assert_refused(
        HEAD + "01" + "010161" + "1000" + "03" + SHA,
        "MODE_TOO_LARGE",
        "bad mode 10000: bits above 07777",
    )
    # 07777 is the largest mode, on the directory and on a file.
    var top = _bytes("5453545201" + "0fff" + "01" + "010161" + "0fff" + "03" + SHA)
    var record = FolderRecord.decode(Span(top))
    assert_equal(Int(record.mode()), 0o7777)
    assert_equal(Int(record.children()[0].mode), 0o7777)

    var err = _build_refusal(0o10000, List[FolderChild]())
    assert_equal(err.message, "bad mode 10000: bits above 07777")
    var sha = TreeDigest.from_hex(SHA)
    try:
        _ = FolderChild.file("a", 0o10000, 3, sha)
        err = TstrError(TstrRefusal.TRUNCATED, "accepted")
    except e:
        err = e.copy()
    assert_equal(String(err.refusal), "MODE_TOO_LARGE")
    # A child made field by field is checked when it joins a record.
    var children = List[FolderChild]()
    children.append(
        FolderChild(
            ChildKind.FILE,
            "a",
            0o20000,
            3,
            sha,
            String(),
        )
    )
    err = _build_refusal(0o755, children^)
    assert_equal(err.message, "bad mode 20000: bits above 07777")


def test_names_that_are_not_one_component_refused() raises:
    var bad: List[String] = ["", ".", "..", "a/b", "/"]
    for i in range(len(bad)):
        var one: List[String] = [bad[i]]
        var err = _build_refusal(0o755, _links(one))
        assert_equal(String(err.refusal), "UNSUPPORTED_NAME", bad[i])
        assert_equal(err.message, 'unsupported entry name in "' + bad[i] + '"')
    # The same by decode: an empty name, "..", "a/b" and "a<NUL>b".
    _assert_refused(
        HEAD + "01" + "03000174",
        "UNSUPPORTED_NAME",
        'unsupported entry name in ""',
    )
    _assert_refused(
        HEAD + "01" + "03022e2e0174",
        "UNSUPPORTED_NAME",
        'unsupported entry name in ".."',
    )
    _assert_refused(
        HEAD + "01" + "0303612f620174",
        "UNSUPPORTED_NAME",
        'unsupported entry name in "a/b"',
    )
    _assert_refused(
        HEAD + "01" + "030361006201" + "74",
        "UNSUPPORTED_NAME",
        'unsupported entry name in "a\\0b"',
    )
    # "..." is a name; a bad name is refused before the order is looked at.
    var dots: List[String] = ["..."]
    _ = FolderRecord(0o755, _links(dots))
    var both: List[String] = ["b", "a", "."]
    assert_equal(
        String(_build_refusal(0o755, _links(both)).refusal), "UNSUPPORTED_NAME"
    )


def test_unknown_kind_refused_by_the_constructor() raises:
    var children = List[FolderChild]()
    children.append(
        FolderChild(ChildKind(9), "a", 0, 0, TreeDigest(), String())
    )
    var err = _build_refusal(0o755, children^)
    assert_equal(String(err.refusal), "UNKNOWN_KIND")
    assert_equal(err.message, "unsupported entry kind 9")


def test_fields_a_kind_does_not_carry_are_dropped() raises:
    var sha = TreeDigest.from_hex(SHA)
    var children = List[FolderChild]()
    children.append(FolderChild(ChildKind.DIR, "d", 0o700, 9, sha, "x"))
    children.append(FolderChild(ChildKind.FILE, "f", 0o644, 3, sha, "x"))
    children.append(FolderChild(ChildKind.SYMLINK, "s", 0o700, 9, sha, "t"))
    var record = FolderRecord(0o755, children^)
    var kept = record.children()
    assert_true(kept[0] == FolderChild.dir("d", sha))
    assert_true(kept[1] == FolderChild.file("f", 0o644, 3, sha))
    assert_true(kept[2] == FolderChild.symlink("s", "t"))
    var bytes = record.encode()
    assert_true(FolderRecord.decode(Span(bytes)) == record)


def test_text_not_utf8_refused_at_every_edge() raises:
    var not_utf8 = "tree record has text that is not UTF-8"
    # Each as a name of a symlink to "t", then as the target of "a".
    var bad: List[String] = [
        "80",  # a continuation byte alone
        "c0af",  # overlong two-byte forms
        "c1bf",
        "e08080",  # overlong three-byte form
        "e09fbf",
        "eda080",  # surrogates U+D800 and U+DFFF
        "edbfbf",
        "f08f8080",  # overlong four-byte form
        "f4908080",  # U+110000
        "f5808080",  # a lead byte that is never UTF-8
        "ff",
        "e0a0",  # a cut sequence
        "c2",
        "e2287a",  # a bad continuation byte, low then high
        "e0a0c0",
        "f0902880",
    ]
    for i in range(len(bad)):
        var n = String(bad[i].byte_length() // 2)
        _assert_refused(
            HEAD + "01" + "030" + n + bad[i] + "0174", "NOT_UTF8", not_utf8
        )
        _assert_refused(
            HEAD + "01" + "030161" + "0" + n + bad[i], "NOT_UTF8", not_utf8
        )
    # The edges of each range are UTF-8: U+0080, U+07FF, U+0800, U+D7FF,
    # U+E000, U+FFFF, U+10000, U+40000, U+10FFFF.
    var good: List[String] = [
        "c280",
        "dfbf",
        "e0a080",
        "ed9fbf",
        "ee8080",
        "efbfbf",
        "f0908080",
        "f1808080",
        "f48fbfbf",
    ]
    for i in range(len(good)):
        var n = String(good[i].byte_length() // 2)
        var bytes = _bytes(HEAD + "01" + "030" + n + good[i] + "0" + n + good[i])
        var record = FolderRecord.decode(Span(bytes))
        assert_equal(
            record.children()[0].name.byte_length(),
            good[i].byte_length() // 2,
        )
        assert_equal(record.children()[0].target, record.children()[0].name)


def test_names_in_messages_are_escaped() raises:
    # "b<TAB>" ahead of "a", a quote, a backslash, ESC and DEL.
    _assert_refused(
        HEAD + "02" + "03026209" + "0174" + "030561225c1b7f" + "0174",
        "UNSORTED",
        'children not strictly sorted by name: "a\\"\\\\\\u{1b}\\u{7f}"'
        + ' follows "b\\t"',
    )
    # "c<LF>" ahead of "b<CR>", and a control byte below 16.
    _assert_refused(
        HEAD + "02" + "0302630a" + "0174" + "0302620d" + "0174",
        "UNSORTED",
        'children not strictly sorted by name: "b\\r" follows "c\\n"',
    )
    _assert_refused(
        HEAD + "02" + "03026201" + "0174" + "03016101" + "74",
        "UNSORTED",
        'children not strictly sorted by name: "a" follows "b\\u{1}"',
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

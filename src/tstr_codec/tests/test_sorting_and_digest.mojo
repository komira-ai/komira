# =============================================================================
# tstr_codec/tests/test_sorting_and_digest.mojo — the order of children, the
# digest of a record, and the digest's text.
# =============================================================================
#
#   * children are strictly sorted by name, bytewise: an upper-case letter
#     before a lower-case one, a name before every longer name it begins,
#     a multi-byte UTF-8 name after every ASCII one; a name out of order or a
#     duplicate is refused `UNSORTED`, by the constructor and by `decode`, with
#     the message naming both names;
#   * the digest of a record is the SHA-256 of its stored bytes: of what
#     `decode` read, and of what `encode` writes, and a change of one byte
#     (the mode) is another digest;
#   * a digest's text is 64 lowercase hex digits, read back to the same
#     digest; another length, a non-hex character or an upper-case digit is
#     refused `MALFORMED_DIGEST`;
#   * a digest's 32 bytes, as a binary format stores them, read back to the
#     same digest by `from_bytes`; 31 or 33 bytes are none;
#   * two children or two records are equal only when every field is: a
#     difference in name, mode, size, digest or target alone makes them differ;
#   * each kind, refusal, child, record and error writes what it says it does.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tstr_codec import (
    ChildKind,
    FolderChild,
    FolderRecord,
    TreeDigest,
    TstrError,
    TstrRefusal,
)


comptime EMPTY_DIR_HEX = "545354520101ed00"
"""A directory of mode 0755 with no children."""
comptime EMPTY_DIR_DIGEST = (
    "2809df597cdb4562e2c264e59f64d87b01e1478d4843cce5ff2d1182efde6fc8"
)
comptime ABC_SHA256 = (
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
)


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


def _links(names: List[String]) -> List[FolderChild]:
    """A symlink to `t` for each name, in the order given."""
    var out = List[FolderChild]()
    for i in range(len(names)):
        out.append(FolderChild.symlink(names[i], "t"))
    return out^


def _build_refusal(names: List[String]) -> TstrError:
    """The error the constructor raises for symlinks of `names`, or one whose
    message is `accepted`."""
    try:
        _ = FolderRecord(0o755, _links(names))
    except e:
        return e.copy()
    return TstrError(TstrRefusal.TRUNCATED, "accepted")


def _decode_refusal(hex: String) raises -> TstrError:
    """The error `decode` raises for the bytes `hex` spells, or one whose
    message is `accepted`."""
    var bytes = _bytes(hex)
    try:
        _ = FolderRecord.decode(Span(bytes))
    except e:
        return e.copy()
    return TstrError(TstrRefusal.TRUNCATED, "accepted")


def _head(count: Int) -> String:
    """The first `count` characters of `ABC_SHA256`."""
    return String(String(ABC_SHA256)[byte=0:count])


def _hex_refusal(text: String) -> TstrError:
    try:
        _ = TreeDigest.from_hex(text)
    except e:
        return e.copy()
    return TstrError(TstrRefusal.TRUNCATED, "accepted")


def test_children_sorted_and_duplicate_refused() raises:
    # Bytewise order: "B" (0x42) < "a" (0x61) < "a.txt" < "ab" < "z" < "é".
    var sorted: List[String] = ["B", "a", "a.txt", "ab", "z", "é"]
    var record = FolderRecord(0o755, _links(sorted))
    var children = record.children()
    for i in range(len(sorted)):
        assert_equal(children[i].name, sorted[i])
    # The order survives encode and decode.
    var bytes = record.encode()
    assert_true(FolderRecord.decode(Span(bytes)) == record)

    var swapped: List[String] = ["a", "B"]
    var err = _build_refusal(swapped)
    assert_equal(String(err.refusal), "UNSORTED")
    assert_equal(
        err.message, 'children not strictly sorted by name: "B" follows "a"'
    )
    var longer_first: List[String] = ["ab", "a"]
    err = _build_refusal(longer_first)
    assert_equal(
        err.message, 'children not strictly sorted by name: "a" follows "ab"'
    )
    var duplicate: List[String] = ["a", "b", "b"]
    err = _build_refusal(duplicate)
    assert_true(err.refusal == TstrRefusal.UNSORTED)
    assert_equal(
        err.message, 'children not strictly sorted by name: "b" follows "b"'
    )

    # The same two cases as bytes: symlinks "b" then "a", and "a" twice.
    err = _decode_refusal("545354520101ed02" + "030162017403016101" + "74")
    assert_true(err.refusal == TstrRefusal.UNSORTED)
    assert_equal(
        err.message, 'children not strictly sorted by name: "a" follows "b"'
    )
    err = _decode_refusal("545354520101ed02" + "030161017403016101" + "74")
    assert_true(err.refusal == TstrRefusal.UNSORTED)
    assert_equal(
        err.message, 'children not strictly sorted by name: "a" follows "a"'
    )


def test_digest_is_of_stored_bytes() raises:
    var stored = _bytes(EMPTY_DIR_HEX)
    var record = FolderRecord.decode(Span(stored))
    assert_equal(record.child_count(), 0)
    assert_equal(TreeDigest.of(Span(stored)).hex(), EMPTY_DIR_DIGEST)
    assert_true(record.digest() == TreeDigest.of(Span(stored)))
    var built = FolderRecord(0o755, List[FolderChild]())
    assert_equal(built.digest().hex(), EMPTY_DIR_DIGEST)
    var written = built.encode()
    assert_true(TreeDigest.of(Span(written)) == built.digest())
    # One byte more of mode is another record and another digest.
    var other = FolderRecord(0o754, List[FolderChild]())
    assert_false(other.digest() == built.digest())
    assert_equal(String(built), EMPTY_DIR_DIGEST)


def test_digest_text_round_trips_and_malformed_refused() raises:
    var lower = TreeDigest.from_hex(ABC_SHA256)
    assert_equal(lower.hex(), ABC_SHA256)
    assert_equal(String(lower), ABC_SHA256)
    assert_equal(Int(lower.byte(0)), 0xBA)
    assert_equal(Int(lower.byte(31)), 0xAD)
    var raw = lower.to_bytes()
    assert_equal(len(raw), 32)
    assert_true(TreeDigest.of(Span(_bytes("616263"))) == lower)
    assert_equal(
        TreeDigest().hex(),
        "0000000000000000000000000000000000000000000000000000000000000000",
    )

    var err = _hex_refusal(_head(63))
    assert_equal(String(err.refusal), "MALFORMED_DIGEST")
    assert_equal(
        err.message,
        "malformed digest: 63 characters, wanted 64 lowercase hex digits",
    )
    err = _hex_refusal("g" + String(String(ABC_SHA256)[byte=1:64]))
    assert_equal(
        err.message,
        "malformed digest: a character that is not a lowercase hex digit at"
        + " offset 0",
    )
    err = _hex_refusal(_head(63) + "/")
    assert_equal(
        err.message,
        "malformed digest: a character that is not a lowercase hex digit at"
        + " offset 63",
    )
    err = _hex_refusal(_head(62) + "G0")
    assert_true(err.refusal == TstrRefusal.MALFORMED_DIGEST)
    # Upper case is refused, as tierstore refuses it.
    err = _hex_refusal(String(ABC_SHA256).upper())
    assert_equal(
        err.message,
        "malformed digest: a character that is not a lowercase hex digit at"
        + " offset 0",
    )


def test_digest_bytes_round_trip_and_other_lengths_are_none() raises:
    var digest = TreeDigest.from_hex(ABC_SHA256)
    var raw = digest.to_bytes()
    var back = TreeDigest.from_bytes(Span(raw))
    assert_true(Bool(back))
    assert_true(back.value() == digest)
    # Bytes inside a larger buffer: the 32 bytes at offset 1.
    var framed = List[UInt8]()
    framed.append(0xFF)
    framed.extend(Span(raw))
    framed.append(0xFF)
    assert_true(TreeDigest.from_bytes(Span(framed)[1:33]).value() == digest)
    assert_false(Bool(TreeDigest.from_bytes(Span(framed)[1:32])))
    assert_false(Bool(TreeDigest.from_bytes(Span(framed)[0:33])))
    assert_false(Bool(TreeDigest.from_bytes(Span(List[UInt8]()))))


def test_kinds_refusals_children_and_errors_write_their_names() raises:
    assert_equal(String(ChildKind.FILE), "file")
    assert_equal(String(ChildKind.DIR), "dir")
    assert_equal(String(ChildKind.SYMLINK), "symlink")
    assert_equal(Int(ChildKind.SYMLINK.byte()), 3)
    var names: List[String] = [
        "BAD_MAGIC",
        "UNSUPPORTED_VERSION",
        "TRUNCATED",
        "TRAILING_BYTES",
        "NON_MINIMAL_VARINT",
        "VARINT_OVERFLOW",
        "UNKNOWN_KIND",
        "NOT_UTF8",
        "MODE_TOO_LARGE",
        "UNSUPPORTED_NAME",
        "UNSORTED",
        "DIRECTORY_TOO_LARGE",
        "MALFORMED_DIGEST",
    ]
    for i in range(len(names)):
        assert_equal(String(TstrRefusal(i)), names[i])
    assert_false(TstrRefusal.TRUNCATED == TstrRefusal.UNSORTED)
    var file = FolderChild.file(
        "a.txt", 0o644, 3, TreeDigest.from_hex(ABC_SHA256)
    )
    assert_equal(String(file), "file a.txt")
    assert_false(file == FolderChild.symlink("a.txt", "x"))
    var err = TstrError(TstrRefusal.TRUNCATED, "tree record is truncated")
    assert_equal(String(err), "tree record is truncated")


def test_records_differ_by_mode_children_and_each_field() raises:
    var empty = FolderRecord(0o755, List[FolderChild]())
    assert_false(empty == FolderRecord(0o700, List[FolderChild]()))
    var one: List[String] = ["a"]
    var two: List[String] = ["a", "b"]
    var other: List[String] = ["c"]
    assert_false(empty == FolderRecord(0o755, _links(one)))
    assert_false(
        FolderRecord(0o755, _links(one)) == FolderRecord(0o755, _links(two))
    )
    assert_false(
        FolderRecord(0o755, _links(one)) == FolderRecord(0o755, _links(other))
    )
    assert_true(
        FolderRecord(0o755, _links(two)) == FolderRecord(0o755, _links(two))
    )


def test_children_differ_by_each_field() raises:
    var sha = TreeDigest.from_hex(ABC_SHA256)
    var file = FolderChild.file("a", 0o644, 3, sha)
    assert_true(file == FolderChild.file("a", 0o644, 3, sha))
    assert_false(file == FolderChild.file("b", 0o644, 3, sha))
    assert_false(file == FolderChild.file("a", 0o600, 3, sha))
    assert_false(file == FolderChild.file("a", 0o644, 4, sha))
    assert_false(file == FolderChild.file("a", 0o644, 3, TreeDigest()))
    assert_false(
        FolderChild.symlink("a", "x") == FolderChild.symlink("a", "y")
    )
    assert_false(FolderChild.dir("a", sha) == FolderChild.dir("a", TreeDigest()))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

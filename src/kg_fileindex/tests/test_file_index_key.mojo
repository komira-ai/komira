# =============================================================================
# test_file_index_key.mojo -- the key of a file index is what the index
#   depends on, and nothing else.
# =============================================================================
#
#   pinned      the key's bytes and digest equal the goldens an encoder and a
#               SHA-256 apart from this package give for it.
#   changes     a new indexer version gives a new key digest (pinned too), and
#               so does a change to any other part of the key; the same file
#               bytes under the same indexer give the same key, whatever the
#               file is called.
#   refusals    an empty indexer id or version is refused.
#   digests     Sha256Digest takes 32 bytes or 64 lowercase hex digits and
#               nothing else; equal bytes are equal digests.
#   indexer set the indexer set digest is pinned, does not depend on the order
#               the indexers are listed in, and refuses an empty set, an empty
#               id or version and an id listed twice.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from kg_fileindex import (
    FILE_INDEX_MALFORMED,
    FileIndexKey,
    IndexerRef,
    Sha256Digest,
    indexer_set_digest,
)

comptime _BLOB = "2c5f2daa2ded809526323d642330ad096e59d3fbaad1bbbfe2c8f93a1cfa0e1d"
comptime _CONFIG = "5892e590c3bfc9d5f92e07a16bc0a9c6943ebba5d21f5e2e56daf0158732bcf1"
comptime _KEY_BYTES = (
    "0a202c5f2daa2ded809526323d642330ad096e59d3fbaad1bbbfe2c8f93a1cfa0e1d1209736369702d"
    "6d6f6a6f1a05302e332e3022205892e590c3bfc9d5f92e07a16bc0a9c6943ebba5d21f5e2e56daf015"
    "8732bcf1"
)
comptime _KEY_DIGEST = "532dfffccb1d84f2110013f6e6708f87151895d061c27afe7700d8ebb2e321de"
comptime _KEY_DIGEST_0_3_1 = "8e5657d89d604cc481e590d993e92faa6afe05c472caaac7ea6e6fbe1a20a86a"
comptime _INDEXER_SET = "a9c4f8cf396107792594dbddc451c0da1b59acc83a3bbce7b2e7f498133ee85b"


def _bytes_of(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _digest_of(s: String) -> Sha256Digest:
    var b = _bytes_of(s)
    return Sha256Digest.of(Span(b))


def _key(version: String) raises -> FileIndexKey:
    return FileIndexKey(_digest_of("struct Point:\n"), "scip-mojo", version, _digest_of("[mojo]\n"))


def _digit(v: Int) -> String:
    return chr(v + 48) if v < 10 else chr(v + 87)


def _hex(b: List[UInt8]) -> String:
    var out = String()
    for i in range(len(b)):
        var v = Int(b[i])
        out += _digit(v >> 4)
        out += _digit(v & 15)
    return out^


def _error_of_key(id: String, version: String) -> String:
    try:
        _ = FileIndexKey(_digest_of("a"), id, version, _digest_of("b"))
    except e:
        return String(e)
    return "accepted"


def test_the_key_bytes_and_digest_are_pinned() raises:
    var k = _key("0.3.0")
    assert_equal(k.blob_digest.hex(), _BLOB)
    assert_equal(k.language_config_digest.hex(), _CONFIG)
    assert_equal(_hex(k.encode()), _KEY_BYTES)
    assert_equal(k.digest().hex(), _KEY_DIGEST)


def test_key_changes_with_indexer_version() raises:
    var old = _key("0.3.0").digest()
    var new = _key("0.3.1").digest()
    assert_true(old != new)
    assert_equal(new.hex(), _KEY_DIGEST_0_3_1)


def test_every_other_part_of_the_key_changes_its_digest() raises:
    var base = _key("0.3.0").digest()
    var other_blob = FileIndexKey(_digest_of("struct Point: pass\n"), "scip-mojo", "0.3.0", _digest_of("[mojo]\n"))
    var other_indexer = FileIndexKey(_digest_of("struct Point:\n"), "scip-mojo2", "0.3.0", _digest_of("[mojo]\n"))
    var other_config = FileIndexKey(_digest_of("struct Point:\n"), "scip-mojo", "0.3.0", _digest_of("[mojo]\nx=1\n"))
    assert_true(other_blob.digest() != base)
    assert_true(other_indexer.digest() != base)
    assert_true(other_config.digest() != base)
    # Moving bytes between the id and the version is a different key too.
    var shifted = FileIndexKey(_digest_of("struct Point:\n"), "scip-mojo0", ".3.0", _digest_of("[mojo]\n"))
    assert_true(shifted.digest() != base)


def test_the_same_bytes_under_the_same_indexer_are_the_same_key() raises:
    # A file renamed, or reverted to bytes it had before, hashes to the same
    # blob digest: the key holds no path, so it finds the same index.
    var before = _key("0.3.0").digest()
    var after = FileIndexKey(
        Sha256Digest.from_hex(_BLOB), "scip-mojo", "0.3.0", Sha256Digest.from_hex(_CONFIG)
    ).digest()
    assert_true(before == after)
    assert_false(before != after)


def test_an_empty_indexer_id_or_version_is_refused() raises:
    assert_equal(_error_of_key("", "1"), "FileIndexError.MALFORMED: the indexer id is empty")
    assert_equal(_error_of_key("x", ""), "FileIndexError.MALFORMED: the indexer version is empty")


def _error_of_hex(s: String) -> String:
    try:
        _ = Sha256Digest.from_hex(s)
    except e:
        return String(e)
    return "accepted"


def _error_of_raw(n: Int) -> String:
    var raw = List[UInt8](length=n, fill=0)
    try:
        _ = Sha256Digest(Span(raw))
    except e:
        return String(e)
    return "accepted"


def test_a_digest_is_32_bytes_or_64_lowercase_hex_digits() raises:
    var empty = List[UInt8]()
    assert_equal(
        Sha256Digest.of(Span(empty)).hex(),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    )
    var d = Sha256Digest.from_hex(_BLOB)
    assert_equal(d.hex(), _BLOB)
    var raw = d.bytes()
    assert_equal(len(raw), 32)
    assert_equal(Sha256Digest(Span(raw)).hex(), _BLOB)
    assert_equal(_error_of_raw(32), "accepted")
    assert_equal(_error_of_raw(31), "FileIndexError.MALFORMED: a SHA-256 digest is 32 bytes, not 31")
    assert_equal(_error_of_raw(33), "FileIndexError.MALFORMED: a SHA-256 digest is 32 bytes, not 33")
    assert_equal(_error_of_hex("ab"), "FileIndexError.MALFORMED: a SHA-256 digest is 64 hex digits, not 2")
    var upper = String(_BLOB).upper()
    assert_equal(_error_of_hex(upper), "FileIndexError.MALFORMED: `" + upper + "` is not lowercase hex")
    var blob = String(_BLOB)
    var bad_low = String(blob[byte=0:63]) + "g"
    assert_equal(_error_of_hex(bad_low), "FileIndexError.MALFORMED: `" + bad_low + "` is not lowercase hex")
    var bad_high = "g" + String(blob[byte=1:64])
    assert_equal(_error_of_hex(bad_high), "FileIndexError.MALFORMED: `" + bad_high + "` is not lowercase hex")
    for c in ["/", ":", "`", "G"]:
        var bad = String(c) + String(blob[byte=1:64])
        assert_equal(_error_of_hex(bad), "FileIndexError.MALFORMED: `" + bad + "` is not lowercase hex")
    assert_equal(
        Sha256Digest.from_hex("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef").hex(),
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    )
    assert_true(_error_of_hex("ab").startswith(FILE_INDEX_MALFORMED + ": "))


def _set_error(var indexers: List[IndexerRef]) -> String:
    try:
        _ = indexer_set_digest(indexers)
    except e:
        return String(e)
    return "accepted"


def test_the_indexer_set_digest_ignores_order() raises:
    var a = List[IndexerRef]()
    a.append(IndexerRef("scip-mojo", "0.3.0"))
    a.append(IndexerRef("scip-python", "0.6.0"))
    var b = List[IndexerRef]()
    b.append(IndexerRef("scip-python", "0.6.0"))
    b.append(IndexerRef("scip-mojo", "0.3.0"))
    assert_equal(indexer_set_digest(a).hex(), _INDEXER_SET)
    assert_equal(indexer_set_digest(b).hex(), _INDEXER_SET)
    var c = List[IndexerRef]()
    c.append(IndexerRef("scip-python", "0.6.1"))
    c.append(IndexerRef("scip-mojo", "0.3.0"))
    assert_true(indexer_set_digest(c) != indexer_set_digest(a))


def test_the_indexer_set_digest_of_four_in_every_rotation_is_the_same() raises:
    var ids: List[String] = ["d", "b", "c", "a"]
    var want = String()
    for r in range(4):
        var set = List[IndexerRef]()
        for i in range(4):
            set.append(IndexerRef(ids[(i + r) % 4], "1"))
        var got = indexer_set_digest(set).hex()
        if r == 0:
            want = got
        assert_equal(got, want)
    var one = List[IndexerRef]()
    one.append(IndexerRef("a", "1"))
    assert_true(indexer_set_digest(one).hex() != want)


def test_the_indexer_set_refusals() raises:
    assert_equal(_set_error(List[IndexerRef]()), "FileIndexError.MALFORMED: an indexer set is empty")
    var twice = List[IndexerRef]()
    twice.append(IndexerRef("b", "1"))
    twice.append(IndexerRef("a", "1"))
    twice.append(IndexerRef("b", "2"))
    assert_equal(_set_error(twice^), "FileIndexError.MALFORMED: indexer `b` is in the set twice")
    var same = List[IndexerRef]()
    same.append(IndexerRef("a", "1"))
    same.append(IndexerRef("a", "1"))
    assert_equal(_set_error(same^), "FileIndexError.MALFORMED: indexer `a` is in the set twice")
    var no_id = List[IndexerRef]()
    no_id.append(IndexerRef("", "1"))
    assert_equal(_set_error(no_id^), "FileIndexError.MALFORMED: the indexer id is empty")
    var no_version = List[IndexerRef]()
    no_version.append(IndexerRef("a", ""))
    assert_equal(_set_error(no_version^), "FileIndexError.MALFORMED: the indexer version is empty")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

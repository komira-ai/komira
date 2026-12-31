# =============================================================================
# test_recovery_codes.mojo — recovery codes are made, stored as hashes and
# used once.
# =============================================================================
#
# What each case catches:
# - recovery_codes_from_bytes with the bytes 0..99: exactly ten codes, each
#   the lower-case hex of its own ten bytes in order (a code reusing bytes,
#   upper-case hex or a shorter code fails); 99, 101 and 0 bytes are refused
#   with an error naming the counts;
# - recovery_codes_generate: ten distinct codes of 20 lower-case hex
#   characters;
# - recovery_code_hash is the SHA-256 hex of the code as typed (pinned), and
#   recovery_hashes_json is the JSON array of those hashes in order, holding
#   no code in plaintext; an empty list gives [];
# - a code used once: consuming it gives the array without its hash; the same
#   code against that array is None; every other code still works once, and
#   after all ten the array is [];
# - a code typed in upper case, with a space, or one that was never issued is
#   None, and leaves nothing to store;
# - a hash stored twice is removed once per use;
# - text that is not an array of hashes (empty, [], an unterminated quote,
#   plain text) gives None without raising.
# The pinned hashes were computed with an independent SHA-256.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from totp import (
    RECOVERY_CODE_BYTES,
    RECOVERY_CODE_COUNT,
    recovery_code_consume,
    recovery_code_hash,
    recovery_codes_from_bytes,
    recovery_codes_generate,
    recovery_hashes_json,
)

comptime HASH_00_09: String = "713bf898faa2588baac01468cca272ffacad71645e30ef6da3da2424c7cb26d9"
comptime HASH_0A_13: String = "a7c6e427acb2aa77f46a47b00363d175e0fed68340e624c384bebaaf06e33e95"


def _counting_bytes(n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(i))
    return out^


def _is_lower_hex(s: String) -> Bool:
    var b = s.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        var lower = c >= UInt8(ord("a")) and c <= UInt8(ord("f"))
        if not (digit or lower):
            return False
    return True


def test_codes_from_given_bytes() raises:
    var entropy = _counting_bytes(100)
    var codes = recovery_codes_from_bytes(Span(entropy))
    assert_equal(len(codes), RECOVERY_CODE_COUNT)
    assert_equal(RECOVERY_CODE_COUNT, 10)
    assert_equal(RECOVERY_CODE_BYTES, 10)
    assert_equal(codes[0], "00010203040506070809")
    assert_equal(codes[1], "0a0b0c0d0e0f10111213")
    assert_equal(codes[2], "1415161718191a1b1c1d")
    assert_equal(codes[3], "1e1f2021222324252627")
    assert_equal(codes[4], "28292a2b2c2d2e2f3031")
    assert_equal(codes[5], "32333435363738393a3b")
    assert_equal(codes[6], "3c3d3e3f404142434445")
    assert_equal(codes[7], "464748494a4b4c4d4e4f")
    assert_equal(codes[8], "50515253545556575859")
    assert_equal(codes[9], "5a5b5c5d5e5f60616263")


def _refused_with(n: Int, message: String) raises:
    var entropy = _counting_bytes(n)
    var raised = False
    try:
        _ = recovery_codes_from_bytes(Span(entropy))
    except e:
        raised = True
        assert_equal(String(e), message)
    assert_true(raised)


def test_wrong_byte_counts_refused() raises:
    _refused_with(99, "recovery codes need exactly 100 random bytes, got 99")
    _refused_with(101, "recovery codes need exactly 100 random bytes, got 101")
    _refused_with(0, "recovery codes need exactly 100 random bytes, got 0")


def test_generated_codes() raises:
    var codes = recovery_codes_generate()
    assert_equal(len(codes), RECOVERY_CODE_COUNT)
    for i in range(len(codes)):
        assert_equal(codes[i].byte_length(), 2 * RECOVERY_CODE_BYTES)
        assert_true(_is_lower_hex(codes[i]))
        for j in range(i):
            assert_false(codes[i] == codes[j])


def test_stored_form() raises:
    assert_equal(recovery_code_hash("00010203040506070809"), HASH_00_09)
    var codes = List[String]()
    codes.append("00010203040506070809")
    codes.append("0a0b0c0d0e0f10111213")
    var stored = recovery_hashes_json(codes)
    assert_equal(stored, '["' + HASH_00_09 + '","' + HASH_0A_13 + '"]')
    assert_true(stored.find(codes[0]).or_else(-1) < 0)
    assert_true(stored.find(codes[1]).or_else(-1) < 0)
    assert_equal(recovery_hashes_json(List[String]()), "[]")


def test_a_code_works_once() raises:
    var entropy = _counting_bytes(100)
    var codes = recovery_codes_from_bytes(Span(entropy))
    var stored = recovery_hashes_json(codes)

    var after = recovery_code_consume(stored, codes[3])
    assert_true(Bool(after))
    var rest = List[String]()
    for i in range(len(codes)):
        if i != 3:
            rest.append(codes[i])
    assert_equal(after.value(), recovery_hashes_json(rest))
    # The same code a second time.
    assert_false(Bool(recovery_code_consume(after.value(), codes[3])))

    # Every other code still works, once each, until none is left.
    var current = after.value()
    for i in range(len(codes)):
        if i == 3:
            continue
        var step = recovery_code_consume(current, codes[i])
        assert_true(Bool(step))
        current = step.value()
        assert_false(Bool(recovery_code_consume(current, codes[i])))
    assert_equal(current, "[]")


def test_codes_not_issued_refused() raises:
    var entropy = _counting_bytes(100)
    var codes = recovery_codes_from_bytes(Span(entropy))
    var stored = recovery_hashes_json(codes)
    assert_false(Bool(recovery_code_consume(stored, "0A0B0C0D0E0F10111213")))
    assert_false(Bool(recovery_code_consume(stored, "0a0b0c0d0e 0f10111213")))
    assert_false(Bool(recovery_code_consume(stored, "0a0b0c0d0e0f1011121")))
    assert_false(Bool(recovery_code_consume(stored, "ffffffffffffffffffff")))
    assert_false(Bool(recovery_code_consume(stored, "")))
    # A stored hash presented as if it were the code.
    assert_false(Bool(recovery_code_consume(stored, HASH_00_09)))


def test_duplicate_hash_removed_once_per_use() raises:
    var codes = List[String]()
    codes.append("00010203040506070809")
    codes.append("0a0b0c0d0e0f10111213")
    codes.append("00010203040506070809")
    var stored = recovery_hashes_json(codes)
    var once = recovery_code_consume(stored, codes[0])
    assert_true(Bool(once))
    assert_equal(once.value(), '["' + HASH_0A_13 + '","' + HASH_00_09 + '"]')
    var twice = recovery_code_consume(once.value(), codes[0])
    assert_true(Bool(twice))
    assert_equal(twice.value(), '["' + HASH_0A_13 + '"]')
    assert_false(Bool(recovery_code_consume(twice.value(), codes[0])))


def test_text_that_is_not_an_array() raises:
    var code = "00010203040506070809"
    assert_false(Bool(recovery_code_consume("", code)))
    assert_false(Bool(recovery_code_consume("[]", code)))
    assert_false(Bool(recovery_code_consume("not json", code)))
    # An unterminated quote holds no complete token.
    assert_false(Bool(recovery_code_consume('["' + HASH_00_09, code)))
    # A bare hash outside quotes is not a token either.
    assert_false(Bool(recovery_code_consume("[" + HASH_00_09 + "]", code)))


def main() raises:
    test_codes_from_given_bytes()
    test_wrong_byte_counts_refused()
    test_generated_codes()
    test_stored_form()
    test_a_code_works_once()
    test_codes_not_issued_refused()
    test_duplicate_hash_removed_once_per_use()
    test_text_that_is_not_an_array()
    print("PASS totp test_recovery_codes")

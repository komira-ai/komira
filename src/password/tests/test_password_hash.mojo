# PasswordHash: create, verify, the stored form, the iteration count read from
# it, and every malformed value refused. What each case holds:
# - a created hash verifies its password and refuses another, also once
#   rebuilt from its stored text; the text is the scheme, 600000, 32 and 64
#   lower-case hex digits, and does not hold the password;
# - two hashes of one password have different salts, and both verify it;
# - values computed by an independent PBKDF2-HMAC-SHA256 (fixed salts, 1 to
#   2000 rounds) verify, so the derivation, the salt and the key are read as
#   written;
# - the iteration count comes from the stored text: the same salt and key
#   under a count one off are refused, and two counts each verify their own;
# - upper-case hex is read as lower case;
# - the password is its UTF-8 bytes, unnormalized: a precomposed and a
#   decomposed accent are different passwords; the empty password is one;
# - each malformed value (field count, scheme, iteration field, salt and key
#   width and digits) answers False and never raises;
# - dummy is exactly the zero salt and zero key at 600000 rounds and refuses
#   a password.

from std.testing import assert_equal, assert_false, assert_true

from password import (
    DERIVED_KEY_BYTES,
    PBKDF2_ITERATIONS,
    SALT_BYTES,
    PasswordHash,
)


comptime _PW = "correct horse battery staple"
comptime _SALT_A = "000102030405060708090a0b0c0d0e0f"
comptime _SALT_F = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
# PBKDF2-HMAC-SHA256(_PW, _SALT_A, c, 32) for c = 1000 and 2000.
comptime _KEY_1000 = "a69b179e3add3c1e0aaf227a0eb3aa2aa8645ab86fecf6ca00c17512697c719e"
comptime _KEY_2000 = "747aefd163ba4d3a6596ebc653329c342a4c9e7c1df2394d30ae4d05df8e000e"
# PBKDF2-HMAC-SHA256("", _SALT_F, 1, 32).
comptime _KEY_EMPTY_1 = "0b06a41a4a68b7db5abb17a6687aced3905f1340c784ec2672fd56ac29112f5b"
# PBKDF2-HMAC-SHA256("caf" U+00E9 " au lait", _SALT_F, 3, 32).
comptime _KEY_CAFE_NFC_3 = "c46dbf1c121b19f42da71e8275417bd6aed92d6face5de9b96da5e226ccf79a0"


def _stored(iterations: String, salt: String, key: String) -> String:
    return String("pbkdf2_sha256$") + iterations + "$" + salt + "$" + key


def _fields(encoded: String) raises -> List[String]:
    var out = List[String]()
    for part in encoded.split("$"):
        out.append(String(part))
    return out^


def _is_lower_hex(s: String) -> Bool:
    var b = s.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        var lower = c >= UInt8(ord("a")) and c <= UInt8(ord("f"))
        if not digit and not lower:
            return False
    return True


def _head(s: String, n: Int) -> String:
    """The first `n` characters of ASCII `s`."""
    var out = String("")
    var i = 0
    for c in s.codepoint_slices():
        if i == n:
            break
        out += String(c)
        i += 1
    return out^


def test_create_then_verify() raises:
    var h = PasswordHash.create(_PW)
    assert_true(h.verify(_PW), "the password verifies")
    var rebuilt = PasswordHash.from_encoded(h.as_str())
    assert_false(rebuilt.verify("Tr0ub4dor&3"), "another password is refused")
    assert_false(rebuilt.verify(""), "the empty password is refused")
    var f = _fields(h.as_str())
    assert_equal(len(f), 4)
    assert_equal(f[0], "pbkdf2_sha256")
    assert_equal(f[1], String(PBKDF2_ITERATIONS))
    assert_equal(f[1], "600000")
    assert_equal(f[2].byte_length(), 2 * SALT_BYTES)
    assert_equal(f[3].byte_length(), 2 * DERIVED_KEY_BYTES)
    assert_true(_is_lower_hex(f[2]), "the salt is lower-case hex")
    assert_true(_is_lower_hex(f[3]), "the key is lower-case hex")
    assert_false(_PW in h.as_str(), "the stored text does not hold the password")


def test_distinct_salts() raises:
    var a = PasswordHash.create(_PW)
    var b = PasswordHash.create(_PW)
    assert_true(_fields(a.as_str())[2] != _fields(b.as_str())[2], "a fresh salt each time")
    assert_true(a.as_str() != b.as_str())
    assert_true(b.verify(_PW), "the second hash verifies the same password")


def test_independent_values_verify() raises:
    assert_true(PasswordHash.from_encoded(_stored("1000", _SALT_A, _KEY_1000)).verify(_PW))
    assert_true(PasswordHash.from_encoded(_stored("2000", _SALT_A, _KEY_2000)).verify(_PW))
    assert_false(
        PasswordHash.from_encoded(_stored("1000", _SALT_A, _KEY_1000)).verify(_PW + " ")
    )
    # One key digit changed.
    var flipped = _head(String(_KEY_1000), 63) + "f"
    assert_false(PasswordHash.from_encoded(_stored("1000", _SALT_A, flipped)).verify(_PW))
    # The salt of another value.
    assert_false(PasswordHash.from_encoded(_stored("1000", _SALT_F, _KEY_1000)).verify(_PW))


def test_iteration_count_read_from_hash() raises:
    # The key derived at 1000 rounds is refused under any other count, so the
    # count verify uses is the stored one.
    assert_false(PasswordHash.from_encoded(_stored("999", _SALT_A, _KEY_1000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("1001", _SALT_A, _KEY_1000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("2000", _SALT_A, _KEY_1000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("1000", _SALT_A, _KEY_2000)).verify(_PW))
    # Leading zeros spell the same count.
    assert_true(PasswordHash.from_encoded(_stored("01000", _SALT_A, _KEY_1000)).verify(_PW))


def test_upper_case_hex_is_read() raises:
    assert_true(
        PasswordHash.from_encoded(
            _stored("1000", String(_SALT_A).upper(), String(_KEY_1000).upper())
        ).verify(_PW)
    )


def test_password_is_its_bytes() raises:
    var empty = PasswordHash.from_encoded(_stored("1", _SALT_F, _KEY_EMPTY_1))
    assert_true(empty.verify(""), "the empty password is a password")
    assert_false(empty.verify(" "))
    var cafe = PasswordHash.from_encoded(_stored("3", _SALT_F, _KEY_CAFE_NFC_3))
    assert_true(cafe.verify("café au lait"), "precomposed accent")
    assert_false(cafe.verify("café au lait"), "a decomposed accent is another password")


def _malformed() -> List[String]:
    var good_key = String(_KEY_1000)
    var out = List[String]()
    out.append(String(""))
    out.append(String("pbkdf2_sha256"))
    out.append(String(_PW))
    # Field count.
    out.append(String("pbkdf2_sha256$1000$") + _SALT_A)
    out.append(_stored("1000", _SALT_A, good_key) + "$")
    out.append(_stored("1000", _SALT_A, good_key + "$00"))
    out.append(String("$") + _stored("1000", _SALT_A, good_key))
    # Scheme.
    out.append(String("pbkdf2_sha1$1000$") + _SALT_A + "$" + good_key)
    out.append(String("PBKDF2_SHA256$1000$") + _SALT_A + "$" + good_key)
    out.append(String("pbkdf2_sha256 $1000$") + _SALT_A + "$" + good_key)
    out.append(String("$1000$") + _SALT_A + "$" + good_key)
    # Iteration field.
    out.append(_stored("", _SALT_A, good_key))
    out.append(_stored("0", _SALT_A, good_key))
    out.append(_stored("000", _SALT_A, good_key))
    out.append(_stored("-1000", _SALT_A, good_key))
    out.append(_stored("+1000", _SALT_A, good_key))
    out.append(_stored(" 1000", _SALT_A, good_key))
    out.append(_stored("1000 ", _SALT_A, good_key))
    out.append(_stored("1e3", _SALT_A, good_key))
    out.append(_stored("1_000", _SALT_A, good_key))
    out.append(_stored("１０００", _SALT_A, good_key))
    # 19 digits: longer than any count that is read.
    out.append(_stored("1000000000000000000", _SALT_A, good_key))
    # Salt: width and digits.
    out.append(_stored("1000", "", good_key))
    out.append(_stored("1000", _head(String(_SALT_A), 30), good_key))
    out.append(_stored("1000", _head(String(_SALT_A), 31), good_key))
    out.append(_stored("1000", _SALT_A + "0", good_key))
    out.append(_stored("1000", _SALT_A + "00", good_key))
    out.append(_stored("1000", _head(String(_SALT_A), 31) + "g", good_key))
    out.append(_stored("1000", _head(String(_SALT_A), 30) + "é", good_key))
    # Key: width and digits.
    out.append(_stored("1000", _SALT_A, ""))
    out.append(_stored("1000", _SALT_A, _head(String(good_key), 62)))
    out.append(_stored("1000", _SALT_A, good_key + "00"))
    out.append(_stored("1000", _SALT_A, _head(String(good_key), 63) + "z"))
    out.append(_stored("1000", _SALT_A, _head(String(good_key), 62) + "0x"))
    return out^


def test_malformed_value_fails_sign_in() raises:
    var cases = _malformed()
    for i in range(len(cases)):
        assert_false(
            PasswordHash.from_encoded(cases[i]).verify(_PW),
            String("malformed value #") + String(i) + " refused: " + cases[i],
        )
        assert_false(PasswordHash.from_encoded(cases[i]).verify(""))


def test_dummy() raises:
    var zeros_16 = String("")
    for _ in range(SALT_BYTES):
        zeros_16 += "00"
    var zeros_32 = String("")
    for _ in range(DERIVED_KEY_BYTES):
        zeros_32 += "00"
    var d = PasswordHash.dummy()
    assert_equal(d.as_str(), _stored("600000", zeros_16, zeros_32))
    assert_false(d.verify(_PW), "the dummy refuses a password")


def main() raises:
    test_create_then_verify()
    test_distinct_salts()
    test_independent_values_verify()
    test_iteration_count_read_from_hash()
    test_upper_case_hex_is_read()
    test_password_is_its_bytes()
    test_malformed_value_fails_sign_in()
    test_dummy()
    print("test_password_hash: OK")

# PasswordHash: create, verify, the stored form, the iteration count read from
# it and its range, the password length cap, and every malformed value
# refused. What each case holds:
# - a created hash verifies its password and refuses another, also once
#   rebuilt from its stored text; the text is the scheme, 600000, 32 and 64
#   lower-case hex digits, and does not hold the password;
# - two hashes of one password have different salts, and both verify it;
# - values computed by an independent PBKDF2-HMAC-SHA256 (fixed salts, 600000
#   and 600001 rounds) verify, so the derivation, the salt and the key are
#   read as written;
# - the iteration count comes from the stored text: the same salt and key
#   under a count one off are refused, and each count verifies its own key;
# - only a stated count from 600000 to 10000000 is read: a correct key at
#   1000 rounds is refused, and so are 599999 and 10000001;
# - the count create writes is held to that range at compile time: both ends
#   of the range pass the check and are returned unchanged, and so does
#   PBKDF2_ITERATIONS (a count outside it fails the build:
#   tests//negative/password_iterations);
# - upper-case hex is read as lower case;
# - the password is its UTF-8 bytes, unnormalized: a precomposed and a
#   decomposed accent are different passwords; the empty password is one;
# - a password of 64 and of 65 bytes (one HMAC block, and one byte over it,
#   which is hashed once before the derivation) verifies against the
#   independent value, so the key the derivation uses is the one HMAC defines;
# - a 1024-byte password is hashed and verified; a 1025-byte one is refused
#   by create and fails verify, also against its correct independent value
#   and against the dummy;
# - each malformed value (field count, scheme, iteration field, salt and key
#   width and digits) answers False and never raises;
# - dummy is exactly the zero salt and zero key at 600000 rounds and refuses
#   a password.

from std.testing import assert_equal, assert_false, assert_raises, assert_true

from password import (
    DERIVED_KEY_BYTES,
    MAX_PASSWORD_BYTES,
    MAX_STORED_ITERATIONS,
    MIN_STORED_ITERATIONS,
    PBKDF2_ITERATIONS,
    SALT_BYTES,
    PasswordHash,
)
from password.password_hash import _storable_iterations


comptime _PW = "correct horse battery staple"
comptime _SALT_A = "000102030405060708090a0b0c0d0e0f"
comptime _SALT_F = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
# PBKDF2-HMAC-SHA256(password, salt, c, 32), computed by an independent
# implementation.
# _PW, _SALT_A, c = 600000 and 600001.
comptime _KEY_600000 = "ef177144eec9420cbc1093d2a8b344a92bc506d0d4ec9c028dd19f8324d8c1e6"
comptime _KEY_600001 = "a8be1f0b873dfc264d5be07d0c5188dfb318422eaecf46f38f4de08331252103"
# _PW, _SALT_A, c = 1000: correct, but below the stored range.
comptime _KEY_1000 = "a69b179e3add3c1e0aaf227a0eb3aa2aa8645ab86fecf6ca00c17512697c719e"
# "", _SALT_F, c = 600000.
comptime _KEY_EMPTY = "0863551bf9d8f655f7e03bb66e22f82349fe65e4b46515e2d6807b9089f63910"
# "caf" U+00E9 " au lait", _SALT_F, c = 600000.
comptime _KEY_CAFE_NFC = "b8c577ee9902db0ac2be24fb53618d94e4a2909bb0d9210462619b4f5986d6fd"
# "a" repeated 64, 65 and 1025 times, _SALT_A, c = 600000.
comptime _KEY_A64 = "350ca89ca61c26149b2b800293aee1f7b4bd9eb622fad7e2b64920ef5ce9a4db"
comptime _KEY_A65 = "41ff739e02993513386b70b4c6781e18f8be16f03ad67d744de353d9117fbba9"
comptime _KEY_A1025 = "8cada0dc57e7d0eb40d83fc0ba35fdd0eaa82cde87b5d2e7113d879354dc10cc"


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


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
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
    assert_true(PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_600000)).verify(_PW))
    assert_false(
        PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_600000)).verify(_PW + " ")
    )
    # One key digit changed.
    var flipped = _head(String(_KEY_600000), 63) + "7"
    assert_false(PasswordHash.from_encoded(_stored("600000", _SALT_A, flipped)).verify(_PW))
    # The salt of another value.
    assert_false(PasswordHash.from_encoded(_stored("600000", _SALT_F, _KEY_600000)).verify(_PW))


def test_iteration_count_read_from_hash() raises:
    # Each key verifies only under the count it was derived at, so the count
    # verify uses is the stored one.
    assert_true(PasswordHash.from_encoded(_stored("600001", _SALT_A, _KEY_600001)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("600001", _SALT_A, _KEY_600000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_600001)).verify(_PW))
    # Leading zeros spell the same count.
    assert_true(PasswordHash.from_encoded(_stored("0600000", _SALT_A, _KEY_600000)).verify(_PW))


def test_stored_count_range() raises:
    assert_equal(MIN_STORED_ITERATIONS, 600000)
    assert_equal(MAX_STORED_ITERATIONS, 10000000)
    # A correct key at a count below the range is refused without deriving.
    assert_false(PasswordHash.from_encoded(_stored("1000", _SALT_A, _KEY_1000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("1", _SALT_A, _KEY_1000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("599999", _SALT_A, _KEY_600000)).verify(_PW))
    assert_false(PasswordHash.from_encoded(_stored("10000001", _SALT_A, _KEY_600000)).verify(_PW))
    assert_false(
        PasswordHash.from_encoded(_stored("999999999999999999", _SALT_A, _KEY_600000)).verify(_PW)
    )


def test_written_count_held_to_stored_range() raises:
    # Each end of the range builds and is returned as it is; a count one past
    # either end does not build (tests//negative/password_iterations).
    assert_equal(_storable_iterations[MIN_STORED_ITERATIONS](), MIN_STORED_ITERATIONS)
    assert_equal(_storable_iterations[MAX_STORED_ITERATIONS](), MAX_STORED_ITERATIONS)
    assert_equal(_storable_iterations[PBKDF2_ITERATIONS](), PBKDF2_ITERATIONS)


def test_upper_case_hex_is_read() raises:
    assert_true(
        PasswordHash.from_encoded(
            _stored("600000", String(_SALT_A).upper(), String(_KEY_600000).upper())
        ).verify(_PW)
    )


def test_password_is_its_bytes() raises:
    var empty = PasswordHash.from_encoded(_stored("600000", _SALT_F, _KEY_EMPTY))
    assert_true(empty.verify(""), "the empty password is a password")
    assert_false(empty.verify(" "))
    var cafe = PasswordHash.from_encoded(_stored("600000", _SALT_F, _KEY_CAFE_NFC))
    assert_true(cafe.verify(String("caf") + chr(0xE9) + " au lait"), "precomposed accent")
    assert_false(
        cafe.verify(String("cafe") + chr(0x301) + " au lait"),
        "a decomposed accent is another password",
    )


def test_long_key_is_the_hmac_key() raises:
    var a64 = PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_A64))
    assert_true(a64.verify(_repeat("a", 64)), "64 bytes: the key as given")
    var a65 = PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_A65))
    assert_true(a65.verify(_repeat("a", 65)), "65 bytes: the key HMAC hashes first")


def test_password_length_cap() raises:
    assert_equal(MAX_PASSWORD_BYTES, 1024)
    var longest = _repeat("a", 1024)
    var h = PasswordHash.create(longest)
    assert_true(h.verify(longest), "1024 bytes is hashed and verified")
    var over = _repeat("a", 1025)
    with assert_raises(contains="longer than 1024 bytes"):
        _ = PasswordHash.create(over)
    # Its correct value still fails: the length is refused before deriving.
    assert_false(PasswordHash.from_encoded(_stored("600000", _SALT_A, _KEY_A1025)).verify(over))
    assert_false(PasswordHash.dummy().verify(over), "and the dummy refuses it the same way")
    # 1025 bytes in 2-byte characters.
    var wide_over = _repeat("a", 1) + _repeat(chr(0xE9), 512)
    assert_equal(wide_over.byte_length(), 1025)
    assert_false(h.verify(wide_over))


def _malformed() -> List[String]:
    var good_key = String(_KEY_600000)
    var out = List[String]()
    out.append(String(""))
    out.append(String("pbkdf2_sha256"))
    out.append(String(_PW))
    # Field count.
    out.append(String("pbkdf2_sha256$600000$") + _SALT_A)
    out.append(_stored("600000", _SALT_A, good_key) + "$")
    out.append(_stored("600000", _SALT_A, good_key + "$00"))
    out.append(String("$") + _stored("600000", _SALT_A, good_key))
    # Scheme.
    out.append(String("pbkdf2_sha1$600000$") + _SALT_A + "$" + good_key)
    out.append(String("PBKDF2_SHA256$600000$") + _SALT_A + "$" + good_key)
    out.append(String("pbkdf2_sha256 $600000$") + _SALT_A + "$" + good_key)
    out.append(String("$600000$") + _SALT_A + "$" + good_key)
    # Iteration field.
    out.append(_stored("", _SALT_A, good_key))
    out.append(_stored("0", _SALT_A, good_key))
    out.append(_stored("000", _SALT_A, good_key))
    out.append(_stored("-600000", _SALT_A, good_key))
    out.append(_stored("+600000", _SALT_A, good_key))
    out.append(_stored(" 600000", _SALT_A, good_key))
    out.append(_stored("600000 ", _SALT_A, good_key))
    out.append(_stored("6e5", _SALT_A, good_key))
    out.append(_stored("600_000", _SALT_A, good_key))
    out.append(_stored("６００００", _SALT_A, good_key))
    # 19 digits: longer than any count that is read.
    out.append(_stored("0000000000000600000", _SALT_A, good_key))
    # Salt: width and digits.
    out.append(_stored("600000", "", good_key))
    out.append(_stored("600000", _head(String(_SALT_A), 30), good_key))
    out.append(_stored("600000", _head(String(_SALT_A), 31), good_key))
    out.append(_stored("600000", _SALT_A + "0", good_key))
    out.append(_stored("600000", _SALT_A + "00", good_key))
    out.append(_stored("600000", _head(String(_SALT_A), 31) + "g", good_key))
    out.append(_stored("600000", _head(String(_SALT_A), 30) + "é", good_key))
    # Key: width and digits.
    out.append(_stored("600000", _SALT_A, ""))
    out.append(_stored("600000", _SALT_A, _head(good_key, 62)))
    out.append(_stored("600000", _SALT_A, good_key + "00"))
    out.append(_stored("600000", _SALT_A, _head(good_key, 63) + "z"))
    out.append(_stored("600000", _SALT_A, _head(good_key, 62) + "0x"))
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
    var zeros_16 = _repeat("00", SALT_BYTES)
    var zeros_32 = _repeat("00", DERIVED_KEY_BYTES)
    var d = PasswordHash.dummy()
    assert_equal(d.as_str(), _stored("600000", zeros_16, zeros_32))
    assert_false(d.verify(_PW), "the dummy refuses a password")


def main() raises:
    test_create_then_verify()
    test_distinct_salts()
    test_independent_values_verify()
    test_iteration_count_read_from_hash()
    test_stored_count_range()
    test_written_count_held_to_stored_range()
    test_upper_case_hex_is_read()
    test_password_is_its_bytes()
    test_long_key_is_the_hmac_key()
    test_password_length_cap()
    test_malformed_value_fails_sign_in()
    test_dummy()
    print("test_password_hash: OK")

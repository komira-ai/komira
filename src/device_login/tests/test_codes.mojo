# =============================================================================
# test_codes.mojo -- the device code, the user code and the refresh token.
# =============================================================================
#
# Each test pins the entropy, so it asserts exact strings; nothing reads the
# system's randomness except the last test.
#
#   test_alphabet
#       the alphabet is A to Z and 2 to 9 without 0, O, 1, I and L: 31
#       distinct characters
#   test_user_code_from_pinned_bytes
#       bytes 0 to 7 give ABCD-EFGH; bytes 30, 31, 61, 62 and 247 map to the
#       last, first, last, first and last character (b % 31)
#   test_every_character_reachable_at_every_position
#       for each of the 31 characters and each of the 8 positions, the byte
#       of that character's index at that position draws it there
#   test_eight_bytes_per_character
#       over the 248 bytes kept, each character is drawn by exactly 8: no
#       character is likelier than another
#   test_high_bytes_drawn_again
#       each byte from 248 to 255, placed before the first, the fourth, the
#       fifth and the last character, is drawn again; the code is the one
#       the kept bytes give, and the draws counted include the refused ones
#   test_device_code_and_refresh_token
#       32 pinned bytes, 0x00 and 0xff included, as 64 lowercase hex
#       characters, for both
#   test_bad_draws_make_no_code
#       a draw one byte short raises ERR_ENTROPY_LENGTH naming the lengths,
#       and a failed draw raises the source's error, for each generator
#   test_system_codes_differ
#       two device codes and two user codes from the system CSPRNG differ,
#       and each user code has the shape XXXX-XXXX
# =============================================================================

from std.testing import assert_equal, assert_true

from login_tokens import SystemTokenEntropy, TokenEntropy

from device_login import (
    ERR_ENTROPY_LENGTH,
    USER_CODE_ALPHABET,
    USER_CODE_CHARS,
    generate_device_code,
    generate_refresh_token,
    generate_user_code,
)


struct Pinned(TokenEntropy):
    """Hands out `bytes` in order; with `short`, each draw is one byte short;
    with `fail`, each draw raises."""

    var bytes: List[UInt8]
    var next: Int
    var short: Bool
    var fail: Bool
    var draws: Int

    def __init__(out self, var bytes: List[UInt8], short: Bool = False, fail: Bool = False):
        self.bytes = bytes^
        self.next = 0
        self.short = short
        self.fail = fail
        self.draws = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        self.draws += 1
        if self.fail:
            raise Error("test entropy: unavailable")
        var n = count - 1 if self.short else count
        var out = List[UInt8]()
        for _ in range(n):
            out.append(self.bytes[self.next])
            self.next += 1
        return out^


def _bytes(*values: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def _repeat(value: Int, count: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(count):
        out.append(UInt8(value))
    return out^


def _char(i: Int) -> String:
    var text = String(USER_CODE_ALPHABET)
    return String(chr(Int(text.as_bytes()[i])))


def _code(var bytes: List[UInt8]) raises -> String:
    var entropy = Pinned(bytes^)
    return generate_user_code(entropy)


def test_alphabet() raises:
    var text = String(USER_CODE_ALPHABET)
    assert_equal(text, "ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    assert_equal(text.byte_length(), 31)
    assert_equal(USER_CODE_CHARS, 8)
    var left_out = String("0O1IL")
    for i in range(left_out.byte_length()):
        var banned = String(chr(Int(left_out.as_bytes()[i])))
        assert_true(text.find(banned).or_else(-1) < 0, "the alphabet leaves out " + banned)
    for i in range(31):
        for j in range(i + 1, 31):
            assert_true(_char(i) != _char(j), "the characters are distinct")


def test_user_code_from_pinned_bytes() raises:
    assert_equal(_code(_bytes(0, 1, 2, 3, 4, 5, 6, 7)), "ABCD-EFGH")
    # 30 is the last index; 31 wraps to the first; 247 = 7 * 31 + 30.
    assert_equal(_code(_bytes(30, 31, 61, 62, 247, 8, 9, 10)), "9A9A-9JKM")


def test_every_character_reachable_at_every_position() raises:
    for c in range(31):
        for pos in range(USER_CODE_CHARS):
            var bytes = _repeat(0, USER_CODE_CHARS)
            bytes[pos] = UInt8(c)
            var code = _code(bytes^)
            var at = pos if pos < 4 else pos + 1
            assert_equal(
                String(chr(Int(code.as_bytes()[at]))),
                _char(c),
                "character " + String(c) + " at position " + String(pos),
            )


def test_eight_bytes_per_character() raises:
    var counts = List[Int](length=31, fill=0)
    for b in range(248):
        var code = _code(_bytes(b, 0, 0, 0, 0, 0, 0, 0))
        var first = String(chr(Int(code.as_bytes()[0])))
        for c in range(31):
            if _char(c) == first:
                counts[c] += 1
    for c in range(31):
        assert_equal(counts[c], 8, "bytes that draw " + _char(c))


def test_high_bytes_drawn_again() raises:
    for high in range(248, 256):
        var bytes = List[UInt8]()
        bytes.append(UInt8(high))
        for i in range(8):
            if i == 3 or i == 4 or i == 7:
                bytes.append(UInt8(high))
            bytes.append(UInt8(i))
        var entropy = Pinned(bytes^)
        assert_equal(generate_user_code(entropy), "ABCD-EFGH", "byte " + String(high) + " is drawn again")
        assert_equal(entropy.draws, 12, "eight kept and four refused draws")


def _ramp() -> List[UInt8]:
    """Bytes 0x00, 0x11, ..., 0xff and on: 32 bytes."""
    var out = List[UInt8]()
    for i in range(32):
        out.append(UInt8((i * 17) % 256 if i < 16 else 255 - i))
    return out^


def test_device_code_and_refresh_token() raises:
    var want = String(
        "00112233445566778899aabbccddeeff" + "efeeedecebeae9e8e7e6e5e4e3e2e1e0"
    )
    var a = Pinned(_ramp())
    assert_equal(generate_device_code(a), want)
    var b = Pinned(_ramp())
    assert_equal(generate_refresh_token(b), want)
    assert_equal(want.byte_length(), 64)


def _raises(var entropy: Pinned, which: Int) -> String:
    try:
        if which == 0:
            _ = generate_device_code(entropy)
        elif which == 1:
            _ = generate_refresh_token(entropy)
        else:
            _ = generate_user_code(entropy)
    except e:
        return String(e)
    return String("no error")


def test_bad_draws_make_no_code() raises:
    var lengths = List[String]()
    lengths.append(String(ERR_ENTROPY_LENGTH) + "31 for 32")
    lengths.append(String(ERR_ENTROPY_LENGTH) + "31 for 32")
    lengths.append(String(ERR_ENTROPY_LENGTH) + "0 for 1")
    for which in range(3):
        assert_equal(_raises(Pinned(_repeat(1, 64), short=True), which), lengths[which])
        assert_equal(_raises(Pinned(_repeat(1, 64), fail=True), which), "test entropy: unavailable")


def test_system_codes_differ() raises:
    var entropy = SystemTokenEntropy()
    var a = generate_device_code(entropy)
    var b = generate_device_code(entropy)
    assert_equal(a.byte_length(), 64)
    assert_true(a != b, "two device codes differ")
    var u = generate_user_code(entropy)
    var v = generate_user_code(entropy)
    assert_equal(u.byte_length(), 9)
    assert_equal(String(chr(Int(u.as_bytes()[4]))), "-")
    assert_equal(v.byte_length(), 9)
    assert_equal(String(chr(Int(v.as_bytes()[4]))), "-")
    # 31^8 codes: two equal draws would be a broken source.
    assert_true(u != v, "two user codes differ")


def main() raises:
    test_alphabet()
    test_user_code_from_pinned_bytes()
    test_every_character_reachable_at_every_position()
    test_eight_bytes_per_character()
    test_high_bytes_drawn_again()
    test_device_code_and_refresh_token()
    test_bad_draws_make_no_code()
    test_system_codes_differ()
    print("PASS device_login test_codes")

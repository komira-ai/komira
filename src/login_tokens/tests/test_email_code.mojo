# =============================================================================
# login_tokens/tests/test_email_code.mojo — 6-digit email codes without modulo
# bias.
# =============================================================================
#
# A scripted entropy hands out a fixed list of bytes, one per draw, so each test
# asserts the exact code:
#   * byte b below 250 is digit b % 10, one byte per digit, leading zeros kept;
#   * every byte 250 to 255 is refused and another drawn, at the start, between
#     digits and at the end of a code, so it never shifts a digit;
#   * every digit value is reachable at every position, and over the bytes 0 to
#     249 each digit comes from exactly 25 of them;
#   * a draw of the wrong length, or a failed draw, makes no code;
#   * the system CSPRNG gives 6 decimal digits.
# =============================================================================

from std.testing import assert_equal, assert_raises, assert_true

from login_tokens import (
    EMAIL_CODE_DIGITS,
    SystemTokenEntropy,
    TokenEntropy,
    generate_email_code,
)


struct _Scripted(TokenEntropy):
    """Hands out `bytes` in order, one per draw of one byte; raises when they
    run out. With `width`, each draw returns that many bytes instead."""

    var bytes: List[UInt8]
    var next: Int
    var width: Int

    def __init__(out self, var bytes: List[UInt8], width: Int = -1):
        self.bytes = bytes^
        self.next = 0
        self.width = width

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var n = count if self.width < 0 else self.width
        var out = List[UInt8]()
        for _ in range(n):
            if self.next >= len(self.bytes):
                raise Error("test entropy: script exhausted")
            out.append(self.bytes[self.next])
            self.next += 1
        return out^


def _bytes(values: List[Int]) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def test_each_byte_below_250_is_one_digit() raises:
    var e = _Scripted(_bytes([0, 11, 22, 133, 244, 249]))
    assert_equal(generate_email_code(e), "012349")
    assert_equal(e.next, 6)
    assert_equal(EMAIL_CODE_DIGITS, 6)


def test_leading_zeros_are_kept() raises:
    var e = _Scripted(_bytes([0, 10, 20, 30, 40, 51]))
    var code = generate_email_code(e)
    assert_equal(code, "000001")
    assert_equal(code.byte_length(), 6)
    var z = _Scripted(_bytes([0, 0, 0, 0, 0, 0]))
    assert_equal(generate_email_code(z), "000000")


def test_bytes_from_250_are_drawn_again() raises:
    # Each of 250 to 255 refused: before the first digit, between digits and
    # before the last; the digits kept are the bytes below 250 in order.
    var e = _Scripted(
        _bytes([250, 255, 1, 251, 2, 252, 253, 3, 4, 5, 254, 249])
    )
    assert_equal(generate_email_code(e), "123459")
    assert_equal(e.next, 12)


def test_a_code_stops_after_its_sixth_digit() raises:
    # A refused byte after the sixth digit is not drawn.
    var e = _Scripted(_bytes([9, 8, 7, 6, 5, 4, 255]))
    assert_equal(generate_email_code(e), "987654")
    assert_equal(e.next, 6)


def test_every_digit_is_reachable_at_every_position() raises:
    # For each digit d and position p: a code whose position p is d.
    for d in range(10):
        for p in range(EMAIL_CODE_DIGITS):
            var vals = List[Int]()
            for q in range(EMAIL_CODE_DIGITS):
                # Position p gets byte 240 + d (the highest bytes kept);
                # the others get 0.
                vals.append(240 + d if q == p else 0)
            var e = _Scripted(_bytes(vals))
            var want = String()
            for q in range(EMAIL_CODE_DIGITS):
                want += String(d) if q == p else String("0")
            assert_equal(generate_email_code(e), want)


def test_bytes_below_250_map_25_to_each_digit() raises:
    # Bytes 0 to 249 then 0 to 49: 300 bytes, 50 codes. Each digit comes from
    # 25 bytes of 0 to 249 and 5 of 0 to 49, so it appears exactly 30 times.
    var vals = List[Int]()
    for b in range(250):
        vals.append(b)
    for b in range(50):
        vals.append(b)
    var e = _Scripted(_bytes(vals))
    var counts = List[Int](length=10, fill=0)
    for _ in range(50):
        var code = generate_email_code(e)
        assert_equal(code.byte_length(), EMAIL_CODE_DIGITS)
        for c in code.as_bytes():
            counts[Int(c) - ord("0")] += 1
    for d in range(10):
        assert_equal(counts[d], 30, "digit " + String(d))
    assert_equal(e.next, 300)


def test_a_wrong_length_draw_makes_no_code() raises:
    var empty = _Scripted(_bytes([1, 2, 3]), width=0)
    with assert_raises(contains="LoginTokenError: entropy returned 0 bytes, wanted 1"):
        _ = generate_email_code(empty)
    var wide = _Scripted(_bytes([1, 2, 3]), width=2)
    with assert_raises(contains="LoginTokenError: entropy returned 2 bytes, wanted 1"):
        _ = generate_email_code(wide)


def test_a_failed_draw_makes_no_code() raises:
    # Five digits, then the script runs out: the error, not a short code.
    var e = _Scripted(_bytes([1, 2, 3, 4, 5]))
    with assert_raises(contains="test entropy: script exhausted"):
        _ = generate_email_code(e)


def test_system_entropy_gives_six_decimal_digits() raises:
    var sys = SystemTokenEntropy()
    for _ in range(20):
        var code = generate_email_code(sys)
        assert_equal(code.byte_length(), EMAIL_CODE_DIGITS)
        for c in code.as_bytes():
            assert_true(c >= UInt8(ord("0")) and c <= UInt8(ord("9")))


def main() raises:
    test_each_byte_below_250_is_one_digit()
    test_leading_zeros_are_kept()
    test_bytes_from_250_are_drawn_again()
    test_a_code_stops_after_its_sixth_digit()
    test_every_digit_is_reachable_at_every_position()
    test_bytes_below_250_map_25_to_each_digit()
    test_a_wrong_length_draw_makes_no_code()
    test_a_failed_draw_makes_no_code()
    test_system_entropy_gives_six_decimal_digits()
    print("PASS login_tokens test_email_code")

# =============================================================================
# test_rfc6238_sha256_vectors.mojo — totp_generate gives RFC 6238's SHA-256
# codes.
# =============================================================================
#
# RFC 6238 appendix B lists 8-digit SHA-256 codes for the 32-byte ASCII seed
# "12345678901234567890123456789012" at six times. A 6-digit code is the last
# six digits of the 8-digit one (both are the same 31-bit value modulo a power
# of ten), so each must equal those digits. What each case catches:
# - the six appendix times: a little-endian counter, the wrong truncation
#   offset (not the last byte's low 4 bits), a high bit not masked, HMAC-SHA1
#   in place of HMAC-SHA256, or a seed cut to 20 bytes;
# - 1111111109 gives 084774: a code that drops its leading zero;
# - the step: every second of one 30-second step gives one code, and the next
#   step another; a negative time counts down from step -1 (floor division,
#   not division toward zero), so -1 s and -30 s share a code and 0 s does
#   not;
# - a key longer than HMAC's 64-byte block, hashed first as RFC 2104 says;
# - every code is exactly six ASCII digits.
# The expected codes were computed with an independent HMAC-SHA256.
# =============================================================================

from std.testing import assert_equal, assert_not_equal, assert_true

from totp import TOTP_DIGITS, TOTP_STEP_SECONDS, totp_generate


def _rfc_seed() -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(String("12345678901234567890123456789012").as_bytes()))
    return out^


def test_appendix_b_sha256_codes() raises:
    var seed = _rfc_seed()
    assert_equal(totp_generate(Span(seed), Int64(59)), "119246")
    assert_equal(totp_generate(Span(seed), Int64(1111111109)), "084774")
    assert_equal(totp_generate(Span(seed), Int64(1111111111)), "062674")
    assert_equal(totp_generate(Span(seed), Int64(1234567890)), "819424")
    assert_equal(totp_generate(Span(seed), Int64(2000000000)), "698825")
    assert_equal(totp_generate(Span(seed), Int64(20000000000)), "737706")


def test_one_code_per_step() raises:
    var seed = _rfc_seed()
    # Step 1 is 30..59 s; step 2 starts at 60 s.
    assert_equal(totp_generate(Span(seed), Int64(30)), "119246")
    assert_equal(totp_generate(Span(seed), Int64(45)), "119246")
    assert_equal(totp_generate(Span(seed), Int64(60)), "882438")
    assert_equal(totp_generate(Span(seed), Int64(0)), "920136")
    assert_equal(totp_generate(Span(seed), Int64(29)), "920136")
    assert_equal(TOTP_STEP_SECONDS, Int64(30))


def test_negative_time_is_step_minus_one() raises:
    var seed = _rfc_seed()
    assert_equal(totp_generate(Span(seed), Int64(-1)), "635627")
    assert_equal(totp_generate(Span(seed), Int64(-30)), "635627")
    assert_not_equal(
        totp_generate(Span(seed), Int64(-1)),
        totp_generate(Span(seed), Int64(0)),
    )


def test_key_longer_than_a_block() raises:
    var key = List[UInt8]()
    for i in range(100):
        key.append(UInt8(i))
    assert_equal(totp_generate(Span(key), Int64(1111111111)), "120866")


def test_codes_are_six_ascii_digits() raises:
    var seed = _rfc_seed()
    var t = Int64(0)
    while t < Int64(3000):
        var code = totp_generate(Span(seed), t)
        assert_equal(code.byte_length(), TOTP_DIGITS)
        var b = code.as_bytes()
        for i in range(len(b)):
            assert_true(b[i] >= UInt8(ord("0")) and b[i] <= UInt8(ord("9")))
        t += TOTP_STEP_SECONDS
    assert_equal(TOTP_DIGITS, 6)


def main() raises:
    test_appendix_b_sha256_codes()
    test_one_code_per_step()
    test_negative_time_is_step_minus_one()
    test_key_longer_than_a_block()
    test_codes_are_six_ascii_digits()
    print("PASS totp test_rfc6238_sha256_vectors")

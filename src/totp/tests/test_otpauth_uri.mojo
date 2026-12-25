# =============================================================================
# test_otpauth_uri.mojo — the provisioning URI and the secret.
# =============================================================================
#
# What each case catches:
# - the whole URI, byte for byte: a missing or reordered parameter, an
#   algorithm other than SHA256, digits or period other than 6 and 30, the
#   label's colon not written %3A, or the issuer missing from the query;
# - percent-encoding: each reserved character a label holds (space, `:`, `@`,
#   `/`, `?`, `&`, `=`, `#`, `%`, `+`) becomes %XX in upper case, a two-byte
#   UTF-8 character becomes two escapes, and the unreserved `-._~`, letters
#   and digits stay as they are;
# - an empty issuer and account still give a well-formed URI;
# - totp_secret_b32: RFC 6238's 20-byte seed as unpadded upper-case base32,
#   which encoding.base32_decode turns back into the same bytes;
# - totp_secret_generate: 20 bytes, and two secrets differ (an all-zero or
#   fixed secret fails).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding import base32_decode
from totp import (
    TOTP_SECRET_BYTES,
    otpauth_uri,
    totp_secret_b32,
    totp_secret_generate,
)


def test_whole_uri() raises:
    assert_equal(
        otpauth_uri("Example", "alice@example.com", "JBSWY3DPEHPK3PXP"),
        "otpauth://totp/Example%3Aalice%40example.com?secret=JBSWY3DPEHPK3PXP"
        "&issuer=Example&algorithm=SHA256&digits=6&period=30",
    )


def test_label_and_issuer_are_percent_encoded() raises:
    assert_equal(
        otpauth_uri("Acme Co: Lab", "a/b?c&d=e#f%g+h", "AB"),
        "otpauth://totp/Acme%20Co%3A%20Lab%3Aa%2Fb%3Fc%26d%3De%23f%25g%2Bh"
        "?secret=AB&issuer=Acme%20Co%3A%20Lab"
        "&algorithm=SHA256&digits=6&period=30",
    )
    # U+00E9 is the two UTF-8 bytes C3 A9.
    assert_equal(
        otpauth_uri("Café", "x-y.z_w~09AZaz", "AB"),
        "otpauth://totp/Caf%C3%A9%3Ax-y.z_w~09AZaz"
        "?secret=AB&issuer=Caf%C3%A9&algorithm=SHA256&digits=6&period=30",
    )


def test_empty_issuer_and_account() raises:
    assert_equal(
        otpauth_uri("", "", "AB"),
        "otpauth://totp/%3A?secret=AB&issuer=&algorithm=SHA256&digits=6"
        "&period=30",
    )


def test_secret_base32_round_trip() raises:
    var seed = List[UInt8]()
    seed.extend(Span(String("12345678901234567890").as_bytes()))
    var b32 = totp_secret_b32(Span(seed))
    assert_equal(b32, "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
    var back = base32_decode(b32)
    assert_equal(len(back), len(seed))
    for i in range(len(seed)):
        assert_equal(back[i], seed[i])


def test_generated_secret() raises:
    var a = totp_secret_generate()
    var b = totp_secret_generate()
    assert_equal(len(a), TOTP_SECRET_BYTES)
    assert_equal(len(b), TOTP_SECRET_BYTES)
    assert_equal(TOTP_SECRET_BYTES, 20)
    var same = True
    var all_zero = True
    for i in range(TOTP_SECRET_BYTES):
        if a[i] != b[i]:
            same = False
        if a[i] != UInt8(0):
            all_zero = False
    assert_false(same)
    assert_false(all_zero)
    # Twenty bytes are 32 base32 characters with no padding.
    var b32 = totp_secret_b32(Span(a))
    assert_equal(b32.byte_length(), 32)
    assert_true(b32.find("=").or_else(-1) < 0)


def main() raises:
    test_whole_uri()
    test_label_and_issuer_are_percent_encoded()
    test_empty_issuer_and_account()
    test_secret_base32_round_trip()
    test_generated_secret()
    print("PASS totp test_otpauth_uri")

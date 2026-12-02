# =============================================================================
# webpush/tests/test_vapid.mojo: the VAPID token and header (RFC 8292)
# =============================================================================
#
# The key is RFC 8291 section 5's application-server key, so its public half
# is the one that RFC prints. The signature is RFC 6979 deterministic, so a
# token is the same bytes every time; it is checked by verifying it under the
# public key (`crypto.ecdsa_p256_verify`), and a token whose claims were
# changed after signing does not verify.
#
#   test_vapid_token_shape          header and claims byte for byte, the
#                                   signature verifying, the Authorization
#                                   header's exact form, the same token twice.
#   test_vapid_audience             the origin of each endpoint form.
#   test_vapid_key_failure_raises   each refusal of a private key with its
#                                   exact message, and the accepting side of
#                                   each limit (1 and n - 1, padding).
#   test_vapid_subject_refusals     each refusal of a subject and of an
#                                   expiry, and the forms accepted.
#   test_system_clock_reads         the system clock reads after the epoch.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from crypto import hex_lower
from crypto.ecdsa_p256 import ecdsa_p256_verify
from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_client.url import Url

from webpush import (
    VAPID_TOKEN_LIFETIME_SECONDS,
    SystemVapidClock,
    VapidClock,
    VapidKey,
    check_vapid_subject,
    p256_public_key,
    vapid_audience,
)


comptime _KEY = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
comptime _PUBLIC = "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
comptime _HEADER_SEGMENT = "eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9"
comptime _AUD = "https://push.example.net"
comptime _SUB = "mailto:push-ops@example.com"
comptime _EXP = 1_790_043_200
# The P-256 group order n, big-endian.
comptime _N_HEX = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"


def _hex_byte(c: UInt8) -> UInt8:
    if c >= UInt8(ord("a")):
        return c - UInt8(ord("a")) + 10
    return c - UInt8(ord("0"))


def _array_of_hex(hex: String) -> Array[UInt8, 32]:
    var b = hex.as_bytes()
    var out = Array[UInt8, 32](fill=UInt8(0))
    for i in range(32):
        out[i] = _hex_byte(b[2 * i]) * 16 + _hex_byte(b[2 * i + 1])
    return out^


def _b64_of(a: Array[UInt8, 32]) -> String:
    return base64_url_encode_nopad(Span[UInt8](a))


def _refusal_of_key(text: String) -> String:
    try:
        _ = VapidKey.from_base64url(text)
    except e:
        return String(e)
    return String("<accepted>")


def _segments(token: String) raises -> List[String]:
    var out = List[String]()
    for part in token.split("."):
        out.append(String(part))
    return out^


def _verifies(key: VapidKey, token: String) raises -> Bool:
    var parts = _segments(token)
    if len(parts) != 3:
        return False
    var signing_input = parts[0] + "." + parts[1]
    var sig = base64_url_decode_nopad(parts[2])
    var public = key.public_key()
    var xy = List[UInt8](capacity=64)
    for i in range(64):
        xy.append(public[1 + i])
    return ecdsa_p256_verify(
        Span[UInt8](xy), signing_input.as_bytes(), Span[UInt8](sig)
    )


def test_vapid_token_shape() raises:
    var key = VapidKey.from_base64url(_KEY)
    assert_equal(key.public_key_base64url(), _PUBLIC)
    var token = key.jwt(_AUD, _EXP, _SUB)
    var parts = _segments(token)
    assert_equal(len(parts), 3)
    assert_equal(parts[0], _HEADER_SEGMENT)
    var header = base64_url_decode_nopad(parts[0])
    assert_equal(
        String(StringSlice(from_utf8=Span[UInt8](header))),
        '{"typ":"JWT","alg":"ES256"}',
    )
    var claims = base64_url_decode_nopad(parts[1])
    assert_equal(
        String(StringSlice(from_utf8=Span[UInt8](claims))),
        '{"aud":"https://push.example.net","exp":1790043200,'
        + '"sub":"mailto:push-ops@example.com"}',
    )
    assert_equal(len(base64_url_decode_nopad(parts[2])), 64)
    assert_true(_verifies(key, token), "the token verifies under the key")
    # Deterministic: the same inputs sign the same bytes.
    assert_equal(key.jwt(_AUD, _EXP, _SUB), token)
    # Claims changed after signing do not verify.
    var forged_claims = base64_url_encode_nopad(
        String(
            '{"aud":"https://push.example.org","exp":1790043200,'
            + '"sub":"mailto:push-ops@example.com"}'
        ).as_bytes()
    )
    assert_false(
        _verifies(key, parts[0] + "." + forged_claims + "." + parts[2]),
        "a token for another audience",
    )
    assert_equal(
        key.authorization(_AUD, _EXP, _SUB),
        String("vapid t=") + token + ", k=" + _PUBLIC,
    )
    assert_equal(VAPID_TOKEN_LIFETIME_SECONDS, 43200)


def _audience_of(endpoint: String) raises -> String:
    return vapid_audience(Url.parse(endpoint))


def test_vapid_audience() raises:
    assert_equal(
        _audience_of("https://push.example.net/wpush/v2/abc?x=1"),
        "https://push.example.net",
    )
    assert_equal(_audience_of("https://Push.EXAMPLE.net/x"), "https://push.example.net")
    assert_equal(_audience_of("https://push.example.net:443/x"), "https://push.example.net")
    assert_equal(
        _audience_of("https://push.example.net:8443/x"),
        "https://push.example.net:8443",
    )
    assert_equal(_audience_of("http://127.0.0.1:8080/push/ok"), "http://127.0.0.1:8080")
    assert_equal(_audience_of("http://push.example.net:80/"), "http://push.example.net")


def test_vapid_key_failure_raises() raises:
    assert_equal(
        _refusal_of_key("not*base64"),
        "webpush: the VAPID private key is not base64url",
    )
    var short = List[UInt8](length=31, fill=UInt8(1))
    assert_equal(
        _refusal_of_key(base64_url_encode_nopad(Span[UInt8](short))),
        "webpush: the VAPID private key must be 32 bytes, got 31",
    )
    var long = List[UInt8](length=33, fill=UInt8(1))
    assert_equal(
        _refusal_of_key(base64_url_encode_nopad(Span[UInt8](long))),
        "webpush: the VAPID private key must be 32 bytes, got 33",
    )
    assert_equal(
        _refusal_of_key(String("")),
        "webpush: the VAPID private key must be 32 bytes, got 0",
    )
    var zero = Array[UInt8, 32](fill=UInt8(0))
    assert_equal(
        _refusal_of_key(_b64_of(zero)),
        "webpush: the VAPID private key is not in [1, n-1]",
    )
    var n = _array_of_hex(_N_HEX)
    assert_equal(
        _refusal_of_key(_b64_of(n)),
        "webpush: the VAPID private key is not in [1, n-1]",
    )
    var ones = Array[UInt8, 32](fill=UInt8(0xFF))
    assert_equal(
        _refusal_of_key(_b64_of(ones)),
        "webpush: the VAPID private key is not in [1, n-1]",
    )
    var direct = String("<accepted>")
    try:
        _ = VapidKey(Array[UInt8, 32](fill=UInt8(0)))
    except e:
        direct = String(e)
    assert_equal(direct, "webpush: the VAPID private key is not in [1, n-1]")

    # The accepting side: 1 and n - 1, and the key with its padding.
    var one = Array[UInt8, 32](fill=UInt8(0))
    one[31] = UInt8(1)
    var k1 = VapidKey.from_base64url(_b64_of(one))
    var p1 = p256_public_key(Span[UInt8](one))
    var got1 = k1.public_key()
    assert_equal(hex_lower(Span[UInt8](got1)), hex_lower(Span[UInt8](p1)))
    var n_minus_1 = _array_of_hex(_N_HEX)
    n_minus_1[31] = n_minus_1[31] - 1
    var kn = VapidKey(n_minus_1^)
    assert_equal(len(base64_url_decode_nopad(kn.public_key_base64url())), 65)
    var padded = VapidKey.from_base64url(String(_KEY) + "=")
    assert_equal(padded.public_key_base64url(), _PUBLIC)


def _refusal_of_subject(subject: String) -> String:
    try:
        check_vapid_subject(subject)
    except e:
        return String(e)
    return String("<accepted>")


def test_vapid_subject_refusals() raises:
    comptime scheme = "webpush: the VAPID subject must start with mailto: or https://"
    comptime ascii = "webpush: the VAPID subject holds a byte outside visible ASCII"
    assert_equal(_refusal_of_subject(String("")), scheme)
    assert_equal(_refusal_of_subject(String("push-ops@example.com")), scheme)
    assert_equal(_refusal_of_subject(String("http://example.com/contact")), scheme)
    assert_equal(_refusal_of_subject(String("MAILTO:push-ops@example.com")), scheme)
    assert_equal(_refusal_of_subject(String("mailto:push ops@example.com")), ascii)
    assert_equal(_refusal_of_subject(String("mailto:ops@example.com") + chr(0x7F)), ascii)
    assert_equal(_refusal_of_subject(String("mailto:ops") + chr(0x0A) + "@example.com"), ascii)
    assert_equal(_refusal_of_subject(String("mailto:opé@example.com")), ascii)
    assert_equal(_refusal_of_subject(String(_SUB)), "<accepted>")
    assert_equal(_refusal_of_subject(String("https://example.com/contact")), "<accepted>")

    var key = VapidKey.from_base64url(_KEY)
    var refused = String("<signed>")
    try:
        _ = key.jwt(_AUD, _EXP, String("ops@example.com"))
    except e:
        refused = String(e)
    assert_equal(refused, scheme)
    refused = String("<signed>")
    try:
        _ = key.authorization(_AUD, 0, _SUB)
    except e:
        refused = String(e)
    assert_equal(refused, "webpush: the VAPID expiry must be after the epoch")
    refused = String("<signed>")
    try:
        _ = key.jwt(_AUD, -1, _SUB)
    except e:
        refused = String(e)
    assert_equal(refused, "webpush: the VAPID expiry must be after the epoch")
    assert_equal(len(_segments(key.jwt(_AUD, 1, _SUB))), 3)


def _read[K: VapidClock](mut clock: K) -> Int:
    return clock.now_unix_seconds()


def test_system_clock_reads() raises:
    var clock = SystemVapidClock()
    assert_true(_read(clock) > 0, "the system clock reads after the epoch")


def main() raises:
    test_vapid_token_shape()
    print("PASS the VAPID token and header, byte for byte")
    test_vapid_audience()
    print("PASS the audience is the endpoint's origin")
    test_vapid_key_failure_raises()
    print("PASS a key failure raises")
    test_vapid_subject_refusals()
    print("PASS each subject and expiry refusal")
    test_system_clock_reads()
    print("PASS the system clock reads")

# =============================================================================
# test_identity_keyring.mojo: the identity token's keys: `identity_signer`
#   (the EC key id as `kid`), `identity_keyring` (ES256, 300 s, a publish
#   lead of at least 300 s), what `mint_identity_token` refuses, the key set
#   it publishes (public members only), and a rotation through which every
#   issued token keeps verifying until it expires.
# =============================================================================
#
# Keys are P-256 scalars of 31 zero bytes and one last byte (0x40, 0x41).
# Every token is checked as a relying party would: the keyring's rendered
# key set, parsed by jwks, builds an `IdentityTokenVerifier`.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from encoding import base64_url_encode_nopad
from identity_token import (
    IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S,
    IdentityClaim,
    IdentityTokenVerifier,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from jose import JwsSigner, Keyring, ec_key_id, jwk_thumbprint
from json import JSON_ARRAY, JSON_OBJECT, parse_json_value
from jwks import parse_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime SUB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime NOW: Int64 = 1800000000
comptime KEY_A = 0x40
comptime KEY_B = 0x41
comptime UNKNOWN_KID = "JoseError: kid names no key in the set"


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _signer(last: Int) raises -> JwsSigner:
    return identity_signer(SecretValue(Span(_scalar(last))))


def _claim(iat: Int64) raises -> IdentityClaim:
    return IdentityClaim.for_user(
        issuer=ISS, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _verifier(doc: String) raises -> IdentityTokenVerifier:
    return IdentityTokenVerifier(
        parse_jwk_set(doc), issuer=ISS, audience=_id(AUD)
    )


def _err(v: IdentityTokenVerifier, token: String, now: Int64) -> String:
    try:
        _ = v.verify(token, now)
    except e:
        return String(e)
    return String("")


def _ring(last: Int) raises -> Keyring:
    """A keyring whose key `last` signs from NOW."""
    var ring = identity_keyring(publish_lead_s=300, now=NOW - 300)
    ring.rotate(_signer(last), NOW - 300)
    _ = ring.render_jwks(NOW - 300)
    ring.promote(_signer(last).kid(), NOW)
    return ring^


def test_the_signer_names_its_key_by_the_ec_key_id() raises:
    # kid = base64url(SHA-256(x || y)) of the public key, not its RFC 7638
    # thumbprint, and the same key always gives the same kid.
    var s = _signer(KEY_A)
    var jwk = s.public_jwk()
    var xy = jwk.x()
    xy.extend(Span(jwk.y()))
    assert_equal(s.kid(), ec_key_id(Span(xy)))
    assert_false(s.kid() == jwk_thumbprint(jwk))
    assert_equal(s.kid(), _signer(KEY_A).kid())
    assert_false(s.kid() == _signer(KEY_B).kid())
    assert_equal(s.alg(), String("ES256"))


def test_the_signer_refuses_a_key_that_is_not_a_p256_scalar() raises:
    var short = List[UInt8](length=31, fill=UInt8(1))
    var zero = List[UInt8](length=32, fill=UInt8(0))
    var short_err = String("")
    try:
        _ = identity_signer(SecretValue(Span(short)))
    except e:
        short_err = String(e)
    var zero_err = String("")
    try:
        _ = identity_signer(SecretValue(Span(zero)))
    except e:
        zero_err = String(e)
    assert_equal(short_err, "JoseError: an ES256 private key is 32 bytes")
    assert_equal(
        zero_err,
        "JoseError: the ES256 private key is not a scalar from 1 to n - 1",
    )


def test_the_keyring_takes_a_publish_lead_of_at_least_300_seconds() raises:
    assert_equal(IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S, Int64(300))
    var got = List[String]()
    for lead in [Int64(0), Int64(299), Int64(300), Int64(86400), Int64(86401)]:
        try:
            var ring = identity_keyring(publish_lead_s=lead, now=NOW)
            assert_equal(ring.alg(), String("ES256"))
            got.append(String(""))
        except e:
            got.append(String(e))
    var short = String(
        "IdentityTokenError: the publish lead is under 300 seconds"
    )
    assert_equal(got[0], short)
    assert_equal(got[1], short)
    assert_equal(got[2], "")
    assert_equal(got[3], "")
    assert_equal(
        got[4], "JoseError: the keyring publish lead must be 0 to 86400 seconds"
    )


def _mint_err(mut ring: Keyring, claim: IdentityClaim, now: Int64) -> String:
    try:
        _ = mint_identity_token(ring, claim, now)
    except e:
        return String(e)
    return String("")


def test_the_mint_refuses_another_algorithm_no_key_and_a_longer_token() raises:
    # An EdDSA keyring would mint tokens no identity verifier accepts.
    var seed = List[UInt8](length=32, fill=UInt8(7))
    var ed = Keyring(alg="EdDSA", max_token_ttl_s=300, publish_lead_s=0, now=NOW)
    ed.rotate(JwsSigner.eddsa(SecretValue(Span(seed))), NOW)
    _ = ed.render_jwks(NOW)
    ed.promote(ed.staged_kid().value(), NOW)
    assert_equal(
        _mint_err(ed, _claim(NOW), NOW),
        "IdentityTokenError: the keyring does not sign ES256",
    )
    var empty = identity_keyring(publish_lead_s=300, now=NOW)
    assert_equal(
        _mint_err(empty, _claim(NOW), NOW),
        "JoseError: the keyring has no signing key",
    )
    # A claim issued one second after `now` would live 301 s from `now`.
    var ring = _ring(KEY_A)
    assert_equal(
        _mint_err(ring, _claim(NOW + 1), NOW),
        "JoseError: the token would outlive the keyring's max token TTL",
    )
    assert_equal(_mint_err(ring, _claim(NOW), NOW), "")


def test_the_key_set_publishes_no_private_member() raises:
    # Mid-rotation (two keys), every key object holds only public members,
    # and no encoding of either private scalar appears in the document.
    var ring = _ring(KEY_A)
    ring.rotate(_signer(KEY_B), NOW)
    var doc = ring.render_jwks(NOW)
    var obj = parse_json_value(doc)
    assert_equal(obj.kind, JSON_OBJECT)
    assert_equal(len(obj.obj_keys), 1)
    assert_equal(obj.obj_keys[0], String("keys"))
    ref keys = obj.children[0]
    assert_equal(keys.kind, JSON_ARRAY)
    assert_equal(len(keys.children), 2)
    var public = List[String]()
    for name in ["kty", "crv", "x", "y", "kid", "alg", "use"]:
        public.append(String(name))
    for i in range(2):
        ref key = keys.children[i]
        assert_equal(len(key.obj_keys), 7)
        for j in range(len(key.obj_keys)):
            assert_true(key.obj_keys[j] in public, key.obj_keys[j])
    assert_false('"d"' in doc)
    for last in [KEY_A, KEY_B]:
        var d = _scalar(last)
        assert_false(base64_url_encode_nopad(Span(d)) in doc)
    # jwks refuses a set holding a private member, so the parse succeeding
    # is a second, independent check.
    assert_equal(len(parse_jwk_set(doc).keys), 2)


def test_rotation_keeps_every_issued_token_valid_until_it_expires() raises:
    # Key A signs from NOW. Key B is staged at NOW + 100 and may sign only
    # after 300 s in a published set; A then stays published until 360 s
    # (300 s lifetime + jose's 60 s margin) after it stopped signing.
    var ring = _ring(KEY_A)
    var a = _signer(KEY_A).kid()
    var b = _signer(KEY_B).kid()
    var t1 = mint_identity_token(ring, _claim(NOW + 100), NOW + 100)
    var before = ring.render_jwks(NOW + 100)

    # 1. Stage B: both keys are published, A still signs, t1 verifies.
    ring.rotate(_signer(KEY_B), NOW + 100)
    var during = ring.render_jwks(NOW + 100)
    assert_equal(len(parse_jwk_set(during).keys), 2)
    assert_equal(ring.signing_kid().value(), a)
    assert_equal(_err(_verifier(during), t1, NOW + 101), "")

    # 2. B cannot sign before it has been published for the lead.
    var early = String("")
    try:
        ring.promote(b, NOW + 399)
    except e:
        early = String(e)
    assert_equal(
        early,
        "JoseError: the staged key has not been published for the publish lead",
    )
    assert_equal(ring.signing_kid().value(), a)
    var t2 = mint_identity_token(ring, _claim(NOW + 399), NOW + 399)

    # 3. Promote B: A's tokens still verify against the set now published,
    # and B's verify too. A verifier still holding the set from before the
    # rotation would not know B: that is why B is published first.
    ring.promote(b, NOW + 400)
    assert_equal(ring.signing_kid().value(), b)
    assert_equal(ring.retiring_kids()[0], a)
    var after = ring.render_jwks(NOW + 400)
    var t3 = mint_identity_token(ring, _claim(NOW + 400), NOW + 400)
    assert_equal(_err(_verifier(after), t1, NOW + 399), "")
    assert_equal(_err(_verifier(after), t2, NOW + 698), "")
    assert_equal(_err(_verifier(after), t3, NOW + 401), "")
    assert_equal(_err(_verifier(before), t3, NOW + 401), UNKNOWN_KID)

    # 4. A is retired no sooner than 360 s after it stopped signing; then
    # its tokens (all expired by now) name a key no set holds.
    var soon = String("")
    try:
        ring.retire(a, NOW + 759)
    except e:
        soon = String(e)
    assert_equal(
        soon,
        "JoseError: a retiring key stays published for the max token TTL plus"
        " the leeway",
    )
    ring.retire(a, NOW + 760)
    var last = ring.render_jwks(NOW + 760)
    assert_equal(len(parse_jwk_set(last).keys), 1)
    assert_equal(_err(_verifier(last), t2, NOW + 698), UNKNOWN_KID)
    assert_equal(_err(_verifier(last), t3, NOW + 699), "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

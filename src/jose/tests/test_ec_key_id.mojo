# =============================================================================
# test_ec_key_id.mojo: the EC key id `base64url(SHA-256(x || y))`
#   (`ec_key_id`, thumbprint.mojo) and the signer option that names it
#   (`KidForm.ec_xy_sha256()`, signer.mojo), through the signer, the
#   published key set and the `Keyring`.
# =============================================================================
#
# Keys: RFC 7515 appendix A.3's P-256 key (its `d`, `x` and `y`), and the
# scalars 1 and 2 (scalar 1's public key is the P-256 base point G, SEC 2
# section 2.4.2). The expected ids are the SHA-256 of the 64 bytes x || y,
# base64url without padding, computed outside this repository from those
# published coordinates. Every token is checked the way a relying party
# would: the rendered key set is parsed with jwks and a `JwsVerifier`
# pinned to ES256 is built from it.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from encoding import base64_url_decode_nopad
from jose import (
    JOSE_EC_P256_PUBLIC_KEY_BYTES,
    ClaimPolicy,
    JwsSigner,
    JwsVerifier,
    Keyring,
    KidForm,
    ec_key_id,
    jwk_thumbprint,
    verify_jwt,
)
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue


comptime A3_D = "jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI"
comptime A3_X = "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU"
comptime A3_Y = "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"
# base64url(SHA-256(x || y)) of the A.3 key.
comptime A3_EC_KID = "pRD7od25kQCmDC6-0HAhCLP-s9qQtAc-OTDkqaCwIYs"
# Its RFC 7638 thumbprint, for contrast.
comptime A3_THUMBPRINT = "oKIywvGUpTVTyxMQ3bwIIeQUudfr_CkLMjCE19ECD-U"
# base64url(SHA-256(Gx || Gy)), G the P-256 base point (scalar 1's key).
comptime G_EC_KID = "2HXbfe8jIjauxzjGsLs-gBQvXQ_Y9N8k_tbu9cu1DZ8"

comptime T0: Int64 = 1000000
comptime TTL: Int64 = 300
comptime LEAD: Int64 = 300
comptime ISS = "https://issuer.example/a"
comptime AUD = "service-a"
comptime WRONG_LENGTH = (
    "JoseError: an EC key id is taken over a 64-byte P-256 public key (x || y)"
)
comptime HELD = "JoseError: the key is already in the keyring"


def _a3_xy() raises -> List[UInt8]:
    var xy = base64_url_decode_nopad(A3_X)
    xy.extend(Span(base64_url_decode_nopad(A3_Y)))
    return xy^


def _scalar(i: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(i)
    return d^


def _es256(d: List[UInt8], form: KidForm) raises -> JwsSigner:
    return JwsSigner.es256(SecretValue(Span(d)), form)


def _xy_of(key: Jwk) -> List[UInt8]:
    var xy = key.x()
    xy.extend(Span(key.y()))
    return xy^


def _id_err(xy: List[UInt8]) -> String:
    try:
        _ = ec_key_id(Span(xy))
    except e:
        return String(e)
    return String("")


def _payload(now: Int64) -> String:
    return (
        String('{"iss":"')
        + ISS
        + '","aud":"'
        + AUD
        + '","sub":"user-1","iat":'
        + String(now)
        + ',"exp":'
        + String(now + TTL)
        + "}"
    )


def _policy(now: Int64) raises -> ClaimPolicy:
    return ClaimPolicy(
        issuer=ISS,
        audience=AUD,
        accept_typ="JWT",
        now=now,
        leeway_s=0,
        max_ttl_s=TTL,
    )


def _ring() raises -> Keyring:
    return Keyring(
        alg="ES256", max_token_ttl_s=TTL, publish_lead_s=LEAD, now=T0
    )


def _rotate_err(mut ring: Keyring, var signer: JwsSigner, now: Int64) -> String:
    try:
        ring.rotate(signer^, now)
    except e:
        return String(e)
    return String("")


def test_the_ec_key_id_of_a_known_key() raises:
    # The id is SHA-256 over the 64 raw key bytes, untruncated: 43
    # characters. Catches: hashing the JWK JSON instead of the bytes (that
    # is the thumbprint, asserted different here), hashing x alone, a
    # truncated digest, or a padded encoding.
    var xy = _a3_xy()
    assert_equal(len(xy), JOSE_EC_P256_PUBLIC_KEY_BYTES)
    var kid = ec_key_id(Span(xy))
    assert_equal(kid, A3_EC_KID)
    assert_equal(kid.byte_length(), 43)
    var key = Jwk.ec_p256(
        Span(base64_url_decode_nopad(A3_X)), Span(base64_url_decode_nopad(A3_Y))
    )
    assert_equal(jwk_thumbprint(key), A3_THUMBPRINT)
    assert_true(kid != jwk_thumbprint(key), "the two forms differ for one key")
    # The id is a function of the key alone: the same bytes, the same id,
    # and one changed byte, another id.
    assert_equal(ec_key_id(Span(_a3_xy())), A3_EC_KID)
    var flipped = _a3_xy()
    flipped[63] ^= UInt8(1)
    assert_true(ec_key_id(Span(flipped)) != A3_EC_KID, "one byte changes it")


def test_a_key_that_is_not_64_bytes_is_refused() raises:
    # A 63-byte key (one coordinate byte lost), a 65-byte key (the
    # uncompressed SEC 1 form with its 0x04 prefix) and an empty one are
    # refused with the one fixed text; 64 bytes is the only length taken.
    var short = _a3_xy()
    _ = short.pop()
    assert_equal(len(short), 63)
    assert_equal(_id_err(short), WRONG_LENGTH)
    var sec1 = List[UInt8]()
    sec1.append(UInt8(0x04))
    sec1.extend(Span(_a3_xy()))
    assert_equal(len(sec1), 65)
    assert_equal(_id_err(sec1), WRONG_LENGTH)
    assert_equal(_id_err(List[UInt8]()), WRONG_LENGTH)
    assert_equal(_id_err(_a3_xy()), "")


def test_the_signer_option_names_the_ec_key_id() raises:
    # An ES256 signer built with the EC form names ec_key_id(x || y) as its
    # kid, publishes it in its JWK and stamps it in every header. Catches:
    # the option ignored (the thumbprint published), or the header and the
    # published key naming different ids.
    var signer = _es256(base64_url_decode_nopad(A3_D), KidForm.ec_xy_sha256())
    assert_equal(signer.kid(), A3_EC_KID)
    var pub = signer.public_jwk()
    assert_equal(pub.kid().value(), A3_EC_KID)
    assert_equal(ec_key_id(Span(_xy_of(pub))), A3_EC_KID)
    assert_equal(pub.alg().value(), "ES256")
    assert_equal(pub.key_use().value(), "sig")
    assert_equal(
        signer.header_json(Optional[String]("JWT")),
        String('{"alg":"ES256","kid":"') + A3_EC_KID + '","typ":"JWT"}',
    )
    # Scalar 1's key is the base point G: a second, independent vector.
    assert_equal(_es256(_scalar(1), KidForm.ec_xy_sha256()).kid(), G_EC_KID)


def test_the_default_key_id_stays_the_thumbprint() raises:
    # Without the option (and with the thumbprint form named), an ES256
    # signer keeps the RFC 7638 thumbprint: the option is additive.
    var d = base64_url_decode_nopad(A3_D)
    assert_equal(JwsSigner.es256(SecretValue(Span(d))).kid(), A3_THUMBPRINT)
    assert_equal(_es256(d, KidForm.rfc7638_thumbprint()).kid(), A3_THUMBPRINT)
    var general = JwsSigner(alg="ES256", private_key=SecretValue(Span(d)))
    assert_equal(general.kid(), A3_THUMBPRINT)
    var general_ec = JwsSigner(
        alg="ES256",
        private_key=SecretValue(Span(d)),
        kid_form=KidForm.ec_xy_sha256(),
    )
    assert_equal(general_ec.kid(), A3_EC_KID)
    assert_true(KidForm.ec_xy_sha256() == KidForm.ec_xy_sha256())
    assert_true(KidForm.ec_xy_sha256() != KidForm.rfc7638_thumbprint())
    assert_false(KidForm.rfc7638_thumbprint() != KidForm.rfc7638_thumbprint())


def test_the_ec_form_is_refused_for_other_algorithms() raises:
    # The EC key id is defined over a P-256 key only. An EdDSA signer asked
    # for it is refused before any key work, with the thumbprint form still
    # accepted for the same seed.
    var seed = List[UInt8](length=32, fill=UInt8(7))
    var got = String("")
    try:
        _ = JwsSigner(
            alg="EdDSA",
            private_key=SecretValue(Span(seed)),
            kid_form=KidForm.ec_xy_sha256(),
        )
    except e:
        got = String(e)
    assert_equal(got, "JoseError: the EC key id form is for ES256 signers only")
    var ed = JwsSigner(
        alg="EdDSA",
        private_key=SecretValue(Span(seed)),
        kid_form=KidForm.rfc7638_thumbprint(),
    )
    assert_equal(ed.kid(), jwk_thumbprint(ed.public_jwk()))


def test_a_token_under_the_ec_key_id_verifies_through_its_key_set() raises:
    # The token names the EC key id, the rendered set publishes the key
    # under it, and a verifier built from that set selects the key by it.
    var signer = _es256(base64_url_decode_nopad(A3_D), KidForm.ec_xy_sha256())
    var keys = List[Jwk]()
    keys.append(signer.public_jwk())
    var verifier = JwsVerifier("ES256", parse_jwk_set(render_jwk_set(keys)))
    var token = signer.sign(_payload(T0).as_bytes(), Optional[String]("JWT"))
    var v = verify_jwt(token, verifier, _policy(T0))
    assert_equal(v.kid, A3_EC_KID)
    assert_equal(v.subject, "user-1")


def test_the_keyring_publishes_and_signs_under_the_chosen_key_id() raises:
    # A ring of EC-form signers publishes each key under its EC key id,
    # promotes by that id, and signs tokens that name it; after a rotation
    # the former key stays published under its EC key id too.
    var ring = _ring()
    var first = _es256(_scalar(1), KidForm.ec_xy_sha256())
    var first_kid = first.kid()
    assert_equal(first_kid, G_EC_KID)
    ring.rotate(first^, T0)
    var doc = ring.render_jwks(T0)
    var published = parse_jwk_set(doc)
    assert_equal(len(published.keys), 1)
    assert_equal(published.keys[0].kid().value(), G_EC_KID)
    assert_equal(ring.staged_kid().value(), G_EC_KID)
    ring.promote(G_EC_KID, T0 + LEAD)
    assert_equal(ring.signing_kid().value(), G_EC_KID)
    var now = T0 + LEAD
    var token = ring.sign(_payload(now), Optional[String]("JWT"), now)
    var verifier = JwsVerifier("ES256", parse_jwk_set(ring.render_jwks(now)))
    assert_equal(verify_jwt(token, verifier, _policy(now)).kid, G_EC_KID)

    var second = _es256(_scalar(2), KidForm.ec_xy_sha256())
    var second_kid = second.kid()
    var two = _scalar(2)
    var pub2 = JwsSigner.es256(SecretValue(Span(two))).public_jwk()
    assert_equal(second_kid, ec_key_id(Span(_xy_of(pub2))))
    ring.rotate(second^, now)
    _ = ring.render_jwks(now)
    ring.promote(second_kid, now + LEAD)
    var after = parse_jwk_set(ring.render_jwks(now + LEAD))
    assert_equal(len(after.keys), 2)
    assert_equal(after.keys[0].kid().value(), second_kid)
    assert_equal(after.keys[1].kid().value(), G_EC_KID)
    assert_equal(ring.retiring_kids()[0], G_EC_KID)
    # The token the former key signed still verifies against the new set.
    var later = JwsVerifier("ES256", after)
    assert_equal(
        verify_jwt(token, later, _policy(now + 1)).kid, G_EC_KID
    )


def test_the_keyring_refuses_one_key_under_both_key_id_forms() raises:
    # One public key under two kids would be published twice and could be
    # promoted twice. The ring refuses the same key under the other form,
    # whether it is the signing key or a retiring one; a different key in
    # either form is still taken.
    var ring = _ring()
    ring.rotate(_es256(_scalar(1), KidForm.rfc7638_thumbprint()), T0)
    _ = ring.render_jwks(T0)
    var thumb_kid = ring.staged_kid().value()
    ring.promote(thumb_kid, T0 + LEAD)
    var now = T0 + LEAD
    # The signing key, under the EC form.
    assert_equal(
        _rotate_err(ring, _es256(_scalar(1), KidForm.ec_xy_sha256()), now), HELD
    )
    # The same key in its own form is held by kid, as before.
    assert_equal(
        _rotate_err(ring, _es256(_scalar(1), KidForm.rfc7638_thumbprint()), now),
        HELD,
    )
    # Key 2, EC form, is a different key: staged, published, promoted. Key 1
    # is now retiring.
    assert_equal(
        _rotate_err(ring, _es256(_scalar(2), KidForm.ec_xy_sha256()), now), ""
    )
    _ = ring.render_jwks(now)
    ring.promote(ring.staged_kid().value(), now + LEAD)
    assert_equal(ring.retiring_kids()[0], thumb_kid)
    # The retiring key 1, under the EC form: still refused.
    assert_equal(
        _rotate_err(
            ring, _es256(_scalar(1), KidForm.ec_xy_sha256()), now + LEAD
        ),
        HELD,
    )
    # The signing key 2, under the thumbprint form: refused.
    assert_equal(
        _rotate_err(
            ring, _es256(_scalar(2), KidForm.rfc7638_thumbprint()), now + LEAD
        ),
        HELD,
    )
    # Key 3 in the thumbprint form is new.
    assert_equal(
        _rotate_err(
            ring, _es256(_scalar(3), KidForm.rfc7638_thumbprint()), now + LEAD
        ),
        "",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

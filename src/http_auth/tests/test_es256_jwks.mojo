# =============================================================================
# test_es256_jwks.mojo: the key-set filter for an ES256 anchor
#   (`parse_complete_jwks(body, "ES256")` and check 7 in jwks_cache.mojo).
# =============================================================================
#
# An ES256 anchor keeps only the EC P-256 signing entries of a JWK Set: kty
# EC, crv P-256, alg absent or ES256, use absent or sig. An entry of another
# key type, another curve, alg or use is left out; an EC entry it cannot
# classify (crv, alg or use not a string, kid missing or not printable
# ASCII), a repeated kid, or a signing entry jwks skips refuses the whole
# document. Each refusal asserts its exact text. The RS256 filter is
# test_signature_check's.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth.verifier import BearerVerifier, VerifyOutcome
from http_auth.jwks_cache import JwksCache
from http_auth.jwks_fetch import JwksFetcher
from std.testing import TestSuite, assert_equal, assert_true

from http_auth import (
    BearerJwtConfig,
    Es256JwksVerifier,
    FixedAuthClock,
    ScriptedJwksFetcher,
    TrustAnchor,
)
from http_auth.jwks_cache import (
    JwksCache,
    parse_complete_jwks,
    parse_complete_rsa_jwks,
)
from http_auth.reasons import REASON_KEYS_UNAVAILABLE, REASON_OK, REASON_UNKNOWN_KID
from http_auth.testing import ec_jwk_json, ec_public_jwk_parts, sign_es256_compact


comptime _RT = BlockingRuntime[NoopSink]


def _rt_verify[V: BearerVerifier](
    mut verifier: V, token: String
) raises -> VerifyOutcome:
    """`verifier.verify` on the reactor of a BlockingRuntime built for the call."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return verifier.verify[_RT](token, reactor)


def _rt_ensure[F: JwksFetcher](
    mut cache: JwksCache[F], kid: String, now_s: Int64
) raises:
    """`cache.ensure` on the reactor of a BlockingRuntime built for the call."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    cache.ensure[_RT](kid, now_s, reactor)


comptime ISSUER = "https://login.example.com"
comptime AUDIENCE = "service-a"
comptime JWKS_URL = "https://login.example.com/keys"
comptime KID = "ec-1"
comptime NOW: Int64 = 1800000000

comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]

# A 32-byte Ed25519 public key (jwks checks lengths only), so jwks lifts
# an OKP key the ES256 filter must leave out.
comptime _OKP_X = "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _xy() raises -> Tuple[String, String]:
    return ec_public_jwk_parts(_scalar(0x40))


def _ec(members: String) raises -> String:
    """An EC entry of scalar 0x40's key with `members` (each ending in a
    comma) before its `x` and `y`."""
    var xy = _xy()
    return (
        String('{"kty":"EC",')
        + members
        + '"x":"'
        + xy[0]
        + '","y":"'
        + xy[1]
        + '"}'
    )


def _doc(*entries: String) -> String:
    var out = String('{"keys":[')
    for i in range(len(entries)):
        if i > 0:
            out += ","
        out += entries[i]
    return out + "]}"


def _bytes(doc: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(doc.as_bytes()))
    return out^


def _es256_kids(doc: String) raises -> List[String]:
    var keys = parse_complete_jwks(_bytes(doc), String("ES256"))
    var out = List[String]()
    for i in range(len(keys.keys)):
        out.append(keys.keys[i].kid().value())
    return out^


def _refusal(doc: String, alg: String = "ES256") -> String:
    try:
        _ = parse_complete_jwks(_bytes(doc), alg)
    except e:
        return String(e)
    return String("accepted")


def _tok(kid: String) raises -> String:
    var claims = (
        String('{"iss":"')
        + ISSUER
        + '","aud":"'
        + AUDIENCE
        + '","sub":"user-1","iat":'
        + String(NOW)
        + ',"exp":'
        + String(NOW + 300)
        + "}"
    )
    return sign_es256_compact(
        String('{"alg":"ES256","typ":"JWT","kid":"') + kid + '"}',
        claims,
        _scalar(0x40),
    )


struct _Rig(Movable):
    var fetcher: ScriptedJwksFetcher
    var clock: FixedAuthClock
    var verifier: Verifier

    def __init__(out self) raises:
        var f = ScriptedJwksFetcher()
        var c = FixedAuthClock(NOW)
        var v = Verifier(
            BearerJwtConfig(
                TrustAnchor.es256(String("login"), ISSUER, AUDIENCE, JWKS_URL)
            ),
            f.share(),
            c.share(),
        )
        self.fetcher = f^
        self.clock = c^
        self.verifier = v^


def test_a_mixed_set_keeps_only_the_p256_signing_keys() raises:
    # Left out: an OKP key, an RSA entry, an EC key on P-384, one labelled
    # ES384 and one for encryption. Kept, in document order: the labelled
    # signing key and one with no alg or use.
    var doc = _doc(
        String('{"kty":"OKP","crv":"Ed25519","kid":"okp","x":"') + _OKP_X + '"}',
        String('{"kty":"RSA","kid":"rsa","n":"AQAB","e":"AQAB"}'),
        _ec('"crv":"P-384","kid":"p384",'),
        _ec('"crv":"P-256","alg":"ES384","kid":"es384",'),
        _ec('"crv":"P-256","use":"enc","kid":"enc",'),
        ec_jwk_json(_scalar(0x40), String(KID)),
        _ec('"crv":"P-256","kid":"bare",'),
    )
    var kids = _es256_kids(doc)
    assert_equal(len(kids), 2)
    assert_equal(kids[0], String(KID))
    assert_equal(kids[1], String("bare"))


def test_an_ec_entry_that_cannot_be_classified_refuses_the_document() raises:
    # Each would let a reader that guessed differently keep a different
    # key, so the whole document is refused.
    assert_equal(
        _refusal(_doc(_ec('"kid":"k",'))), "http_auth: JWKS EC crv is not a string"
    )
    assert_equal(
        _refusal(_doc(_ec('"crv":256,"kid":"k",'))),
        "http_auth: JWKS EC crv is not a string",
    )
    assert_equal(
        _refusal(_doc(_ec('"crv":"P-256","alg":7,"kid":"k",'))),
        "http_auth: JWKS EC alg is not a string",
    )
    assert_equal(
        _refusal(_doc(_ec('"crv":"P-256","use":["sig"],"kid":"k",'))),
        "http_auth: JWKS EC use is not a string",
    )
    assert_equal(
        _refusal(_doc(_ec('"crv":"P-256",'))), "http_auth: JWKS EC kid is not usable"
    )
    assert_equal(
        _refusal(_doc(_ec('"crv":"P-256","kid":"k\\u00e9",'))),
        "http_auth: JWKS EC kid is not usable",
    )


def test_a_repeated_kid_or_a_partial_parse_refuses_the_document() raises:
    # Two EC signing keys under one kid; a signing entry jwks skips (an x
    # of 42 base64url characters, 31 bytes); and a document with no ES256
    # signing key at all.
    var good = ec_jwk_json(_scalar(0x40), String(KID))
    assert_equal(
        _refusal(_doc(good, ec_jwk_json(_scalar(0x41), String(KID)))),
        "http_auth: JWKS repeats a kid",
    )
    var x31 = String("")
    for _ in range(42):
        x31 += "A"
    var short_x = String(
        '{"kty":"EC","crv":"P-256","kid":"short","x":"'
    ) + x31 + '","y":"' + _xy()[1] + '"}'
    assert_equal(_refusal(_doc(good, short_x)), "http_auth: JWKS parsed partially")
    assert_equal(
        _refusal(
            _doc(String('{"kty":"OKP","crv":"Ed25519","kid":"okp","x":"') + _OKP_X + '"}')
        ),
        "http_auth: JWKS parsed partially",
    )
    assert_equal(_refusal(_doc(good)), "accepted")


def test_the_filter_takes_only_rs256_or_es256() raises:
    # Any other algorithm has no filter here, and an EC-only document holds
    # no RS256 signing key.
    assert_equal(
        _refusal(_doc(ec_jwk_json(_scalar(0x40), String(KID))), String("EdDSA")),
        "http_auth: JWKS algorithm is not RS256 or ES256",
    )
    var rsa_refusal = String("accepted")
    try:
        _ = parse_complete_rsa_jwks(_bytes(_doc(ec_jwk_json(_scalar(0x40), String(KID)))))
    except e:
        rsa_refusal = String(e)
    assert_equal(rsa_refusal, "http_auth: JWKS parsed partially")


def test_through_the_verifier_another_key_type_under_the_kid_is_unknown() raises:
    # A set holding the EC key under KID and an OKP key under "okp": KID
    # verifies, and a token naming "okp" is refused as an unknown kid, never
    # handed to the signature check.
    var rig = _Rig()
    rig.fetcher.add(
        200,
        String("max-age=3600"),
        _doc(
            ec_jwk_json(_scalar(0x40), String(KID)),
            String('{"kty":"OKP","crv":"Ed25519","kid":"okp","x":"') + _OKP_X + '"}',
        ),
    )
    assert_equal(_rt_verify(rig.verifier, _tok(String(KID))).reason, String(REASON_OK))
    assert_equal(rig.verifier.key_count(), 1)
    assert_equal(
        _rt_verify(rig.verifier, _tok(String("okp"))).reason, String(REASON_UNKNOWN_KID)
    )


def test_a_set_with_no_usable_es256_key_never_replaces_a_working_one() raises:
    # The first set is good. The next holds only an EC key whose key_ops
    # forbid verifying (check 7: jose takes no key of it), and must not
    # replace the first: KID keeps verifying. A first fetch of such a set
    # leaves the verifier with no keys at all.
    var rig = _Rig()
    var good = ec_jwk_json(_scalar(0x40), String(KID))
    rig.fetcher.add(200, String("max-age=0"), _doc(good))
    rig.fetcher.add(
        200,
        String("max-age=3600"),
        _doc(_ec('"crv":"P-256","kid":"ec-1","key_ops":["encrypt"],')),
    )
    assert_equal(_rt_verify(rig.verifier, _tok(String(KID))).reason, String(REASON_OK))
    rig.clock.set(NOW + 61)
    assert_equal(_rt_verify(rig.verifier, _tok(String(KID))).reason, String(REASON_OK))
    assert_equal(rig.fetcher.fetch_count(), 2, "the bad set was fetched")

    var empty = _Rig()
    empty.fetcher.add(
        200,
        String("max-age=3600"),
        _doc(_ec('"crv":"P-256","kid":"ec-1","key_ops":["encrypt"],')),
    )
    var out = _rt_verify(empty.verifier, _tok(String(KID)))
    assert_equal(out.reason, String(REASON_KEYS_UNAVAILABLE))
    assert_true(out.keys_unavailable())
    assert_equal(empty.verifier.key_count(), 0)


def test_the_cache_alone_verifies_es256_with_typ_pinned() raises:
    # The cache built for ES256 over the EC key: a JWT-typed token verifies
    # and names KID; an at+jwt one is refused by jose's pinned typ.
    var f = ScriptedJwksFetcher()
    f.add(200, String("max-age=3600"), _doc(ec_jwk_json(_scalar(0x40), String(KID))))
    var c = JwksCache[ScriptedJwksFetcher](
        f^, String(JWKS_URL), Int64(60), Int64(300), Int64(3600), String("ES256")
    )
    _rt_ensure(c, String(KID), NOW)
    assert_equal(c.key_count(), 1)
    var v = c.verify_signature(_tok(String(KID)))
    assert_equal(v.alg(), String("ES256"))
    assert_equal(v.kid().value(), String(KID))
    var at = sign_es256_compact(
        String('{"alg":"ES256","typ":"at+jwt","kid":"ec-1"}'),
        String('{"sub":"x"}'),
        _scalar(0x40),
    )
    var refused = String("verified")
    try:
        _ = c.verify_signature(at)
    except e:
        refused = String(e)
    assert_equal(refused, "JoseError: header typ is not the pinned type")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

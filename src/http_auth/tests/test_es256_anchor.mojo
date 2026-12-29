# =============================================================================
# test_es256_anchor.mojo: the ES256 trust anchor (`TrustAnchor.es256`,
#   `Es256JwksVerifier`): `typ` JWT, a longest lifetime of 300 s, and
#   leeway 0, so a token is refused at its `exp`.
# =============================================================================
#
# Tokens are built by hand (`sign_es256_compact`) over the header the
# identity tokens use, `{"alg":"ES256","typ":"JWT","kid":...}`, with a valid
# signature, so only the check under test can refuse them. The key is the
# P-256 scalar 0x40 (31 zero bytes, then 0x40), published under its EC key
# id `base64url(SHA-256(x || y))` (jose's `ec_key_id`). The clock is fixed
# and set per case; the key set is served by a scripted fetcher.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth.verifier import BearerVerifier, VerifyOutcome
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from http_auth import (
    BearerJwtConfig,
    Es256JwksVerifier,
    FixedAuthClock,
    Rs256JwksVerifier,
    ScriptedJwksFetcher,
    TrustAnchor,
    parse_bearer_jwt_flags,
)
from http_auth.reasons import (
    REASON_ALG,
    REASON_EXPIRED,
    REASON_IAT,
    REASON_KID,
    REASON_NBF,
    REASON_OK,
    REASON_SIGNATURE,
    REASON_TTL,
    REASON_TYP,
    REASON_UNKNOWN_KID,
)
from http_auth.testing import (
    ec_jwk_json,
    ec_jwks_json,
    ec_public_jwk_parts,
    sign_es256_compact,
)
from encoding import base64_url_decode_nopad
from jose import JwsSigner, Keyring, KidForm, ec_key_id
from secret_store import SecretValue


comptime _RT = BlockingRuntime[NoopSink]


def _rt_verify[V: BearerVerifier](
    mut verifier: V, token: String
) raises -> VerifyOutcome:
    """`verifier.verify` on the reactor of a BlockingRuntime built for the call."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return verifier.verify[_RT](token, reactor)


comptime ISSUER = "https://login.example.com"
comptime AUDIENCE = "8f14e45f-ceea-467f-a8f5-4c4c5f6a7d21"
comptime JWKS_URL = "https://login.example.com/.well-known/identity-jwks.json"
comptime NOW: Int64 = 1800000000
comptime LIFE: Int64 = 300
comptime LEEWAY_REFUSED = (
    "http_auth: trust anchor login: an ES256 anchor verifies with leeway 0 (a"
    " token is refused at exp)"
)

comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _kid(scalar: List[UInt8]) raises -> String:
    """The EC key id of `scalar`'s public key."""
    var xy_b64 = ec_public_jwk_parts(scalar)
    var xy = base64_url_decode_nopad(xy_b64[0])
    xy.extend(Span(base64_url_decode_nopad(xy_b64[1])))
    return ec_key_id(Span(xy))


def _anchor() -> TrustAnchor:
    return TrustAnchor.es256(String("login"), ISSUER, AUDIENCE, JWKS_URL)


def _header(kid: String, alg: String = "ES256", typ: String = "JWT") -> String:
    return (
        String('{"alg":"')
        + alg
        + '","typ":"'
        + typ
        + '","kid":"'
        + kid
        + '"}'
    )


def _claims(iat: Int64, exp: Int64, extra: String = "") -> String:
    return (
        String('{"iss":"')
        + ISSUER
        + '","sub":"5b2f1c3e-0d4a-4e8b-9c7f-2a6d8e1b3c40","aud":"'
        + AUDIENCE
        + '","iat":'
        + String(iat)
        + ',"exp":'
        + String(exp)
        + extra
        + "}"
    )


def _token(iat: Int64 = NOW, exp: Int64 = NOW + LIFE) raises -> String:
    var key = _scalar(0x40)
    return sign_es256_compact(_header(_kid(key)), _claims(iat, exp), key)


struct _Rig(Movable):
    var fetcher: ScriptedJwksFetcher
    var clock: FixedAuthClock
    var verifier: Verifier

    def __init__(out self, jwks: String) raises:
        var f = ScriptedJwksFetcher()
        f.add(200, String("max-age=3600"), jwks)
        var c = FixedAuthClock(NOW)
        var v = Verifier(BearerJwtConfig(_anchor()), f.share(), c.share())
        self.fetcher = f^
        self.clock = c^
        self.verifier = v^

    @staticmethod
    def published() raises -> _Rig:
        """A rig whose key set is scalar 0x40's key under its EC key id."""
        var key = _scalar(0x40)
        return _Rig(ec_jwks_json(key, _kid(key)))

    def reason(mut self, token: String) raises -> String:
        return _rt_verify(self.verifier, token).reason


def _es256_err(cfg: BearerJwtConfig) -> String:
    try:
        _ = Verifier(cfg, ScriptedJwksFetcher(), FixedAuthClock(NOW))
    except e:
        return String(e)
    return String("")


def _rs256_err(cfg: BearerJwtConfig) -> String:
    try:
        _ = Rs256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock](
            cfg, ScriptedJwksFetcher(), FixedAuthClock(NOW)
        )
    except e:
        return String(e)
    return String("")


def _flags_err(args: List[String]) -> String:
    try:
        _ = parse_bearer_jwt_flags(args)
    except e:
        return String(e)
    return String("")


def _es256_flags() -> List[String]:
    var a = List[String]()
    a.append(String("--issuer=") + ISSUER)
    a.append(String("--audience=") + AUDIENCE)
    a.append(String("--jwks-url=") + JWKS_URL)
    a.append(String("--jwks-alg=ES256"))
    a.append(String("--accept-typ=JWT"))
    a.append(String("--max-ttl=300"))
    return a^


# =============================================================================
# Configuration.
# =============================================================================


def test_the_es256_anchor_is_jwt_300_seconds_and_leeway_0() raises:
    # The anchor's shape, and the leeway a config built on it starts with.
    # An RS256 anchor keeps its 30 s default.
    var a = _anchor()
    assert_equal(a.alg, String("ES256"))
    assert_equal(a.typ, String("JWT"))
    assert_equal(a.max_ttl_s, Int64(300))
    assert_equal(a.issuer, String(ISSUER))
    assert_equal(a.audience, String(AUDIENCE))
    assert_equal(a.jwks_url, String(JWKS_URL))
    var cfg = BearerJwtConfig(a^)
    assert_equal(cfg.leeway_s, Int64(0))
    cfg.validate()
    var rs = BearerJwtConfig(
        TrustAnchor.rs256(String("rs"), ISSUER, AUDIENCE, JWKS_URL)
    )
    assert_equal(rs.leeway_s, Int64(30))


def test_an_es256_anchor_refuses_any_leeway_but_0() raises:
    # A leeway would let a token verify past its exp, widening the 300 s
    # bound. 1 s and the 60 s cap are refused, by validate and by the
    # verifier; 0 set explicitly is accepted. The same leeways stay legal
    # for an RS256 anchor.
    for leeway in [1, 30, 60]:
        var cfg = BearerJwtConfig(_anchor()).with_leeway_s(Int64(leeway))
        assert_equal(_es256_err(cfg), LEEWAY_REFUSED)
    assert_equal(_es256_err(BearerJwtConfig(_anchor()).with_leeway_s(0)), "")
    var rs = BearerJwtConfig(
        TrustAnchor.rs256(String("rs"), ISSUER, AUDIENCE, JWKS_URL)
    ).with_leeway_s(1)
    assert_equal(_rs256_err(rs), "")
    # The general range check still comes first.
    assert_equal(
        _es256_err(BearerJwtConfig(_anchor()).with_leeway_s(-1)),
        "http_auth: clock leeway must be 0..60 seconds",
    )


def test_each_verifier_refuses_an_anchor_of_the_other_algorithm() raises:
    # An ES256 anchor never reaches the RS256 verifier, nor the reverse: the
    # algorithm is fixed by the verifier's type as well as the config.
    assert_equal(
        _rs256_err(BearerJwtConfig(_anchor())),
        "http_auth: Rs256JwksVerifier verifies RS256 trust anchors; trust"
        " anchor login is ES256",
    )
    assert_equal(
        _es256_err(
            BearerJwtConfig(
                TrustAnchor.rs256(String("rs"), ISSUER, AUDIENCE, JWKS_URL)
            )
        ),
        "http_auth: Es256JwksVerifier verifies ES256 trust anchors; trust"
        " anchor rs is RS256",
    )


def test_an_es256_anchor_from_flags() raises:
    # --jwks-alg=ES256 and the --trust-anchor form both give an ES256
    # anchor at leeway 0; --leeway-s=0 is accepted, any other is refused at
    # startup, naming the anchor.
    var cfg = parse_bearer_jwt_flags(_es256_flags())
    assert_equal(cfg.anchor.alg, String("ES256"))
    assert_equal(cfg.anchor.max_ttl_s, Int64(300))
    assert_equal(cfg.leeway_s, Int64(0))
    var zero = _es256_flags()
    zero.append(String("--leeway-s=0"))
    assert_equal(_flags_err(zero), "")
    var five = _es256_flags()
    five.append(String("--leeway-s=5"))
    assert_equal(
        _flags_err(five),
        "http_auth: trust anchor default: an ES256 anchor verifies with"
        " leeway 0 (a token is refused at exp)",
    )
    var general = List[String]()
    general.append(
        String("--trust-anchor=name=login,issuer=")
        + ISSUER
        + ",audience="
        + AUDIENCE
        + ",jwks_url="
        + JWKS_URL
        + ",alg=ES256,typ=JWT,max_ttl=300"
    )
    var g = parse_bearer_jwt_flags(general)
    assert_equal(g.anchor.alg, String("ES256"))
    assert_equal(g.leeway_s, Int64(0))
    var typ = _es256_flags()
    _ = typ.pop(4)
    typ.append(String("--accept-typ=at+jwt"))
    assert_equal(
        _flags_err(typ),
        "http_auth: trust anchor default: typ must be JWT (the verifiers"
        " accept no other typ)",
    )


# =============================================================================
# Verification.
# =============================================================================


def test_the_anchor_accepts_a_hand_built_es256_jwt() raises:
    # The control for every refusal below: the identity-token header, the
    # published EC key id, a 300 s lifetime, verified at iat.
    var rig = _Rig.published()
    var out = _rt_verify(rig.verifier, _token())
    assert_equal(out.reason, String(REASON_OK))
    assert_true(out.ok())
    var p = out.principal.value().copy()
    assert_equal(p.subject, String("5b2f1c3e-0d4a-4e8b-9c7f-2a6d8e1b3c40"))
    assert_equal(p.claims.get(String("iss")).value(), String(ISSUER))
    assert_equal(p.claims.get(String("aud")).value(), String(AUDIENCE))
    assert_equal(p.claims.len(), 2)
    assert_equal(rig.verifier.key_count(), 1)
    assert_equal(rig.fetcher.fetch_count(), 1)


def test_a_token_is_refused_at_exp_with_no_leeway() raises:
    # Valid one second before exp; refused at exp and after. Catches a
    # leeway let in, or an exclusive comparison (exp < now).
    var rig = _Rig.published()
    var tok = _token()
    rig.clock.set(NOW + LIFE - 1)
    assert_equal(rig.reason(tok), String(REASON_OK))
    rig.clock.set(NOW + LIFE)
    assert_equal(rig.reason(tok), String(REASON_EXPIRED))
    rig.clock.set(NOW + LIFE + 1)
    assert_equal(rig.reason(tok), String(REASON_EXPIRED))


def test_the_lifetime_is_at_most_300_seconds() raises:
    # exp - iat of 300 s verifies; 301 s is refused, though the token is
    # well inside its life. (A lifetime of 0 is already expired at iat with
    # leeway 0, so it is refused as expired first.)
    var rig = _Rig.published()
    assert_equal(rig.reason(_token(NOW, NOW + 300)), String(REASON_OK))
    assert_equal(rig.reason(_token(NOW, NOW + 301)), String(REASON_TTL))
    assert_equal(rig.reason(_token(NOW, NOW)), String(REASON_EXPIRED))


def test_a_future_iat_or_nbf_is_refused_with_no_leeway() raises:
    # With leeway 0 a token issued one second in the verifier's future is
    # refused, and so is an nbf one second ahead; both at now verify.
    var rig = _Rig.published()
    assert_equal(rig.reason(_token(NOW + 1, NOW + 1 + LIFE)), String(REASON_IAT))
    var key = _scalar(0x40)
    var kid = _kid(key)
    var nbf_ahead = sign_es256_compact(
        _header(kid), _claims(NOW, NOW + LIFE, ',"nbf":' + String(NOW + 1)), key
    )
    assert_equal(rig.reason(nbf_ahead), String(REASON_NBF))
    var nbf_now = sign_es256_compact(
        _header(kid), _claims(NOW, NOW + LIFE, ',"nbf":' + String(NOW)), key
    )
    assert_equal(rig.reason(nbf_now), String(REASON_OK))


def test_another_alg_or_typ_is_refused_before_any_key_work() raises:
    # Each token carries a valid ES256 signature over its own header, so
    # only the header gate refuses it; no key set is fetched for any.
    var rig = _Rig.published()
    var key = _scalar(0x40)
    var kid = _kid(key)
    var claims = _claims(NOW, NOW + LIFE)
    for alg in ["RS256", "EdDSA", "ES384", "none", "HS256", "es256"]:
        var tok = sign_es256_compact(_header(kid, String(alg)), claims, key)
        assert_equal(rig.reason(tok), String(REASON_ALG), String(alg))
    for typ in ["at+jwt", "jwt", "JWS"]:
        var tok = sign_es256_compact(_header(kid, typ=String(typ)), claims, key)
        assert_equal(rig.reason(tok), String(REASON_TYP), String(typ))
    var no_kid = sign_es256_compact(
        String('{"alg":"ES256","typ":"JWT"}'), claims, key
    )
    assert_equal(rig.reason(no_kid), String(REASON_KID))
    assert_equal(rig.fetcher.fetch_count(), 0)


def test_a_wrong_key_or_an_unknown_kid_is_refused() raises:
    # Scalar 0x41's key published under scalar 0x40's kid: the kid selects
    # it and the signature fails. A kid the set does not hold is refused as
    # unknown, never tried against the other keys.
    var key = _scalar(0x40)
    var kid = _kid(key)
    var rig = _Rig(ec_jwks_json(_scalar(0x41), kid))
    assert_equal(rig.reason(_token()), String(REASON_SIGNATURE))
    var good = _Rig.published()
    var stranger = _scalar(0x42)
    var tok = sign_es256_compact(
        _header(_kid(stranger)), _claims(NOW, NOW + LIFE), stranger
    )
    assert_equal(good.reason(tok), String(REASON_UNKNOWN_KID))
    assert_equal(good.reason(_token()), String(REASON_OK))


def test_a_keyring_signing_under_the_ec_key_id_verifies_through_the_anchor() raises:
    # The whole path: jose's Keyring of signers that name the EC key id
    # publishes the set the anchor fetches, and its tokens verify; the
    # header kid, the published kid and ec_key_id agree.
    var key = _scalar(0x40)
    var ring = Keyring(
        alg="ES256", max_token_ttl_s=LIFE, publish_lead_s=300, now=NOW - 300
    )
    ring.rotate(
        JwsSigner.es256(SecretValue(Span(key)), KidForm.ec_xy_sha256()), NOW - 300
    )
    var doc = ring.render_jwks(NOW - 300)
    ring.promote(_kid(key), NOW)
    var tok = ring.sign(_claims(NOW, NOW + LIFE), Optional[String]("JWT"), NOW)
    var rig = _Rig(doc)
    assert_equal(rig.reason(tok), String(REASON_OK))
    assert_true(String(_kid(key)) in doc, "the set names the EC key id")


def test_the_es256_test_signer_refuses_a_bad_scalar() raises:
    # The fixtures fail loudly: a scalar that is not 32 bytes, and (for the
    # published key) the zero scalar, which has no public key.
    var short = _scalar(1)
    _ = short.pop()
    var got = String("")
    try:
        _ = sign_es256_compact(_header("k"), _claims(NOW, NOW + LIFE), short)
    except e:
        got = String(e)
    assert_equal(got, "http_auth: an ES256 test key is a 32-byte scalar")
    var zero = String("")
    try:
        _ = ec_jwk_json(List[UInt8](length=32, fill=UInt8(0)), String("k"))
    except e:
        zero = String(e)
    assert_equal(
        zero, "JoseError: the ES256 private key is not a scalar from 1 to n - 1"
    )
    assert_false(zero == "", "the zero scalar is refused")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

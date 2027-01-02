# =============================================================================
# test_identity_token_anchor.mojo: an identity token against http_auth's
#   ES256 trust anchor (`TrustAnchor.es256`, `Es256JwksVerifier`: `typ`
#   JWT, at most 300 s, leeway 0), the verifier an app puts in front of its
#   routes: a minted token passes, it is refused at its `exp`, and a token
#   that lives 301 s is refused.
# =============================================================================
#
# The keyring's rendered key set is served by a scripted fetcher; the clock
# is fixed and set per case. The 301-second token is signed by the same key
# through jose's signer directly: the keyring and the claim constructors
# both refuse to make one.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from http_auth import (
    BearerJwtConfig,
    Es256JwksVerifier,
    FixedAuthClock,
    ScriptedJwksFetcher,
    TrustAnchor,
)
from http_auth.reasons import REASON_EXPIRED, REASON_OK, REASON_TTL
from identity_token import (
    IdentityClaim,
    IdentityTokenVerifier,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from jose import JwsSigner, Keyring
from jwks import parse_jwk_set
from secret_store import SecretValue
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime SUB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime JWKS_URL = "https://login.example.com/.well-known/identity-jwks.json"
comptime NOW: Int64 = 1800000000
comptime KEY = 0x40

comptime _RT = BlockingRuntime[NoopSink]
comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]


def _signer() raises -> JwsSigner:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(KEY)
    return identity_signer(SecretValue(Span(d)))


def _ring() raises -> Keyring:
    var ring = identity_keyring(publish_lead_s=300, now=NOW - 300)
    ring.rotate(_signer(), NOW - 300)
    _ = ring.render_jwks(NOW - 300)
    ring.promote(_signer().kid(), NOW)
    return ring^


def _claim() raises -> IdentityClaim:
    return IdentityClaim.for_user(
        issuer=ISS,
        subject=from_hyphenated(SUB),
        org=from_hyphenated(ORG),
        audience=from_hyphenated(AUD),
        iat=NOW,
    )


struct _Rig(Movable):
    var fetcher: ScriptedJwksFetcher
    var clock: FixedAuthClock
    var verifier: Verifier
    var runtime: _RT

    def __init__(out self, jwks: String) raises:
        var f = ScriptedJwksFetcher()
        f.add(200, String("max-age=300"), jwks)
        var c = FixedAuthClock(NOW)
        var anchor = TrustAnchor.es256(String("login"), ISS, AUD, JWKS_URL)
        var v = Verifier(BearerJwtConfig(anchor^), f.share(), c.share())
        self.fetcher = f^
        self.clock = c^
        self.verifier = v^
        self.runtime = _RT.new(NoopSink(_placeholder=UInt8(0)))

    def reason(mut self, token: String, now: Int64) -> String:
        self.clock.set(now)
        return self.verifier.verify[_RT](token, self.runtime.reactor()).reason


def test_the_anchor_verifies_a_minted_token_until_its_exp() raises:
    var ring = _ring()
    var token = mint_identity_token(ring, _claim(), NOW)
    var rig = _Rig(ring.render_jwks(NOW))
    assert_equal(rig.reason(token, NOW), String(REASON_OK))
    rig.clock.set(NOW + 299)
    var outcome = rig.verifier.verify[_RT](token, rig.runtime.reactor())
    assert_equal(outcome.reason, String(REASON_OK))
    assert_true(Bool(outcome.principal))
    assert_equal(outcome.principal.value().subject, String(SUB))
    assert_equal(rig.reason(token, NOW + 300), String(REASON_EXPIRED))


def test_the_anchor_and_the_verifier_refuse_a_301_second_token() raises:
    # The seven claims with exp = iat + 301, signed by the published key
    # under its kid with typ JWT: only the lifetime is wrong.
    var ring = _ring()
    var doc = ring.render_jwks(NOW)
    var payload = _claim().payload_json().replace(
        String('"exp":') + String(NOW + 300), String('"exp":') + String(NOW + 301)
    )
    var too_long = _signer().sign(
        payload.as_bytes(), Optional[String](String("JWT"))
    )
    var rig = _Rig(doc)
    assert_equal(rig.reason(too_long, NOW), String(REASON_TTL))
    var v = IdentityTokenVerifier(
        parse_jwk_set(doc), issuer=ISS, audience=from_hyphenated(AUD)
    )
    var refused = String("")
    try:
        _ = v.verify(too_long, NOW)
    except e:
        refused = String(e)
    assert_equal(refused, "JoseError: the token lives longer than the max TTL")
    # Control: the 300-second token of the same claims passes both.
    var ok = mint_identity_token(ring, _claim(), NOW)
    assert_equal(rig.reason(ok, NOW), String(REASON_OK))
    _ = v.verify(ok, NOW)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

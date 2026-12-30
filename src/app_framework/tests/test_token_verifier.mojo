# =============================================================================
# test_token_verifier.mojo: the verifier of the app's own API, built from the
#   flags, against a scripted key set and a fixed clock.
# =============================================================================
#
# What each case holds:
# - a token the login service minted for this app verifies, and the
#   principal carries `sub` as its subject and `sub_kind` and `org` as
#   claims, and nothing else from the payload;
# - the key set is fetched from {--issuer-url}/.well-known/identity-jwks.json;
# - a token from another issuer (another environment), with the same key, is
#   refused `iss_mismatch`;
# - a token for another app is refused `aud_mismatch`;
# - leeway 0: refused at `exp`, served the second before;
# - a token living 301 s is refused; one living 300 s is not;
# - a token signed by another key is refused;
# - a verifier needs --app-id.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from app_framework import AppFlags, SettingDeclaration, token_verifier
from http_auth import Es256JwksVerifier, FixedAuthClock, ScriptedJwksFetcher
from http_auth.reasons import (
    REASON_AUD,
    REASON_EXPIRED,
    REASON_ISS,
    REASON_OK,
    REASON_SIGNATURE,
    REASON_TTL,
)
from http_auth.testing import ec_jwks_json, sign_es256_compact

comptime ISSUER = "https://login.demo.example"
comptime JWKS_URL = "https://login.demo.example/.well-known/identity-jwks.json"
comptime APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime OTHER_APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
comptime USER = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime KID = "login-1"
comptime NOW: Int64 = 1800000000
comptime _RT = BlockingRuntime[NoopSink]
comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _flags(with_app: Bool) raises -> AppFlags:
    var a = List[String]()
    a.append(String("--issuer-url=") + ISSUER)
    a.append(String("--registry-url=https://login.demo.example"))
    a.append(String("--notifications-url=https://notify.demo.example"))
    a.append(String("--relay-url=https://relay.demo.example"))
    if with_app:
        a.append(String("--app-id=") + APP)
    var start = AppFlags.parse(a, List[SettingDeclaration](), version=String("1"))
    return start.take_flags()


def _token(
    iss: String, aud: String, iat: Int64, exp: Int64, key: Int = 0x40
) raises -> String:
    var payload = (
        String('{"iss":"')
        + iss
        + '","sub":"'
        + USER
        + '","sub_kind":"user","aud":"'
        + aud
        + '","org":"'
        + ORG
        + '","iat":'
        + String(iat)
        + ',"exp":'
        + String(exp)
        + "}"
    )
    var header = String('{"alg":"ES256","typ":"JWT","kid":"') + KID + '"}'
    return sign_es256_compact(header, payload, _scalar(key))


struct _Rig(Movable):
    var fetcher: ScriptedJwksFetcher
    var clock: FixedAuthClock
    var verifier: Verifier
    var runtime: _RT

    def __init__(out self) raises:
        var f = ScriptedJwksFetcher()
        f.add(200, String("max-age=300"), ec_jwks_json(_scalar(0x40), KID))
        var c = FixedAuthClock(NOW)
        var v = token_verifier(_flags(True), f.share(), c.share())
        self.fetcher = f^
        self.clock = c^
        self.verifier = v^
        self.runtime = _RT.new(NoopSink(_placeholder=UInt8(0)))

    def reason(mut self, token: String, now: Int64) -> String:
        self.clock.set(now)
        return self.verifier.verify[_RT](token, self.runtime.reactor()).reason


def test_a_token_for_this_app_verifies_with_the_callers_claims() raises:
    var rig = _Rig()
    var out = rig.verifier.verify[_RT](
        _token(ISSUER, APP, NOW, NOW + 300), rig.runtime.reactor()
    )
    assert_equal(out.reason, REASON_OK)
    assert_true(out.ok())
    var p = out.principal.value().copy()
    assert_equal(p.subject, USER)
    assert_equal(p.claims.get(String("sub_kind")).value(), "user")
    assert_equal(p.claims.get(String("org")).value(), ORG)
    assert_equal(p.claims.get(String("iss")).value(), ISSUER)
    assert_equal(p.claims.get(String("aud")).value(), APP)
    # iss, aud and the two copied claims: no other payload member.
    assert_equal(p.claims.len(), 4)
    assert_equal(rig.fetcher.url_at(0), JWKS_URL)


def test_a_token_from_another_issuer_is_refused() raises:
    var rig = _Rig()
    assert_equal(
        rig.reason(_token("https://login.other.example", APP, NOW, NOW + 300), NOW),
        REASON_ISS,
    )
    # A trailing slash is another issuer: iss is compared byte for byte.
    assert_equal(
        rig.reason(_token(ISSUER + "/", APP, NOW, NOW + 300), NOW),
        REASON_ISS,
    )


def test_a_token_for_another_app_is_refused() raises:
    var rig = _Rig()
    assert_equal(
        rig.reason(_token(ISSUER, OTHER_APP, NOW, NOW + 300), NOW),
        REASON_AUD,
    )


def test_a_token_is_refused_at_its_exp_with_no_leeway() raises:
    var rig = _Rig()
    var t = _token(ISSUER, APP, NOW, NOW + 300)
    assert_equal(rig.reason(t, NOW + 299), REASON_OK)
    assert_equal(rig.reason(t, NOW + 300), REASON_EXPIRED)


def test_the_longest_lifetime_is_300_seconds() raises:
    var rig = _Rig()
    assert_equal(rig.reason(_token(ISSUER, APP, NOW, NOW + 300), NOW), REASON_OK)
    assert_equal(rig.reason(_token(ISSUER, APP, NOW, NOW + 301), NOW), REASON_TTL)


def test_a_token_signed_by_another_key_is_refused() raises:
    var rig = _Rig()
    assert_equal(
        rig.reason(_token(ISSUER, APP, NOW, NOW + 300, key=0x42), NOW),
        REASON_SIGNATURE,
    )
    assert_false(rig.verifier.verify[_RT](
            _token(ISSUER, APP, NOW, NOW + 300, key=0x42), rig.runtime.reactor()
        ).ok())


def test_a_verifier_needs_the_app_id() raises:
    var err = String("")
    try:
        _ = token_verifier(
            _flags(False), ScriptedJwksFetcher(), FixedAuthClock(NOW)
        )
    except e:
        err = String(e)
    assert_equal(err, "app_framework: --app-id is missing")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

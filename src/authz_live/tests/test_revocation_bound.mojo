# =============================================================================
# test_revocation_bound.mojo: the client against an in-test login service
#   that verifies both tokens and holds a table of permissions. A revoked
#   permission stops working within 300 s of the app's last recorded allow; a
#   cache entry never outlives the user token that produced it; a forged
#   token never hits another person's allow; the app's own credential is not
#   a user; and a login service that is down, or refuses the question, never
#   yields an allow.
# =============================================================================
#
# `LoginService` follows the check's gate order for what this client can
# send: the app credential must verify against the app's registered key and
# name the app itself (`sub == aud`); the user token must verify against the
# login key for this app, and a user token with `sub == aud` is refused with
# the same 401; the action must be read, write or delete (else 422); then the
# answer comes from `held`, rows of `<sub>|<resourceId>|<action>`. Its `now`
# is set to the time each check is made, so its expiry checks and the
# client's agree. Nothing here is a real network.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    AuthzClock,
    AuthzOutcome,
    LiveAuthzClient,
)
from identity_token import (
    IDENTITY_TOKEN_TYP,
    IdentityClaim,
    IdentityTokenVerifier,
    RefreshingIdentityTokenSource,
    identity_signer,
)
from json import parse_json_bytes
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime APP_ISS = "https://app.example.com"
comptime ALICE = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime OTHER_APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
comptime RES = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime NOW: Int64 = 1800000000
comptime LOGIN_KEY = 0x40
comptime APP_KEY = 0x41
comptime FORGER_KEY = 0x42


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _verifier(key: Int, issuer: String) raises -> IdentityTokenVerifier:
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(key)))).public_jwk())
    return IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)), issuer=issuer, audience=_id(APP)
    )


def _reply(status: Int, body: String) -> AuthzCheckReply:
    return AuthzCheckReply(status, body)


struct LoginService(AuthzCheckTransport, Movable):
    """The check's decision side, for one app (see the file header)."""

    var users: IdentityTokenVerifier
    var apps: IdentityTokenVerifier
    var held: List[String]
    var now: Int64
    var down: Bool
    var calls: Int

    def __init__(out self) raises:
        self.users = _verifier(LOGIN_KEY, ISS)
        self.apps = _verifier(APP_KEY, APP_ISS)
        self.held = List[String]()
        self.now = NOW
        self.down = False
        self.calls = 0

    def give(mut self, sub: String, action: String):
        self.held.append(sub + "|" + RES + "|" + action)

    def revoke(mut self, sub: String, action: String):
        var row = sub + "|" + RES + "|" + action
        var i = len(self.held) - 1
        while i >= 0:
            if self.held[i] == row:
                _ = self.held.pop(i)
            i -= 1

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.calls += 1
        if self.down:
            raise Error("login service: connection refused")
        var app = call.header("x-komira-app-credential")
        if not app:
            return _reply(401, '{"error":"app_unauthenticated"}')
        try:
            var a = self.apps.verify(app.value(), self.now)
            if a.subject() != a.audience():
                return _reply(401, '{"error":"app_unauthenticated"}')
        except:
            return _reply(401, '{"error":"app_unauthenticated"}')
        var bearer = call.header("authorization").value()
        if not bearer.startswith("Bearer "):
            return _reply(401, '{"error":"unauthenticated"}')
        var sub: String
        try:
            var u = self.users.verify(String(bearer[byte = 7 : bearer.byte_length()]), self.now)
            if u.subject() == u.audience():
                return _reply(401, '{"error":"unauthenticated"}')
            sub = u.subject().to_hyphenated()
        except:
            return _reply(401, '{"error":"unauthenticated"}')
        var raw = List[UInt8]()
        raw.extend(Span(call.body().as_bytes()))
        var body = parse_json_bytes(raw)
        var action = body.get("action").as_string()
        if action != "read" and action != "write" and action != "delete":
            return _reply(422, '{"error":"unknown action"}')
        var row = sub + "|" + body.get("resourceId").as_string() + "|" + action
        for i in range(len(self.held)):
            if self.held[i] == row:
                return _reply(200, '{"allow":true}')
        return _reply(200, '{"allow":false,"reason":"no_permission"}')


struct Fixed(AuthzClock, Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now

    def now_unix_seconds(mut self) -> Int64:
        return self.now


def _client(var svc: LoginService) raises -> LiveAuthzClient[LoginService, Fixed]:
    var source = RefreshingIdentityTokenSource(
        SecretValue(Span(_scalar(APP_KEY))),
        issuer=APP_ISS,
        subject=_id(APP),
        org=_id(ORG),
        audience=_id(APP),
    )
    return LiveAuthzClient[LoginService, Fixed](
        svc^, Fixed(NOW), audience=_id(APP), app_tokens=source^
    )


def _token(
    iat: Int64,
    *,
    sub: String = ALICE,
    aud: String = APP,
    key: Int = LOGIN_KEY,
) raises -> String:
    var claim = IdentityClaim.for_user(
        issuer=ISS, subject=_id(sub), org=_id(ORG), audience=_id(aud), iat=iat
    )
    return identity_signer(SecretValue(Span(_scalar(key)))).sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )


def _q(action: String = "write") raises -> AuthzCheckRequest:
    return AuthzCheckRequest(resource_type=3, resource_id=_id(RES), action=action)


def _at(
    mut c: LiveAuthzClient[LoginService, Fixed],
    token: String,
    now: Int64,
    action: String = "write",
) raises -> AuthzOutcome:
    c.transport().now = now
    return c.decide(token, _q(action), now)


def test_a_revoked_permission_stops_within_300_seconds_of_the_last_allow() raises:
    var svc = LoginService()
    svc.give(ALICE, "write")
    var c = _client(svc^)
    var t1 = _token(NOW)
    assert_true(_at(c, t1, NOW).is_allowed())
    assert_equal(c.transport().calls, 1)
    c.transport().revoke(ALICE, "write")
    # Inside the window the revoked permission is still served from the
    # cache: the bound, not a delay that never ends.
    assert_true(_at(c, t1, NOW + 1).from_cache())
    assert_true(_at(c, t1, NOW + 299).from_cache())
    assert_equal(c.transport().calls, 1)
    # At 300 s the entry is gone and nothing allows: the token has expired
    # (401), and a fresh token is denied.
    var expired = _at(c, t1, NOW + 300)
    assert_false(expired.is_allowed())
    assert_equal(expired.status().value(), 401)
    var t2 = _token(NOW + 300)
    var denied = _at(c, t2, NOW + 300)
    assert_true(denied.is_denied())
    assert_equal(denied.reason(), "no_permission")
    assert_equal(c.transport().calls, 3)


def test_a_cache_entry_never_outlives_the_token_that_produced_it() raises:
    var svc = LoginService()
    svc.give(ALICE, "write")
    var c = _client(svc^)
    var tok = _token(NOW)
    # Asked in the token's last second: allowed and recorded.
    var last = _at(c, tok, NOW + 299)
    assert_true(last.is_allowed())
    assert_false(last.from_cache())
    assert_equal(c.cached_decision_count(tok, NOW + 299), 1)
    # At the token's exp the entry is dead, so the login service is asked
    # and refuses the expired token.
    var at_exp = _at(c, tok, NOW + 300)
    assert_false(at_exp.from_cache())
    assert_true(at_exp.is_unavailable())
    assert_equal(at_exp.status().value(), 401)
    assert_equal(c.transport().calls, 2)
    assert_equal(c.cached_decision_count(tok, NOW + 300), 0)
    # 298 s past exp, inside the window an unclamped entry would still have.
    var deep = _at(c, tok, NOW + 598)
    assert_false(deep.from_cache())
    assert_false(deep.is_allowed())


def test_a_forged_token_never_hits_another_persons_allow() raises:
    var svc = LoginService()
    svc.give(ALICE, "write")
    var c = _client(svc^)
    var real = _token(NOW)
    assert_true(_at(c, real, NOW).is_allowed())
    # The same claims, naming alice, signed with a key that is not the
    # login service's: another credential, so a miss, a live call, a 401.
    var forged = _token(NOW, key=FORGER_KEY)
    assert_true(forged != real)
    var o = _at(c, forged, NOW + 1)
    assert_false(o.from_cache())
    assert_false(o.is_allowed())
    assert_equal(o.status().value(), 401)
    assert_equal(c.transport().calls, 2)
    assert_equal(c.cached_decision_count(forged, NOW + 1), 0)
    # Alice's own entry is untouched.
    assert_true(_at(c, real, NOW + 2).from_cache())


def test_the_apps_own_credential_is_not_accepted_as_a_user() raises:
    # A token for which sub == aud == the app, signed by the login key: the
    # login service refuses it as a user token, so it never becomes a
    # principal and nothing is cached.
    var svc = LoginService()
    svc.give(APP, "write")
    var c = _client(svc^)
    var claim = IdentityClaim.for_service(
        issuer=ISS, subject=_id(APP), org=_id(ORG), audience=_id(APP), iat=NOW
    )
    var self_asserting = identity_signer(
        SecretValue(Span(_scalar(LOGIN_KEY)))
    ).sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )
    var o = _at(c, self_asserting, NOW)
    assert_false(o.is_allowed())
    assert_equal(o.status().value(), 401)
    assert_equal(c.cached_decision_count(self_asserting, NOW), 0)


def test_a_token_for_another_app_is_refused() raises:
    var svc = LoginService()
    svc.give(ALICE, "write")
    var c = _client(svc^)
    var o = _at(c, _token(NOW, aud=OTHER_APP), NOW)
    assert_false(o.is_allowed())
    assert_equal(o.status().value(), 401)


def test_a_login_service_that_is_down_fails_closed() raises:
    var svc = LoginService()
    svc.give(ALICE, "write")
    svc.down = True
    var c = _client(svc^)
    var tok = _token(NOW)
    var cold = _at(c, tok, NOW)
    assert_true(cold.is_unavailable())
    assert_false(cold.is_allowed())
    assert_false(Bool(cold.status()))
    assert_equal(c.cached_decision_count(tok, NOW), 0)
    # Up: allowed and recorded. Down again: the entry serves its window and
    # not a second more.
    c.transport().down = False
    assert_true(_at(c, tok, NOW + 1).is_allowed())
    c.transport().down = True
    assert_true(_at(c, tok, NOW + 299).from_cache())
    var after = _at(c, tok, NOW + 300)
    assert_true(after.is_unavailable())
    assert_false(after.is_allowed())


def test_create_is_refused_not_guessed() raises:
    # The login service knows read, write and delete; create is a 422, which
    # is unavailable and never cached, whatever else the person holds.
    var svc = LoginService()
    svc.give(ALICE, "write")
    var c = _client(svc^)
    var tok = _token(NOW)
    var o = _at(c, tok, NOW, "create")
    assert_true(o.is_unavailable())
    assert_equal(o.status().value(), 422)
    assert_equal(c.cached_decision_count(tok, NOW), 0)
    assert_true(_at(c, tok, NOW, "write").is_allowed())


def test_a_permission_given_after_a_deny_works_on_the_next_request() raises:
    var c = _client(LoginService())
    var tok = _token(NOW)
    assert_true(_at(c, tok, NOW).is_denied())
    c.transport().give(ALICE, "write")
    assert_true(_at(c, tok, NOW + 1).is_allowed())
    assert_equal(c.transport().calls, 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

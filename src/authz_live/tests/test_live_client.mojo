# =============================================================================
# test_live_client.mojo: `LiveAuthzClient.decide` over a scripted transport.
#   An allow is served from the cache and never past the user token's `exp`;
#   a deny, a 401, a 422, a 503, an unreadable reply, a transport that raises
#   and a failed app credential are never cached and never an allow; the
#   cache is keyed by the exact credential; the call carries the user token
#   and a self-asserting app credential; and the constructor refuses a token
#   source bound to anything but the app.
# =============================================================================
#
# The scripted transport answers from a list in order (status DOWN raises)
# and records every call. A cached allow and a live allow are the same
# outcome, so `live_call_count()` and the transport's record are what tell
# them apart. NOW is a time in seconds; a user token minted at NOW expires
# at NOW + 300.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    AuthzClock,
    LiveAuthzClient,
)
from encoding import base64_url_encode_nopad
from identity_token import (
    IDENTITY_TOKEN_TYP,
    IdentityClaim,
    IdentityTokenVerifier,
    RefreshingIdentityTokenSource,
    SubjectKind,
    identity_signer,
)
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime APP_ISS = "https://app.example.com"
comptime USER = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime OTHER_APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
comptime RES = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime NOW: Int64 = 1800000000
comptime USER_KEY = 0x40
comptime APP_KEY = 0x41
comptime DOWN = -1
comptime ALLOW = '{"allow":true}'
comptime DENY = '{"allow":false,"reason":"no_membership"}'


struct Scripted(AuthzCheckTransport, Movable):
    """Answers from `replies` in order; a reply of status DOWN raises.
    Records each call's authorization header, app credential and body."""

    var replies: List[AuthzCheckReply]
    var authorizations: List[String]
    var app_credentials: List[String]
    var bodies: List[String]

    def __init__(out self):
        self.replies = List[AuthzCheckReply]()
        self.authorizations = List[String]()
        self.app_credentials = List[String]()
        self.bodies = List[String]()

    def then(var self, status: Int, body: String = "") -> Scripted:
        self.replies.append(AuthzCheckReply(status, body))
        return self^

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.authorizations.append(call.header("authorization").value())
        self.app_credentials.append(
            call.header("x-komira-app-credential").value()
        )
        self.bodies.append(call.body())
        if len(self.replies) == 0:
            raise Error("scripted: no reply left")
        var r = self.replies.pop(0)
        if r.status == DOWN:
            raise Error("scripted: connection refused")
        return r^


struct Fixed(AuthzClock, Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now

    def now_unix_seconds(mut self) -> Int64:
        return self.now


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _app_source(
    sub: String = APP, aud: String = APP
) raises -> RefreshingIdentityTokenSource:
    return RefreshingIdentityTokenSource(
        SecretValue(Span(_scalar(APP_KEY))),
        issuer=APP_ISS,
        subject=_id(sub),
        org=_id(ORG),
        audience=_id(aud),
    )


def _client(
    var t: Scripted,
) raises -> LiveAuthzClient[Scripted, Fixed]:
    return LiveAuthzClient[Scripted, Fixed](
        t^, Fixed(NOW), audience=_id(APP), app_tokens=_app_source()
    )


def _user_token(iat: Int64, sub: String = USER) raises -> String:
    var claim = IdentityClaim.for_user(
        issuer=ISS, subject=_id(sub), org=_id(ORG), audience=_id(APP), iat=iat
    )
    var signer = identity_signer(SecretValue(Span(_scalar(USER_KEY))))
    return signer.sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )


def _q(action: String = "write") raises -> AuthzCheckRequest:
    return AuthzCheckRequest(resource_type=3, resource_id=_id(RES), action=action)


def _jwt(payload: String) -> String:
    """A compact JWT with a fixed header, `payload` and a dummy signature."""
    return (
        base64_url_encode_nopad(String('{"alg":"ES256","typ":"JWT"}').as_bytes())
        + "."
        + base64_url_encode_nopad(payload.as_bytes())
        + ".c2ln"
    )


def test_an_allow_is_served_from_the_cache_without_a_second_call() raises:
    var c = _client(Scripted().then(200, ALLOW))
    var tok = _user_token(NOW)
    var first = c.decide(tok, _q(), NOW)
    assert_true(first.is_allowed())
    assert_false(first.from_cache())
    assert_equal(c.live_call_count(), 1)
    assert_equal(c.cached_decision_count(tok, NOW), 1)
    var second = c.decide(tok, _q(), NOW + 10)
    assert_true(second.is_allowed())
    assert_true(second.from_cache())
    assert_equal(c.live_call_count(), 1)
    assert_equal(len(c.transport().bodies), 1)


def test_a_cached_allow_ends_at_the_user_token_exp_not_300_seconds_later() raises:
    # The token expires at NOW + 100; the allow recorded at NOW is served
    # until then and not one second after.
    var c = _client(Scripted().then(200, ALLOW).then(200, ALLOW))
    var tok = _user_token(NOW - 200)
    assert_true(c.decide(tok, _q(), NOW).is_allowed())
    assert_true(c.decide(tok, _q(), NOW + 99).from_cache())
    var at_exp = c.decide(tok, _q(), NOW + 100)
    assert_false(at_exp.from_cache())
    assert_equal(c.live_call_count(), 2)
    # An allow for a token already at its exp is not recorded.
    assert_equal(c.cached_decision_count(tok, NOW + 100), 0)


def test_a_cached_allow_ends_at_300_seconds_for_a_fresh_token() raises:
    var c = _client(Scripted().then(200, ALLOW).then(200, ALLOW))
    var tok = _user_token(NOW + 100)
    assert_true(c.decide(tok, _q(), NOW + 100).is_allowed())
    assert_true(c.decide(tok, _q(), NOW + 399).from_cache())
    assert_false(c.decide(tok, _q(), NOW + 400).from_cache())
    assert_equal(c.live_call_count(), 2)


def test_a_deny_is_never_cached_so_a_new_permission_works_at_once() raises:
    var c = _client(
        Scripted().then(200, DENY).then(200, DENY).then(200, ALLOW)
    )
    var tok = _user_token(NOW)
    var d = c.decide(tok, _q(), NOW)
    assert_true(d.is_denied())
    assert_equal(d.reason(), "no_membership")
    assert_equal(c.cached_decision_count(tok, NOW), 0)
    assert_true(c.decide(tok, _q(), NOW + 1).is_denied())
    # The permission is given: the very next request is allowed.
    assert_true(c.decide(tok, _q(), NOW + 2).is_allowed())
    assert_equal(c.live_call_count(), 3)


def test_401_422_503_and_an_unreadable_reply_are_never_cached_or_allowed() raises:
    var statuses = List[Int]()
    statuses.append(401)
    statuses.append(422)
    statuses.append(503)
    statuses.append(200)
    var bodies = List[String]()
    bodies.append(ALLOW)
    bodies.append(ALLOW)
    bodies.append(ALLOW)
    bodies.append('{"allow":"yes"}')
    for i in range(len(statuses)):
        var s = statuses[i]
        var c = _client(Scripted().then(s, bodies[i]).then(s, bodies[i]))
        var tok = _user_token(NOW)
        var o = c.decide(tok, _q(), NOW)
        assert_true(o.is_unavailable(), String(s))
        assert_false(o.is_allowed(), String(s))
        assert_equal(o.status().value(), s)
        assert_equal(c.cached_decision_count(tok, NOW), 0, String(s))
        assert_true(c.decide(tok, _q(), NOW + 1).is_unavailable(), String(s))
        assert_equal(c.live_call_count(), 2, String(s))


def test_a_transport_that_raises_is_unavailable_with_no_status() raises:
    var c = _client(Scripted().then(DOWN).then(200, ALLOW))
    var tok = _user_token(NOW)
    var o = c.decide(tok, _q(), NOW)
    assert_true(o.is_unavailable())
    assert_false(Bool(o.status()))
    # Counted as sent, and nothing recorded.
    assert_equal(c.live_call_count(), 1)
    assert_equal(c.cached_decision_count(tok, NOW), 0)
    assert_true(c.decide(tok, _q(), NOW + 1).is_allowed())
    assert_equal(c.live_call_count(), 2)


def test_after_an_allow_expires_a_503_is_not_an_allow() raises:
    var c = _client(Scripted().then(200, ALLOW).then(503))
    var tok = _user_token(NOW)
    assert_true(c.decide(tok, _q(), NOW).is_allowed())
    # The login service goes down; inside the window the cache still serves.
    assert_true(c.decide(tok, _q(), NOW + 10).from_cache())
    var after = c.decide(tok, _q(), NOW + 300)
    assert_false(after.is_allowed())
    assert_true(after.is_unavailable())
    assert_equal(after.status().value(), 503)
    assert_equal(c.cached_decision_count(tok, NOW + 300), 0)


def test_a_failed_app_credential_asks_nothing_and_fails_closed() raises:
    # A time the app's token source refuses to mint at (the units guard):
    # unavailable, and the transport is never driven.
    var c = _client(Scripted().then(200, ALLOW).then(200, ALLOW))
    var tok = _user_token(NOW)
    var o = c.decide(tok, _q(), 0)
    assert_true(o.is_unavailable())
    assert_false(Bool(o.status()))
    var micro = c.decide(tok, _q(), 1800000000000000)
    assert_true(micro.is_unavailable())
    assert_equal(c.live_call_count(), 0)
    assert_equal(len(c.transport().bodies), 0)


def test_the_cache_is_keyed_by_the_exact_credential() raises:
    # Two tokens of the same person, one second apart: other bytes, so the
    # second is asked live although the first is cached.
    var c = _client(Scripted().then(200, ALLOW).then(200, DENY))
    var first = _user_token(NOW)
    var second = _user_token(NOW + 1)
    assert_true(first != second)
    assert_true(c.decide(first, _q(), NOW + 1).is_allowed())
    var o = c.decide(second, _q(), NOW + 1)
    assert_false(o.from_cache())
    assert_true(o.is_denied())
    assert_equal(c.live_call_count(), 2)
    assert_equal(c.cached_decision_count(second, NOW + 1), 0)
    assert_equal(c.cached_decision_count(first, NOW + 1), 1)


def test_another_question_on_a_cached_credential_is_asked_live() raises:
    var c = _client(Scripted().then(200, ALLOW).then(200, DENY))
    var tok = _user_token(NOW)
    assert_true(c.decide(tok, _q("read"), NOW).is_allowed())
    assert_true(c.decide(tok, _q("delete"), NOW).is_denied())
    assert_equal(c.live_call_count(), 2)


def test_a_clock_stepped_back_asks_again() raises:
    var c = _client(Scripted().then(200, ALLOW).then(200, DENY))
    var tok = _user_token(NOW - 10)
    assert_true(c.decide(tok, _q(), NOW).is_allowed())
    assert_true(c.decide(tok, _q(), NOW - 1).is_denied())
    assert_equal(c.live_call_count(), 2)


def test_an_allow_for_a_token_whose_exp_cannot_be_read_is_not_cached() raises:
    var tokens = List[String]()
    tokens.append("not-a-jwt")
    tokens.append("one.two")
    tokens.append("a.b.c.d")
    tokens.append("eyJ9.!!!.c2ln")
    tokens.append(_jwt("[1900000000]"))
    tokens.append(_jwt("not json"))
    tokens.append(_jwt('{"sub":"x"}'))
    tokens.append(_jwt('{"exp":1900000000,"exp":1900000000}'))
    tokens.append(_jwt('{"exp":1900000000.5}'))
    tokens.append(_jwt('{"exp":-5}'))
    tokens.append(_jwt('{"exp":"1900000000"}'))
    tokens.append(_jwt('{"exp":99999999999999999999}'))
    for i in range(len(tokens)):
        var c = _client(Scripted().then(200, ALLOW).then(200, ALLOW))
        assert_true(c.decide(tokens[i], _q(), NOW).is_allowed(), tokens[i])
        assert_equal(c.cached_decision_count(tokens[i], NOW), 0, tokens[i])
        assert_false(c.decide(tokens[i], _q(), NOW + 1).from_cache())
        assert_equal(c.live_call_count(), 2, tokens[i])


def test_an_exp_read_from_a_plain_jwt_payload_bounds_the_entry() raises:
    # The reader finds `exp` among other members of any JWT.
    var c = _client(Scripted().then(200, ALLOW).then(200, ALLOW))
    var tok = _jwt(String('{"sub":"x","exp":') + String(NOW + 50) + "}")
    assert_true(c.decide(tok, _q(), NOW).is_allowed())
    assert_equal(c.cached_decision_count(tok, NOW), 1)
    assert_true(c.decide(tok, _q(), NOW + 49).from_cache())
    assert_false(c.decide(tok, _q(), NOW + 50).from_cache())


def test_a_user_token_that_could_break_its_header_is_never_sent() raises:
    # CR, LF, NUL, a space, a DEL and non-ASCII would end or add a header;
    # an empty token is no credential. Unavailable, and nothing is sent.
    var tokens = List[String]()
    tokens.append("")
    tokens.append("abc\r\nx-komira-app-credential: forged")
    tokens.append("abc\ndef")
    tokens.append(String("abc") + chr(0) + "def")
    tokens.append("abc def")
    tokens.append(String("abc") + chr(0x7F))
    tokens.append("café")
    var c = _client(Scripted().then(200, ALLOW))
    for i in range(len(tokens)):
        var o = c.decide(tokens[i], _q(), NOW)
        assert_true(o.is_unavailable())
        assert_false(Bool(o.status()))
    assert_equal(c.live_call_count(), 0)
    assert_equal(len(c.transport().bodies), 0)
    # The printable ends, 0x21 and 0x7E, are sent.
    assert_true(c.decide("!~", _q(), NOW).is_allowed())
    assert_equal(c.live_call_count(), 1)


def test_the_call_carries_the_user_token_and_a_self_asserting_app_credential() raises:
    var c = _client(Scripted().then(200, ALLOW))
    var tok = _user_token(NOW)
    _ = c.decide(tok, _q(), NOW)
    assert_equal(c.transport().authorizations[0], String("Bearer ") + tok)
    assert_equal(c.transport().bodies[0], _q().body_json(_id(APP)))
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(APP_KEY)))).public_jwk())
    var v = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)), issuer=APP_ISS, audience=_id(APP)
    )
    var claim = v.verify(c.transport().app_credentials[0], NOW)
    assert_true(claim.subject() == _id(APP))
    assert_true(claim.subject_kind() == SubjectKind.service())
    assert_true(c.audience() == _id(APP))


def test_a_token_source_for_another_audience_is_refused() raises:
    var msg = String("")
    try:
        _ = LiveAuthzClient[Scripted, Fixed](
            Scripted(),
            Fixed(NOW),
            audience=_id(APP),
            app_tokens=_app_source(APP, OTHER_APP),
        )
    except e:
        msg = String(e)
    assert_equal(
        msg,
        String("AuthzLiveError: the app token source is for audience ")
        + OTHER_APP
        + ", not for this app "
        + APP,
    )


def test_a_token_source_that_does_not_name_the_app_itself_is_refused() raises:
    var msg = String("")
    try:
        _ = LiveAuthzClient[Scripted, Fixed](
            Scripted(),
            Fixed(NOW),
            audience=_id(APP),
            app_tokens=_app_source(USER, APP),
        )
    except e:
        msg = String(e)
    assert_equal(
        msg,
        String("AuthzLiveError: the app token source signs as ")
        + USER
        + ", not as this app "
        + APP
        + ": an app credential names the app itself (sub == aud)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

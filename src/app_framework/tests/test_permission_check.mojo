# =============================================================================
# test_permission_check.mojo: the live check bound to this app, over a
#   scripted transport.
# =============================================================================
#
# What each case holds:
# - the check is asked for this app: the body's `audience` is --app-id, and
#   the caller's token is relayed unchanged in Authorization;
# - the app credential in x-komira-app-credential is signed with the
#   --credential-key-ref key and names the app as `sub` and `aud`;
# - an allow is served from the cache, a deny is not kept;
# - a check needs --app-id, and a key that is no P-256 scalar is refused.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import AppFlags, SettingDeclaration, permission_check
from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    AuthzClock,
)
from identity_token import (
    IDENTITY_TOKEN_TYP,
    IdentityClaim,
    IdentityTokenVerifier,
    identity_signer,
)
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated

comptime ISSUER = "https://login.demo.example"
comptime APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime USER = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime BOOK = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime NOW: Int64 = 1800000000
comptime ALLOW = '{"allow":true}'
comptime DENY = '{"allow":false,"reason":"no_permission"}'


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


struct _Scripted(AuthzCheckTransport, Movable):
    var replies: List[AuthzCheckReply]
    var authorizations: List[String]
    var credentials: List[String]
    var bodies: List[String]
    var paths: List[String]

    def __init__(out self):
        self.replies = List[AuthzCheckReply]()
        self.authorizations = List[String]()
        self.credentials = List[String]()
        self.bodies = List[String]()
        self.paths = List[String]()

    def then(var self, status: Int, body: String) -> _Scripted:
        self.replies.append(AuthzCheckReply(status, body))
        return self^

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.authorizations.append(call.header("authorization").value())
        self.credentials.append(call.header("x-komira-app-credential").value())
        self.bodies.append(call.body())
        self.paths.append(call.path())
        return self.replies.pop(0)


struct _Fixed(AuthzClock, Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now

    def now_unix_seconds(mut self) -> Int64:
        return self.now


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


def _user_token() raises -> String:
    var claim = IdentityClaim.for_user(
        issuer=ISSUER,
        subject=_id(USER),
        org=_id(ORG),
        audience=_id(APP),
        iat=NOW,
    )
    return identity_signer(SecretValue(Span(_scalar(0x40)))).sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )


def _question(action: String) raises -> AuthzCheckRequest:
    return AuthzCheckRequest(
        resource_type=1, resource_id=_id(BOOK), action=action
    )


def test_the_check_is_asked_for_this_app_with_its_credential() raises:
    var c = permission_check(
        _flags(True),
        SecretValue(Span(_scalar(0x41))),
        _Scripted().then(200, ALLOW),
        _Fixed(NOW),
    )
    var token = _user_token()
    assert_true(c.decide(token, _question("write"), NOW).is_allowed())
    assert_equal(c.audience().to_hyphenated(), APP)
    ref t = c.transport()
    assert_equal(t.paths[0], "/v1/authz/check")
    assert_equal(t.authorizations[0], String("Bearer ") + token)
    assert_equal(
        t.bodies[0],
        String('{"audience":"')
        + APP
        + '","resourceType":1,"resourceId":"'
        + BOOK
        + '","action":"write"}',
    )
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(0x41)))).public_jwk())
    var credential = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)), issuer=String(APP), audience=_id(APP)
    ).verify(t.credentials[0], NOW)
    assert_equal(credential.subject().to_hyphenated(), APP)


def test_an_allow_is_kept_and_a_deny_is_not() raises:
    var c = permission_check(
        _flags(True),
        SecretValue(Span(_scalar(0x41))),
        _Scripted().then(200, ALLOW).then(200, DENY).then(200, DENY),
        _Fixed(NOW),
    )
    var token = _user_token()
    assert_true(c.decide(token, _question("read"), NOW).is_allowed())
    assert_true(c.decide(token, _question("read"), NOW + 10).from_cache())
    assert_true(c.decide(token, _question("delete"), NOW).is_denied())
    assert_true(c.decide(token, _question("delete"), NOW + 1).is_denied())
    assert_equal(c.live_call_count(), 3)


def test_a_check_needs_the_app_id() raises:
    var err = String("")
    try:
        _ = permission_check(
            _flags(False),
            SecretValue(Span(_scalar(0x41))),
            _Scripted(),
            _Fixed(NOW),
        )
    except e:
        err = String(e)
    assert_equal(err, "app_framework: --app-id is missing")


def test_a_key_that_is_no_scalar_is_refused() raises:
    var err = String("")
    try:
        _ = permission_check(
            _flags(True), SecretValue(Span(_scalar(0))), _Scripted(), _Fixed(NOW)
        )
    except e:
        err = String(e)
    assert_true(err.startswith("JoseError: "), err)
    assert_false(err.startswith("app_framework"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

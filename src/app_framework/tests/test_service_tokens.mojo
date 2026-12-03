# =============================================================================
# test_service_tokens.mojo: the app's service tokens over a scripted login
#   service. Time is a parameter: NOW is fixed, and `fetch_count()` tells a
#   reused token from a new fetch.
# =============================================================================
#
# What each case holds:
# - the call on the wire: method, path, the credential header (signed by the
#   app's key, naming the app as `sub` and `aud`) and the exact body;
# - a 300-second token is served until 60 s before it expires (the last
#   second served is NOW + 239) and fetched again at NOW + 240; a shorter
#   one by its own `expiresInSeconds`;
# - a clock that steps back before the fetch gets a new token;
# - one token per target: a second target is a second fetch;
# - a failed refresh (no reply, a non-200, an unreadable reply) raises and
#   drops the held token: the next call fetches, it never serves the old
#   one;
# - each refused reply by its exact message: not an object, a member twice,
#   no token or a token with a space, an audience that is not a UUID or is
#   the app itself, no actingOrgId, an expiresInSeconds of 0, 301, 1.5 or a
#   string; unknown members are ignored;
# - a target outside the name grammar is refused before any call;
# - invalidate drops one target's token only;
# - the tokens need --app-id.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import (
    AppFlags,
    ServiceTokenCall,
    ServiceTokenReply,
    ServiceTokens,
    ServiceTokenTransport,
    SettingDeclaration,
)
from identity_token import IdentityTokenVerifier, identity_signer
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid.uuid import from_hyphenated

comptime APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime REGISTRY_ID = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime NOW: Int64 = 1800000000
comptime DOWN: Int = -1


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _reply(token: String, life: String) -> String:
    return (
        String('{"token":"')
        + token
        + '","audience":"'
        + REGISTRY_ID
        + '","actingOrgId":"'
        + ORG
        + '","expiresInSeconds":'
        + life
        + "}"
    )


struct _Login(ServiceTokenTransport, Movable):
    var replies: List[ServiceTokenReply]
    var methods: List[String]
    var paths: List[String]
    var credentials: List[String]
    var content_types: List[String]
    var header_counts: List[Int]
    var bodies: List[String]

    def __init__(out self):
        self.replies = List[ServiceTokenReply]()
        self.methods = List[String]()
        self.paths = List[String]()
        self.credentials = List[String]()
        self.content_types = List[String]()
        self.header_counts = List[Int]()
        self.bodies = List[String]()

    def then(var self, status: Int, body: String) -> _Login:
        self.replies.append(ServiceTokenReply(status, body))
        return self^

    def token(var self, token: String, life: Int = 300) -> _Login:
        self.replies.append(ServiceTokenReply(200, _reply(token, String(life))))
        return self^

    def post_service_token(
        mut self, call: ServiceTokenCall
    ) raises -> ServiceTokenReply:
        self.methods.append(call.method())
        self.paths.append(call.path())
        self.credentials.append(call.header("x-komira-app-credential").value())
        self.content_types.append(call.header_value(1))
        self.header_counts.append(call.header_count())
        self.bodies.append(call.body())
        var r = self.replies.pop(0)
        if r.status == DOWN:
            raise Error("scripted: connection refused")
        return r^


def _flags(with_app: Bool) raises -> AppFlags:
    var a = List[String]()
    a.append(String("--issuer-url=https://login.demo.example"))
    a.append(String("--registry-url=https://login.demo.example"))
    a.append(String("--notifications-url=https://notify.demo.example"))
    a.append(String("--relay-url=https://relay.demo.example"))
    if with_app:
        a.append(String("--app-id=") + APP)
    var start = AppFlags.parse(a, List[SettingDeclaration](), version=String("1"))
    return start.take_flags()


def _tokens(var login: _Login) raises -> ServiceTokens[_Login]:
    return ServiceTokens[_Login](
        _flags(True), SecretValue(Span(_scalar(0x41))), login^
    )


def _err(mut s: ServiceTokens[_Login], target: String, now: Int64) -> String:
    try:
        _ = s.token_for(target, now)
    except e:
        return String(e)
    return String("")


def test_the_call_on_the_wire() raises:
    var s = _tokens(_Login().token("t1"))
    assert_equal(s.token_for("registry", NOW), "t1")
    ref l = s.transport()
    assert_equal(l.methods[0], "POST")
    assert_equal(l.paths[0], "/v1/identity/service-token")
    assert_equal(l.header_counts[0], 2)
    assert_equal(l.content_types[0], "application/json")
    assert_equal(
        l.bodies[0],
        String('{"callerDeploymentId":"') + APP + '","audience":"registry"}',
    )
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(0x41)))).public_jwk())
    var credential = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)),
        issuer=String(APP),
        audience=from_hyphenated(APP),
    ).verify(l.credentials[0], NOW)
    assert_equal(credential.subject().to_hyphenated(), APP)


def test_a_target_cannot_add_a_member() raises:
    var call = ServiceTokenCall(
        app_credential=String("c"),
        caller=from_hyphenated(APP),
        target=String('x","audience":"y'),
    )
    assert_equal(
        call.body(),
        String('{"callerDeploymentId":"')
        + APP
        + '","audience":"x\\",\\"audience\\":\\"y"}',
    )
    assert_equal(call.header_name(0), "x-komira-app-credential")
    assert_equal(call.header_value(0), "c")
    assert_equal(call.header_name(1), "content-type")
    assert_false(Bool(call.header("authorization")))


def test_the_token_refreshes_60_seconds_before_it_expires() raises:
    var s = _tokens(_Login().token("t1").token("t2"))
    assert_equal(s.token_for("registry", NOW), "t1")
    assert_equal(s.cached_expiry("registry").value(), NOW + 300)
    assert_equal(s.token_for("registry", NOW + 239), "t1")
    assert_equal(s.fetch_count(), 1)
    assert_equal(s.token_for("registry", NOW + 240), "t2")
    assert_equal(s.fetch_count(), 2)
    assert_equal(s.cached_expiry("registry").value(), NOW + 540)


def test_a_shorter_token_refreshes_by_its_own_lifetime() raises:
    var s = _tokens(_Login().token("t1", 90).token("t2"))
    assert_equal(s.token_for("registry", NOW), "t1")
    assert_equal(s.token_for("registry", NOW + 29), "t1")
    assert_equal(s.token_for("registry", NOW + 30), "t2")


def test_a_clock_that_steps_back_gets_a_new_token() raises:
    var s = _tokens(_Login().token("t1").token("t2"))
    assert_equal(s.token_for("registry", NOW), "t1")
    assert_equal(s.token_for("registry", NOW - 1), "t2")
    assert_equal(s.fetch_count(), 2)


def test_one_token_per_target() raises:
    var s = _tokens(_Login().token("for-registry").token("for-notify"))
    assert_equal(s.token_for("registry", NOW), "for-registry")
    assert_equal(s.token_for("notifications", NOW), "for-notify")
    assert_equal(s.token_for("registry", NOW + 1), "for-registry")
    assert_equal(s.token_for("notifications", NOW + 1), "for-notify")
    assert_equal(s.fetch_count(), 2)
    assert_false(Bool(s.cached_expiry("relay")))


def test_a_failed_refresh_serves_nothing() raises:
    var s = _tokens(_Login().token("t1").then(DOWN, "").token("t3"))
    assert_equal(s.token_for("registry", NOW), "t1")
    assert_equal(
        _err(s, "registry", NOW + 240),
        "app_framework: the service token request for registry got no reply",
    )
    assert_false(Bool(s.cached_expiry("registry")))
    assert_equal(s.token_for("registry", NOW + 241), "t3")
    assert_equal(s.fetch_count(), 3)


def test_a_refusal_names_the_status_and_serves_nothing() raises:
    var s = _tokens(
        _Login().token("t1").then(401, '{"code":"app_unauthenticated"}')
    )
    _ = s.token_for("registry", NOW)
    s.invalidate("registry")
    assert_equal(
        _err(s, "registry", NOW + 1),
        "app_framework: the login service answered 401 to the service token"
        " request for registry",
    )
    assert_false(Bool(s.cached_expiry("registry")))


def test_a_time_that_is_not_in_seconds_is_refused() raises:
    var s = _tokens(_Login())
    var err = _err(s, "registry", NOW * 1_000_000)
    assert_true(err.startswith("IdentityTokenError: "), err)
    assert_equal(s.fetch_count(), 0)


def _reply_err(body: String) raises -> String:
    var s = _tokens(_Login().then(200, body))
    var err = _err(s, "registry", NOW)
    assert_false(Bool(s.cached_expiry("registry")))
    return err^


def test_each_unreadable_reply_is_refused() raises:
    var not_json = (
        "app_framework: the service token reply is not one JSON object with"
        " each member once"
    )
    var no_token = "app_framework: the service token reply's token is not a token"
    var bad_aud = "app_framework: the service token reply's audience is not a UUID"
    var bad_org = (
        "app_framework: the service token reply's actingOrgId is not a UUID"
    )
    var bad_life = (
        "app_framework: the service token reply's expiresInSeconds is not an"
        " integer from 1 to 300"
    )
    var good = _reply("t", "300")
    assert_equal(_reply_err("not json"), not_json)
    assert_equal(_reply_err('{"token":"a","token":"b"}'), not_json)
    assert_equal(
        _reply_err('["t"]'),
        "app_framework: the service token reply is not a JSON object",
    )
    assert_equal(_reply_err(good.replace('"token":"t"', '"tok":"t"')), no_token)
    assert_equal(_reply_err(good.replace('"token":"t"', '"token":7')), no_token)
    assert_equal(_reply_err(good.replace('"token":"t"', '"token":""')), no_token)
    assert_equal(
        _reply_err(good.replace('"token":"t"', '"token":"a b"')), no_token
    )
    assert_equal(
        _reply_err(good.replace('"token":"t"', '"token":"a~\\u00e9"')), no_token
    )
    assert_equal(
        _reply_err(good.replace(String(REGISTRY_ID), String("registry"))), bad_aud
    )
    assert_equal(
        _reply_err(good.replace(String(REGISTRY_ID), String(REGISTRY_ID).upper())), bad_aud
    )
    assert_equal(
        _reply_err(good.replace('"audience":"', '"audience":1,"x":"')), bad_aud
    )
    assert_equal(
        _reply_err(good.replace(String(REGISTRY_ID), String(APP))),
        "app_framework: the service token reply's audience is the app itself",
    )
    assert_equal(
        _reply_err(good.replace('"actingOrgId"', '"actingOrg"')), bad_org
    )
    assert_equal(_reply_err(_reply("t", "0")), bad_life)
    assert_equal(_reply_err(_reply("t", "301")), bad_life)
    assert_equal(_reply_err(_reply("t", "1.5")), bad_life)
    assert_equal(_reply_err(_reply("t", '"300"')), bad_life)
    assert_equal(
        _reply_err(good.replace(',"expiresInSeconds":300', "")), bad_life
    )


def test_unknown_reply_members_are_ignored() raises:
    var s = _tokens(
        _Login().then(200, _reply("t", "1").replace("{", '{"scope":[1],'))
    )
    assert_equal(s.token_for("registry", NOW), "t")


def test_a_target_outside_the_grammar_is_refused_before_any_call() raises:
    var s = _tokens(_Login())
    var chars = (
        "app_framework: a service token target is lowercase letters, digits"
        " and -: an app name or an app id"
    )
    var length = (
        "app_framework: a service token target is 1 to 64 bytes: an app name"
        " or an app id"
    )
    assert_equal(_err(s, "", NOW), length)
    assert_equal(_err(s, String("a") * 65, NOW), length)
    assert_equal(_err(s, "Registry", NOW), chars)
    assert_equal(_err(s, "registry/v1", NOW), chars)
    assert_equal(_err(s, "reg{istry", NOW), chars)
    assert_equal(s.fetch_count(), 0)


def test_an_app_id_is_a_target_and_the_reply_must_name_it() raises:
    var s = _tokens(_Login().token("t"))
    assert_equal(s.token_for(String(REGISTRY_ID), NOW), "t")
    var other = String("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60e5")
    var wrong = _tokens(_Login().token("t"))
    assert_equal(
        _err(wrong, other, NOW),
        String("app_framework: the service token reply's audience is not the")
        + " target "
        + other,
    )
    assert_false(Bool(wrong.cached_expiry(other)))


def test_invalidate_drops_one_target_only() raises:
    var s = _tokens(_Login().token("r1").token("n1").token("r2"))
    _ = s.token_for("registry", NOW)
    _ = s.token_for("notifications", NOW)
    s.invalidate("registry")
    s.invalidate("relay")
    assert_false(Bool(s.cached_expiry("registry")))
    assert_equal(s.token_for("notifications", NOW + 1), "n1")
    assert_equal(s.token_for("registry", NOW + 1), "r2")
    assert_equal(s.fetch_count(), 3)


def test_the_tokens_need_the_app_id() raises:
    var err = String("")
    try:
        _ = ServiceTokens[_Login](
            _flags(False), SecretValue(Span(_scalar(0x41))), _Login()
        )
    except e:
        err = String(e)
    assert_equal(err, "app_framework: --app-id is missing")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

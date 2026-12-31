# =============================================================================
# test_authz_port.mojo: `LiveAuthzClient` as an `AuthzPort`. An allow is
#   True and a deny False; an unavailable check raises, so a gate answers 503
#   and never allows; a principal with no presented credential and a resource
#   that is not an ordinal kind, a UUID id and an optional UUID scope raise
#   without asking; the scope attribute goes on the wire; the client's clock
#   is the time the cache is read at.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.blocking_runtime import BlockingRuntime
from authz_api import AuthzAction, AuthzResource
from authz_live import (
    AUTHZ_LIVE_SCOPE_ATTRIBUTE,
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckTransport,
    AuthzClock,
    LiveAuthzClient,
    SystemAuthzClock,
)
from http_server.middleware import PresentedCredential, Principal
from identity_token import (
    IDENTITY_TOKEN_TYP,
    IdentityClaim,
    RefreshingIdentityTokenSource,
    identity_signer,
)
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime RT = BlockingRuntime[NoopSink]
comptime ISS = "https://login.example.com"
comptime APP_ISS = "https://app.example.com"
comptime USER = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime RES = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime SCOPE = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6202"
comptime NOW: Int64 = 1800000000
comptime UNAVAILABLE = "AuthzLiveError: the permission check is unavailable"
comptime NOT_ORDINAL = (
    "AuthzLiveError: the resource kind is not a resource type ordinal"
)


struct Scripted(AuthzCheckTransport, Movable):
    """Answers every call with `status` and `body`, and records each body."""

    var status: Int
    var body: String
    var bodies: List[String]

    def __init__(out self, status: Int, body: String):
        self.status = status
        self.body = body
        self.bodies = List[String]()

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.bodies.append(call.body())
        return AuthzCheckReply(self.status, self.body)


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


def _client(
    status: Int, body: String = ""
) raises -> LiveAuthzClient[Scripted, Fixed]:
    var source = RefreshingIdentityTokenSource(
        SecretValue(Span(_scalar(0x41))),
        issuer=APP_ISS,
        subject=_id(APP),
        org=_id(ORG),
        audience=_id(APP),
    )
    return LiveAuthzClient[Scripted, Fixed](
        Scripted(status, body),
        Fixed(NOW),
        audience=_id(APP),
        app_tokens=source^,
    )


def _token() raises -> String:
    var claim = IdentityClaim.for_user(
        issuer=ISS, subject=_id(USER), org=_id(ORG), audience=_id(APP), iat=NOW
    )
    return identity_signer(SecretValue(Span(_scalar(0x40)))).sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )


def _principal(token: String) raises -> Principal:
    return Principal(scheme=String("jwt"), subject=String(USER)).with_presented(
        PresentedCredential(token)
    )


def _resource(kind: String = "3", id: String = RES) -> AuthzResource:
    return AuthzResource(kind=kind, id=id)


def _check(
    mut c: LiveAuthzClient[Scripted, Fixed],
    principal: Principal,
    resource: AuthzResource,
    action: AuthzAction = AuthzAction.write(),
) raises -> Bool:
    var rt = RT(NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    ref reactor = rt.reactor()
    return c.check[RT](reactor, principal, action, resource)


def _refusal(
    mut c: LiveAuthzClient[Scripted, Fixed],
    principal: Principal,
    resource: AuthzResource,
) -> String:
    try:
        _ = _check(c, principal, resource)
    except e:
        return String(e)
    return String("")


def test_an_allow_is_true() raises:
    var c = _client(200, '{"allow":true}')
    assert_true(_check(c, _principal(_token()), _resource()))
    assert_equal(
        c.transport().bodies[0],
        String('{"audience":"')
        + APP
        + '","resourceType":3,"resourceId":"'
        + RES
        + '","action":"write"}',
    )


def test_a_deny_is_false() raises:
    var c = _client(200, '{"allow":false}')
    assert_false(_check(c, _principal(_token()), _resource()))


def test_an_unavailable_check_raises_and_never_allows() raises:
    var statuses = List[Int]()
    statuses.append(401)
    statuses.append(503)
    for i in range(len(statuses)):
        var c = _client(statuses[i], '{"allow":true}')
        assert_equal(
            _refusal(c, _principal(_token()), _resource()), UNAVAILABLE
        )
    # A 200 it cannot read, too.
    var broken = _client(200, "{}")
    assert_equal(
        _refusal(broken, _principal(_token()), _resource()), UNAVAILABLE
    )


def test_a_principal_with_no_presented_credential_raises_without_asking() raises:
    var c = _client(200, '{"allow":true}')
    var bare = Principal(scheme=String("session"), subject=String(USER))
    assert_equal(
        _refusal(c, bare, _resource()),
        "AuthzLiveError: the principal presented no credential",
    )
    assert_equal(c.live_call_count(), 0)


def test_a_kind_that_is_not_an_ordinal_raises_without_asking() raises:
    var kinds = List[String]()
    kinds.append("")
    kinds.append("repo")
    kinds.append("-3")
    kinds.append("3a")
    kinds.append(" 3")
    kinds.append("1234567890123456789")
    var c = _client(200, '{"allow":true}')
    for i in range(len(kinds)):
        assert_equal(
            _refusal(c, _principal(_token()), _resource(kinds[i])),
            NOT_ORDINAL,
            kinds[i],
        )
    assert_equal(c.live_call_count(), 0)


def test_the_longest_ordinal_is_sent_as_written() raises:
    var c = _client(200, '{"allow":true}')
    assert_true(
        _check(c, _principal(_token()), _resource("123456789012345678"))
    )
    assert_true(
        c.transport().bodies[0].find('"resourceType":123456789012345678,').or_else(-1) > 0
    )


def test_an_id_that_is_not_a_uuid_raises_without_asking() raises:
    var c = _client(200, '{"allow":true}')
    assert_equal(
        _refusal(c, _principal(_token()), _resource("3", "")),
        "AuthzLiveError: the resource id is not a UUID",
    )
    assert_equal(
        _refusal(c, _principal(_token()), _resource("3", "doc-1")),
        "AuthzLiveError: the resource id is not a UUID",
    )
    assert_equal(c.live_call_count(), 0)


def test_the_scope_attribute_goes_on_the_wire_and_a_bad_one_raises() raises:
    assert_equal(AUTHZ_LIVE_SCOPE_ATTRIBUTE, "scope")
    var c = _client(200, '{"allow":true}')
    var scoped = _resource().with_attribute("scope", SCOPE)
    assert_true(_check(c, _principal(_token()), scoped))
    assert_true(
        c.transport().bodies[0].endswith(
            String(',"workspaceId":"') + SCOPE + '"}'
        )
    )
    var bad = _resource().with_attribute("scope", "everywhere")
    assert_equal(
        _refusal(c, _principal(_token()), bad),
        "AuthzLiveError: the scope is not a UUID",
    )
    assert_equal(c.live_call_count(), 1)


def test_the_clients_clock_is_the_time_the_cache_is_read_at() raises:
    var c = _client(200, '{"allow":true}')
    var p = _principal(_token())
    assert_true(_check(c, p, _resource()))
    c.clock().now = NOW + 299
    assert_true(_check(c, p, _resource()))
    assert_equal(c.live_call_count(), 1)
    # At 300 s the entry is gone: asked again.
    c.clock().now = NOW + 300
    _ = _check(c, p, _resource())
    assert_equal(c.live_call_count(), 2)


def test_the_system_clock_reads_seconds_not_milliseconds() raises:
    # Between 2001 and 5138 in seconds: a value in milliseconds or
    # microseconds would be above the ceiling.
    var clock = SystemAuthzClock()
    var now = clock.now_unix_seconds()
    assert_true(now > 1_000_000_000)
    assert_true(now < 100_000_000_000)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

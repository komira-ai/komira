# =============================================================================
# test_service_auth.mojo -- who may call the registry: the token, the caller's
#   kind, and the login service's live permission check.
# =============================================================================
#
# Each test drives `RegistryService` in process over a memory store, with
# app_framework's real token verifier (ES256, a fixed key set and clock) and
# real permission check over a scripted login service. Tokens are minted here
# with http_auth.testing's ES256 signer and a fixed key.
#
#   test_no_token_is_401_missing_token
#       no Authorization header, or another scheme: 401 missing_token with a
#       bare `Bearer` challenge, and the login service is not asked
#   test_a_malformed_header_is_400_invalid_request
#       `Bearer` with no token, or two credentials
#   test_a_bad_token_is_401_invalid_token
#       a wrong signature, another environment's issuer, another app's
#       audience, an expired token: 401 with `Bearer error="invalid_token"`
#   test_a_token_without_kind_or_org_is_401
#       a token whose sub_kind is neither user nor service, or with no org
#   test_the_route_is_checked_before_the_token
#       an unknown path is 404 and a wrong method 405 with Allow, with no
#       token at all
#   test_a_registrar_can_register
#       a person the login service allows to write `app` registers: 201, and
#       the question names the app resource, write, and the registry's id
#   test_a_viewer_cannot_register
#       a person the login service denies: 403 permission_denied with the
#       login service's reason, and nothing is stored
#   test_an_app_cannot_register_itself
#       an app's service token on Register, Update, Retire and History is 403
#       permission_denied before the login service is asked
#   test_register_needs_the_tokens_organization
#       a person of another organization: 403 permission_denied
#   test_the_login_services_401_is_invalid_token
#   test_the_login_service_down_is_503
#       a 503, a 422 or no reply at all: 503 unavailable with Retry-After,
#       and nothing is stored
#   test_the_key_set_down_is_503
#       the identity key set cannot be fetched: 503 unavailable
#   test_reads_are_asked_as_read
#       List asks `app_list` read, Get asks `app` read
#   test_every_write_asks_its_action_on_the_app
#       Update asks `app` write, History `app` read and Retire `app` delete,
#       each with the app's resource id
#   test_a_deny_refuses_every_call_and_changes_nothing
#       with the login service denying, Update (a stale base_version too,
#       which is 403 and not 409), Retire, Get, List and History are 403
#       permission_denied, and the app stays at version 2, active
#   test_an_apps_token_can_read
#       an app's service token reads Get and List, asked of the login service
#   test_the_middlewares_refusals_map_to_the_wire
#       http_auth's 400 is invalid_request; its 503's Retry-After is kept,
#       held to 300, and 1 when absent or not a number; a 401 without a bare
#       challenge is invalid_token
#   test_the_store_down_is_503
#       a store that cannot be read or written: every call is 503
#       unavailable with Retry-After, naming the store's failure
#   test_a_register_body_that_is_not_utf8_is_invalid_json
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import AppFlags, permission_check, token_verifier
from app_registry import (
    AppKey,
    AppPage,
    ChangedBy,
    Envelope,
    MemoryRegistryStore,
    RegistryError,
    RegistryStore,
    RetireResult,
    VersionPage,
    WriteResult,
)
from app_registry_http.service import _from_middleware
from app_record import AppRecord
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from app_registry_http import (
    FixedRegistryClock,
    RESOURCE_TYPE_APP,
    RESOURCE_TYPE_APP_LIST,
    RegistryService,
    registry_config,
    registry_settings,
    resource_id,
)
from app_registry_http.sources import AppIdSource
from app_registry import IssuerPort, NotificationPort
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from authz_live import AuthzCheckCall, AuthzCheckReply, AuthzCheckTransport, AuthzClock
from db import Uuid, from_hyphenated
from http_auth import Es256JwksVerifier, FixedAuthClock, ScriptedJwksFetcher
from http_auth.testing import ec_jwks_json, sign_es256_compact
from http_core.codec.types import HttpMethod, HttpRequest, HttpResponse
from json import JsonValue, parse_json_bytes
from secret_store import SecretValue

comptime Rt = BlockingRuntime[NoopSink]

comptime NOW: Int64 = 1800000000
comptime NOW_US: Int64 = NOW * 1_000_000
comptime ISSUER = "https://login.demo.example"
comptime REGISTRY_APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"
comptime OTHER_ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e91"
comptime PERSON = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime LEDGER_ID = "019a0000-0000-7000-8000-000000000001"
comptime LOGIN_KEY = 0x40
comptime REGISTRY_KEY = 0x41
comptime OTHER_KEY = 0x42
comptime KID = "k1"
comptime ALLOW = '{"allow":true}'
comptime DENY = '{"allow":false,"reason":"no_membership"}'
comptime DOWN = -1


# --- the login service, the ports, the ids ----------------------------------


struct Login(AuthzCheckTransport, Movable):
    """Answers every check with `status` and `body` (DOWN raises), and keeps
    each question's body."""

    var status: Int
    var body: String
    var questions: List[String]

    def __init__(out self, status: Int, body: String):
        self.status = status
        self.body = body
        self.questions = List[String]()

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.questions.append(call.body())
        if self.status == DOWN:
            raise Error("login: connection refused")
        return AuthzCheckReply(self.status, self.body)


struct LoginClock(AuthzClock, Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now

    def now_unix_seconds(mut self) -> Int64:
        return self.now


struct Ids(AppIdSource):
    """The app ids `019a0000-0000-7000-8000-00000000000n`, n from 1."""

    var drawn: Int

    def __init__(out self):
        self.drawn = 0

    def next_app_id(mut self) raises -> Uuid:
        self.drawn += 1
        var n = String(self.drawn)
        while n.byte_length() < 12:
            n = "0" + n.copy()
        return from_hyphenated(String("019a0000-0000-7000-8000-") + n)


struct Issuer(IssuerPort, Movable):
    var disabled: Int

    def __init__(out self):
        self.disabled = 0

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        self.disabled += 1


struct Notifier(NotificationPort, Movable):
    var resolved: Int

    def __init__(out self):
        self.resolved = 0

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        self.resolved += 1


struct DownStore(RegistryStore):
    """A store whose backend is down: every call raises unavailable."""

    def __init__(out self):
        pass

    def register[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        app_id: Uuid,
        record: AppRecord,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> WriteResult:
        raise RegistryError.store_failed(String("the database is down"))

    def update[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        base_version: Int64,
        record: AppRecord,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> WriteResult:
        raise RegistryError.store_failed(String("the database is down"))

    def retire[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut issuer: I,
        mut notifier: N,
        key: AppKey,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> RetireResult:
        raise RegistryError.store_failed(String("the database is down"))

    def pass_on_retired[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](mut self, mut reactor: Reactor[RT.Sink], mut issuer: I, mut notifier: N) raises RegistryError -> Int:
        raise RegistryError.store_failed(String("the database is down"))

    def get[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, version: Optional[Int64]) raises RegistryError -> Envelope:
        raise RegistryError.store_failed(String("the database is down"))

    def list[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        environment_id: String,
        include_retired: Bool,
        after_name: Optional[String],
        limit: Int,
    ) raises RegistryError -> AppPage:
        raise RegistryError.store_failed(String("the database is down"))

    def versions[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], key: AppKey, after_version: Int64, limit: Int
    ) raises RegistryError -> VersionPage:
        raise RegistryError.store_failed(String("the database is down"))


comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]
comptime Service = RegistryService[
    MemoryRegistryStore, Verifier, Login, LoginClock, FixedRegistryClock, Ids, Issuer, Notifier
]
comptime DownService = RegistryService[DownStore, Verifier, Login, LoginClock, FixedRegistryClock, Ids, Issuer, Notifier]


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _flags() raises -> AppFlags:
    var line = List[String]()
    line.append(String("--issuer-url=") + ISSUER)
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=") + REGISTRY_APP)
    line.append(String("--environment-id=demo"))
    line.append(String("--organization-id=") + ORG)
    var start = AppFlags.parse(line, registry_settings(), version=String("1"))
    return start.take_flags()


def _down_service() raises -> DownService:
    var flags = _flags()
    var keys = ScriptedJwksFetcher()
    keys.add(200, String("max-age=300"), ec_jwks_json(_scalar(LOGIN_KEY), String(KID)))
    var verifier = token_verifier(flags, keys^, FixedAuthClock(NOW))
    var authz = permission_check(
        flags, SecretValue(Span(_scalar(REGISTRY_KEY))), Login(200, String(ALLOW)), LoginClock(NOW)
    )
    return DownService(
        registry_config(flags),
        DownStore(),
        verifier^,
        authz^,
        FixedRegistryClock(NOW_US),
        Ids(),
        Issuer(),
        Notifier(),
    )


def _service(var login: Login, keys_up: Bool = True) raises -> Service:
    var flags = _flags()
    var keys = ScriptedJwksFetcher()
    if keys_up:
        keys.add(200, String("max-age=300"), ec_jwks_json(_scalar(LOGIN_KEY), String(KID)))
    else:
        keys.add_failure()
    var verifier = token_verifier(flags, keys^, FixedAuthClock(NOW))
    var authz = permission_check(flags, SecretValue(Span(_scalar(REGISTRY_KEY))), login^, LoginClock(NOW))
    return Service(
        registry_config(flags),
        MemoryRegistryStore(),
        verifier^,
        authz^,
        FixedRegistryClock(NOW_US),
        Ids(),
        Issuer(),
        Notifier(),
    )


def _token(
    sub: String = PERSON,
    kind: String = "user",
    org: String = ORG,
    iss: String = ISSUER,
    aud: String = REGISTRY_APP,
    key: Int = LOGIN_KEY,
    iat: Int64 = NOW,
) raises -> String:
    var payload = String('{"iss":"') + iss + '","sub":"' + sub + '"'
    if kind.byte_length() > 0:
        payload += String(',"sub_kind":"') + kind + '"'
    payload += String(',"aud":"') + aud + '"'
    if org.byte_length() > 0:
        payload += String(',"org":"') + org + '"'
    payload += String(',"iat":') + String(iat) + ',"exp":' + String(iat + 300) + "}"
    return sign_es256_compact(String('{"alg":"ES256","typ":"JWT","kid":"') + KID + '"}', payload, _scalar(key))


def _record(name: String = "ledger", org: String = ORG) -> String:
    return (
        String('{"name":"')
        + name
        + '","environment_id":"demo","organization_id":"'
        + org
        + '","display_name":"Ledger","description":"The books.",'
        + '"url":"https://ledger.demo.example/",'
        + '"owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://ledger.demo.example/","settings":[]}'
    )


def _request(
    method: HttpMethod, path: String, authorization: String = "", body: String = "", query: String = ""
) -> HttpRequest:
    var r = HttpRequest(method, path)
    r.query_string = query
    if authorization.byte_length() > 0:
        r.headers[String("authorization")] = authorization
    if body.byte_length() > 0:
        r.headers[String("content-type")] = String("application/json")
        r.body = List[UInt8](body.as_bytes())
    return r^


def _bearer(token: String) -> String:
    return String("Bearer ") + token


def _call(mut svc: Service, var req: HttpRequest) raises -> HttpResponse:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return svc.dispatch[Rt](reactor, req^)


def _call_down(mut svc: DownService, var req: HttpRequest) raises -> HttpResponse:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return svc.dispatch[Rt](reactor, req^)


def _json(r: HttpResponse) raises -> JsonValue:
    return parse_json_bytes(r.body)


def _code(r: HttpResponse) raises -> String:
    return _json(r).get(String("error")).get(String("code")).as_string()


def _message(r: HttpResponse) raises -> String:
    return _json(r).get(String("error")).get(String("message")).as_string()


def _registered(mut svc: Service) raises -> Bool:
    var r = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger"), _bearer(_token())))
    return Int(r.status) == 200


# --- the token ---------------------------------------------------------------


def test_no_token_is_401_missing_token() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), String(""), _record()))
    assert_equal(Int(r.status), 401)
    assert_equal(_code(r), "missing_token")
    assert_equal(r.headers[String("www-authenticate")], "Bearer")
    var other = _call(svc, _request(HttpMethod.get(), String("/v1/apps"), String("Basic dXNlcjpwYXNz")))
    assert_equal(Int(other.status), 401)
    assert_equal(_code(other), "missing_token")
    assert_equal(len(svc.authz().transport().questions), 0)


def test_a_malformed_header_is_400_invalid_request() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var r = _call(svc, _request(HttpMethod.get(), String("/v1/apps"), String("Bearer")))
    assert_equal(Int(r.status), 400)
    assert_equal(_code(r), "invalid_request")
    var two = _call(svc, _request(HttpMethod.get(), String("/v1/apps"), _bearer(_token()) + ", Bearer x"))
    assert_equal(Int(two.status), 400)
    assert_equal(_code(two), "invalid_request")


def _refused(mut svc: Service, token: String) raises -> HttpResponse:
    return _call(svc, _request(HttpMethod.get(), String("/v1/apps"), _bearer(token)))


def test_a_bad_token_is_401_invalid_token() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var tokens = List[String]()
    tokens.append(_token(key=OTHER_KEY))
    tokens.append(_token(iss="https://login.staging.example"))
    tokens.append(_token(aud=LEDGER_ID))
    tokens.append(_token(iat=NOW - 400))
    for i in range(len(tokens)):
        var r = _refused(svc, tokens[i])
        assert_equal(Int(r.status), 401)
        assert_equal(_code(r), "invalid_token")
        assert_equal(r.headers[String("www-authenticate")], 'Bearer error="invalid_token"')
        assert_equal(_message(r), "the token is not valid here")
    assert_equal(len(svc.authz().transport().questions), 0)


def test_a_token_without_kind_or_org_is_401() raises:
    var svc = _service(Login(200, String(ALLOW)))
    assert_equal(_code(_refused(svc, _token(kind=""))), "invalid_token")
    assert_equal(_code(_refused(svc, _token(kind="robot"))), "invalid_token")
    assert_equal(_code(_refused(svc, _token(org=""))), "invalid_token")


def test_the_route_is_checked_before_the_token() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var missing = _call(svc, _request(HttpMethod.get(), String("/v1/things")))
    assert_equal(Int(missing.status), 404)
    assert_equal(_code(missing), "route_not_found")
    var method = _call(svc, _request(HttpMethod.patch(), String("/v1/apps/ledger")))
    assert_equal(Int(method.status), 405)
    assert_equal(_code(method), "method_not_allowed")
    assert_equal(method.headers[String("allow")], "DELETE, GET, PUT")


# --- the permission ----------------------------------------------------------


def test_a_registrar_can_register() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    assert_equal(Int(r.status), 201)
    var body = _json(r)
    assert_equal(body.get(String("environment_id")).as_string(), "demo")
    assert_equal(body.get(String("app_id")).as_string(), LEDGER_ID)
    assert_equal(body.get(String("version")).as_int64(), 1)
    assert_equal(body.get(String("changed_by")).get(String("person")).as_string(), PERSON)
    ref questions = svc.authz().transport().questions
    assert_equal(len(questions), 1)
    var q = parse_json_bytes(List[UInt8](questions[0].as_bytes()))
    assert_equal(q.get(String("audience")).as_string(), REGISTRY_APP)
    assert_equal(q.get(String("resourceType")).as_int64(), Int64(RESOURCE_TYPE_APP))
    assert_equal(
        q.get(String("resourceId")).as_string(),
        resource_id(RESOURCE_TYPE_APP, String("demo"), String("ledger")).to_hyphenated(),
    )
    assert_equal(q.get(String("action")).as_string(), "write")


def test_a_viewer_cannot_register() raises:
    var svc = _service(Login(200, String(DENY)))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    assert_equal(Int(r.status), 403)
    assert_equal(_code(r), "permission_denied")
    assert_equal(_message(r), "no_membership")
    svc.authz().transport().body = String('{"allow":false}')
    var bare = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    assert_equal(_message(bare), "the login service denied the call")
    svc.authz().transport().body = String(ALLOW)
    assert_false(_registered(svc))


def test_an_app_cannot_register_itself() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var app = _bearer(_token(sub=LEDGER_ID, kind="service"))
    var calls = List[HttpRequest]()
    calls.append(_request(HttpMethod.post(), String("/v1/apps"), app, _record()))
    calls.append(
        _request(HttpMethod.put(), String("/v1/apps/ledger"), app, String('{"base_version":1,"record":') + _record() + "}")
    )
    calls.append(_request(HttpMethod.delete(), String("/v1/apps/ledger"), app))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/ledger/versions"), app))
    while len(calls) > 0:
        var r = _call(svc, calls.pop(0))
        assert_equal(Int(r.status), 403)
        assert_equal(_code(r), "permission_denied")
        assert_equal(_message(r), "this call is a person's; an app's token cannot make it")
    assert_equal(len(svc.authz().transport().questions), 0)


def test_register_needs_the_tokens_organization() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token(org=OTHER_ORG)), _record()))
    assert_equal(Int(r.status), 403)
    assert_equal(_code(r), "permission_denied")
    assert_equal(_message(r), "the token's organization is not the record's organization_id")
    assert_equal(len(svc.authz().transport().questions), 0)


def test_the_login_services_401_is_invalid_token() raises:
    var svc = _service(Login(401, String('{"error":"unauthenticated"}')))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    assert_equal(Int(r.status), 401)
    assert_equal(_code(r), "invalid_token")


def test_the_login_service_down_is_503() raises:
    var statuses = List[Int]()
    statuses.append(503)
    statuses.append(422)
    statuses.append(DOWN)
    for i in range(len(statuses)):
        var svc = _service(Login(statuses[i], String("")))
        var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
        assert_equal(Int(r.status), 503)
        assert_equal(_code(r), "unavailable")
        assert_equal(r.headers[String("retry-after")], "5")
        svc.authz().transport().status = 200
        svc.authz().transport().body = String(ALLOW)
        assert_false(_registered(svc))


def test_the_key_set_down_is_503() raises:
    var svc = _service(Login(200, String(ALLOW)), keys_up=False)
    var r = _refused(svc, _token())
    assert_equal(Int(r.status), 503)
    assert_equal(_code(r), "unavailable")
    assert_true(Int(r.headers[String("retry-after")]) >= 1)


def test_reads_are_asked_as_read() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _call(svc, _request(HttpMethod.get(), String("/v1/apps"), _bearer(_token())))
    _ = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger"), _bearer(_token())))
    ref questions = svc.authz().transport().questions
    assert_equal(len(questions), 2)
    var list = parse_json_bytes(List[UInt8](questions[0].as_bytes()))
    assert_equal(list.get(String("resourceType")).as_int64(), Int64(RESOURCE_TYPE_APP_LIST))
    assert_equal(
        list.get(String("resourceId")).as_string(),
        resource_id(RESOURCE_TYPE_APP_LIST, String("demo"), String("")).to_hyphenated(),
    )
    assert_equal(list.get(String("action")).as_string(), "read")
    var get = parse_json_bytes(List[UInt8](questions[1].as_bytes()))
    assert_equal(get.get(String("resourceType")).as_int64(), Int64(RESOURCE_TYPE_APP))
    assert_equal(get.get(String("action")).as_string(), "read")


def _question(svc: Service, at: Int) raises -> JsonValue:
    return parse_json_bytes(List[UInt8](svc.authz().transport().questions[at].as_bytes()))


def _update_body(base_version: Int, description: String) -> String:
    var record = _record().replace("The books.", description)
    return String('{"base_version":') + String(base_version) + ',"record":' + record + "}"


def test_every_write_asks_its_action_on_the_app() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var person = _bearer(_token())
    assert_equal(Int(_call(svc, _request(HttpMethod.post(), String("/v1/apps"), person, _record())).status), 201)
    # Register's allow is kept for its token and question, so Update asks with
    # another token: its own question reaches the login service.
    var other = _bearer(_token(iat=NOW - 1))
    var updated = _call(svc, _request(HttpMethod.put(), String("/v1/apps/ledger"), other, _update_body(1, "Two.")))
    assert_equal(Int(updated.status), 200)
    var history = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger/versions"), person))
    assert_equal(Int(history.status), 200)
    var retired = _call(svc, _request(HttpMethod.delete(), String("/v1/apps/ledger"), person))
    assert_equal(Int(retired.status), 204)
    assert_equal(len(svc.authz().transport().questions), 4)
    var ledger = resource_id(RESOURCE_TYPE_APP, String("demo"), String("ledger")).to_hyphenated()
    var actions = List[String]()
    actions.append(String("write"))
    actions.append(String("write"))
    actions.append(String("read"))
    actions.append(String("delete"))
    for i in range(4):
        var q = _question(svc, i)
        assert_equal(q.get(String("resourceType")).as_int64(), Int64(RESOURCE_TYPE_APP))
        assert_equal(q.get(String("resourceId")).as_string(), ledger)
        assert_equal(q.get(String("action")).as_string(), actions[i])


def test_a_deny_refuses_every_call_and_changes_nothing() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var person = _bearer(_token())
    _ = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), person, _record()))
    _ = _call(svc, _request(HttpMethod.put(), String("/v1/apps/ledger"), person, _update_body(1, "Two.")))
    svc.authz().transport().body = String(DENY)
    # A new token, so no allow kept for the first one answers.
    var denied = _bearer(_token(iat=NOW - 1))
    var calls = List[HttpRequest]()
    calls.append(_request(HttpMethod.put(), String("/v1/apps/ledger"), denied, _update_body(1, "Three.")))
    calls.append(_request(HttpMethod.put(), String("/v1/apps/ledger"), denied, _update_body(2, "Three.")))
    calls.append(_request(HttpMethod.delete(), String("/v1/apps/ledger"), denied))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/ledger"), denied))
    calls.append(_request(HttpMethod.get(), String("/v1/apps"), denied))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/ledger/versions"), denied))
    while len(calls) > 0:
        var r = _call(svc, calls.pop(0))
        assert_equal(Int(r.status), 403)
        assert_equal(_code(r), "permission_denied")
        assert_equal(_message(r), "no_membership")
    svc.authz().transport().body = String(ALLOW)
    var read = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger"), _bearer(_token(iat=NOW - 2))))
    assert_equal(Int(read.status), 200)
    assert_equal(_json(read).get(String("version")).as_int64(), 2)
    assert_equal(_json(read).get(String("state")).as_string(), "active")


def test_an_apps_token_can_read() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    var app = _bearer(_token(sub=LEDGER_ID, kind="service"))
    var get = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger"), app))
    assert_equal(Int(get.status), 200)
    assert_equal(_json(get).get(String("app_id")).as_string(), LEDGER_ID)
    var list = _call(svc, _request(HttpMethod.get(), String("/v1/apps"), app))
    assert_equal(Int(list.status), 200)
    assert_equal(len(svc.authz().transport().questions), 3)


def _refusal(status: Int, header: String = "", value: String = "") -> HttpResponse:
    var r = HttpResponse(status=Int32(status))
    if header.byte_length() > 0:
        r.headers[header] = value
    return r^


def test_the_middlewares_refusals_map_to_the_wire() raises:
    var bad = _from_middleware(_refusal(400))
    assert_equal(bad.code, "invalid_request")
    assert_equal(bad.message, "the Authorization header is malformed or repeated")
    var kept = _from_middleware(_refusal(503, "retry-after", "42"))
    assert_equal(kept.code, "unavailable")
    assert_equal(kept.response().headers[String("retry-after")], "42")
    assert_equal(_from_middleware(_refusal(503, "retry-after", "600")).retry_after_s, 300)
    assert_equal(_from_middleware(_refusal(503, "retry-after", "abc")).retry_after_s, 1)
    assert_equal(_from_middleware(_refusal(503, "retry-after", "")).retry_after_s, 1)
    assert_equal(_from_middleware(_refusal(503)).retry_after_s, 1)
    assert_equal(_from_middleware(_refusal(401, "www-authenticate", "Bearer")).code, "missing_token")
    assert_equal(
        _from_middleware(_refusal(401, "www-authenticate", 'Bearer error="invalid_token"')).code, "invalid_token"
    )
    assert_equal(_from_middleware(_refusal(401)).code, "invalid_token")


def test_the_store_down_is_503() raises:
    var svc = _down_service()
    var person = _bearer(_token())
    var app = _bearer(_token(sub=LEDGER_ID, kind="service"))
    var calls = List[HttpRequest]()
    calls.append(_request(HttpMethod.post(), String("/v1/apps"), person, _record()))
    calls.append(_request(HttpMethod.put(), String("/v1/apps/ledger"), person, _update_body(1, "Two.")))
    calls.append(_request(HttpMethod.delete(), String("/v1/apps/ledger"), person))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/ledger"), person))
    calls.append(_request(HttpMethod.get(), String("/v1/apps"), person))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/ledger/versions"), person))
    calls.append(_request(HttpMethod.post(), String("/v1/apps/ledger/health"), app, String('{"state":"up"}')))
    while len(calls) > 0:
        var r = _call_down(svc, calls.pop(0))
        assert_equal(Int(r.status), 503)
        assert_equal(_code(r), "unavailable")
        assert_equal(_message(r), "the registry's store failed: the database is down")
        assert_equal(r.headers[String("retry-after")], "5")


def test_a_register_body_that_is_not_utf8_is_invalid_json() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var req = _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), String("{}"))
    req.body = List[UInt8]()
    req.body.append(UInt8(0x7B))
    req.body.append(UInt8(0xFF))
    req.body.append(UInt8(0x7D))
    var r = _call(svc, req^)
    assert_equal(Int(r.status), 400)
    assert_equal(_code(r), "invalid_json")
    assert_equal(len(svc.authz().transport().questions), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

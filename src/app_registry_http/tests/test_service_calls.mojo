# =============================================================================
# test_service_calls.mojo -- the seven calls of `RegistryService` and the
#   bodies of their replies.
# =============================================================================
#
# Each test drives `RegistryService` in process over a memory store, with
# app_framework's real token verifier and permission check over a scripted
# login service that allows every call (who may call is test_service_auth's).
# The clock is fixed and tests move it by setting `svc.clock().now`.
#
#   test_register_writes_201_and_an_identical_repeat_is_200
#       the first Register is 201 with version 1, the same record again is 200
#       with the same envelope and no second version
#   test_an_envelope_reply_is_exact_json
#       Register's and Get's bodies in full: member order, changed_by,
#       changed_at in milliseconds, health, the canonical record
#   test_a_page_reply_is_exact_json
#       List's body in full with health per app and a next_cursor string, the
#       last page with next_cursor null, and History's with no health
#   test_the_same_name_with_another_record_is_409_name_taken
#   test_a_retired_name_is_409_name_retired
#   test_a_record_refusal_keeps_its_pointer_and_no_reply_holds_a_secret
#       a credential key with the private member d is secret_field_refused at
#       /auth/credential_keys/0/d, and the key never appears in a reply
#   test_register_refuses_another_environment_or_organization
#       environment_mismatch /environment_id, organization_mismatch
#       /organization_id
#   test_register_with_no_app_id_is_500_internal
#   test_update_with_the_current_base_version_is_200_version_2
#   test_update_to_the_same_record_keeps_the_version
#   test_update_from_a_stale_base_version_is_409_version_conflict
#   test_update_from_a_base_version_above_the_current_is_400
#   test_update_record_refusals_point_under_record
#       name_mismatch, environment_mismatch, organization_mismatch
#   test_update_of_a_retired_or_unknown_app_is_refused
#   test_retire_is_204_with_no_body_and_a_repeat_adds_no_version
#   test_retire_of_an_unknown_app_is_404
#   test_a_failing_issuer_still_retires_and_pass_on_retired_retries_it
#   test_a_failing_notifier_still_retires_and_pass_on_retired_retries_it
#   test_get_current_has_health_unknown_since_the_service_started
#   test_get_a_version_has_no_health_and_a_missing_one_is_404
#   test_get_of_an_unknown_app_is_404_and_a_bad_version_is_invalid_param
#   test_get_of_a_retired_app_shows_it_retired
#   test_list_is_sorted_by_name_and_hides_retired_apps
#   test_list_with_include_retired_shows_every_app
#   test_list_pages_with_a_cursor_to_a_null_next_cursor
#   test_list_refuses_bad_parameters
#   test_history_is_oldest_first_and_pages_with_a_cursor
#   test_history_of_an_unknown_app_is_404
#   test_an_app_reports_its_own_health
#   test_a_report_of_the_same_state_keeps_since
#   test_health_is_refused_for_the_wrong_caller
#   test_health_of_an_unknown_or_retired_app_is_refused
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import AppFlags, permission_check, token_verifier
from app_registry import AppKey, MemoryRegistryStore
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
    var broken: Bool

    def __init__(out self):
        self.drawn = 0
        self.broken = False

    def next_app_id(mut self) raises -> Uuid:
        if self.broken:
            raise Error("ids: entropy source unavailable")
        self.drawn += 1
        var n = String(self.drawn)
        while n.byte_length() < 12:
            n = "0" + n.copy()
        return from_hyphenated(String("019a0000-0000-7000-8000-") + n)


struct Issuer(IssuerPort, Movable):
    var disabled: Int
    var failing: Bool

    def __init__(out self):
        self.disabled = 0
        self.failing = False

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        self.disabled += 1
        if self.failing:
            raise Error("issuer: connection refused")


struct Notifier(NotificationPort, Movable):
    var resolved: Int
    var failing: Bool

    def __init__(out self):
        self.resolved = 0
        self.failing = False

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        self.resolved += 1
        if self.failing:
            raise Error("notifier: connection refused")


comptime Verifier = Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]
comptime Service = RegistryService[
    MemoryRegistryStore, Verifier, Login, LoginClock, FixedRegistryClock, Ids, Issuer, Notifier
]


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


def _record(
    name: String = "ledger",
    org: String = ORG,
    env: String = "demo",
    display: String = "Ledger",
    auth: String = "",
) -> String:
    var tail = String(',"auth":') + auth if auth.byte_length() > 0 else String("")
    return (
        String('{"name":"')
        + name
        + '","environment_id":"'
        + env
        + '","organization_id":"'
        + org
        + '","display_name":"'
        + display
        + '","description":"The books.",'
        + '"url":"https://ledger.demo.example/",'
        + '"owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://ledger.demo.example/","settings":[]'
        + tail
        + "}"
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


def _json(r: HttpResponse) raises -> JsonValue:
    return parse_json_bytes(r.body)


def _code(r: HttpResponse) raises -> String:
    return _json(r).get(String("error")).get(String("code")).as_string()


def _message(r: HttpResponse) raises -> String:
    return _json(r).get(String("error")).get(String("message")).as_string()


def _registered(mut svc: Service) raises -> Bool:
    var r = _call(svc, _request(HttpMethod.get(), String("/v1/apps/ledger"), _bearer(_token())))
    return Int(r.status) == 200


# --- helpers -----------------------------------------------------------------

comptime PRIVATE_D = "PRIVATEKEYMATERIAL"
comptime KEY_X = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
comptime KEY_Y = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
comptime APPS = "/v1/apps"
comptime LEDGER = "/v1/apps/ledger"
comptime CONTENT_TYPE_JSON = "application/json"


def _text(r: HttpResponse) raises -> String:
    return String(from_utf8=Span(r.body))


def _do(mut svc: Service, var req: HttpRequest) raises -> HttpResponse:
    """`_call`, and no reply holds a private key or a secret value."""
    var r = _call(svc, req^)
    var text = _text(r)
    assert_false(PRIVATE_D in text)
    assert_false("secret value" in text)
    return r^


def _person() raises -> String:
    return _bearer(_token())


def _app_token(app_id: String) raises -> String:
    return _bearer(_token(sub=app_id, kind="service"))


def _post(mut svc: Service, record: String) raises -> HttpResponse:
    return _do(svc, _request(HttpMethod.post(), String(APPS), _person(), record))


def _fetch(mut svc: Service, path: String, query: String = "") raises -> HttpResponse:
    return _do(svc, _request(HttpMethod.get(), path, _person(), String(""), query))


def _put(mut svc: Service, name: String, base: Int, record: String) raises -> HttpResponse:
    var body = String('{"base_version":') + String(base) + ',"record":' + record + "}"
    return _do(svc, _request(HttpMethod.put(), String(APPS) + "/" + name, _person(), body))


def _retire(mut svc: Service, name: String) raises -> HttpResponse:
    return _do(svc, _request(HttpMethod.delete(), String(APPS) + "/" + name, _person()))


def _report(mut svc: Service, bearer: String, name: String, body: String) raises -> HttpResponse:
    return _do(svc, _request(HttpMethod.post(), String(APPS) + "/" + name + "/health", bearer, body))


def _app_id(r: HttpResponse) raises -> String:
    return _json(r).get(String("app_id")).as_string()


def _register(mut svc: Service, name: String = "ledger", display: String = "Ledger") raises -> String:
    """Register an app and answer its id."""
    var r = _post(svc, _record(name=name, display=display))
    assert_equal(Int(r.status), 201)
    return _app_id(r)


def _names(r: HttpResponse, member: String) raises -> List[String]:
    var items = _json(r).get(member)
    var out = List[String]()
    for i in range(items.array_len()):
        out.append(items.element_at(i).get(String("record")).get(String("name")).as_string())
    return out^


def _error_is(r: HttpResponse, status: Int, code: String, field: String = "", param: String = "") raises:
    assert_equal(Int(r.status), status)
    assert_equal(_code(r), code)
    var err = _json(r).get(String("error"))
    if field.byte_length() > 0:
        assert_equal(err.get(String("field")).as_string(), field)
    else:
        assert_false(err.has(String("field")))
    if param.byte_length() > 0:
        assert_equal(err.get(String("param")).as_string(), param)
    else:
        assert_false(err.has(String("param")))


def _next_cursor(r: HttpResponse) raises -> Optional[String]:
    var c = _json(r).get(String("next_cursor"))
    if c.is_null():
        return Optional[String]()
    return Optional[String](c.as_string())


# --- Register ----------------------------------------------------------------


def test_register_writes_201_and_an_identical_repeat_is_200() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var first = _post(svc, _record())
    assert_equal(Int(first.status), 201)
    assert_equal(first.headers[String("content-type")], CONTENT_TYPE_JSON)
    assert_equal(first.headers[String("cache-control")], "no-store")
    assert_equal(first.headers[String("content-length")], String(len(first.body)))
    var again = _post(svc, _record())
    assert_equal(Int(again.status), 200)
    assert_equal(_text(again), _text(first))
    assert_equal(_json(again).get(String("version")).as_int64(), 1)
    var history = _fetch(svc, String(LEDGER) + "/versions")
    assert_equal(_json(history).get(String("versions")).array_len(), 1)


def test_an_envelope_reply_is_exact_json() raises:
    var svc = _service(Login(200, String(ALLOW)))
    svc.clock().now = NOW_US + 1_234_567
    var r = _post(svc, _record())
    var record = String(
        '{"name":"ledger","environment_id":"demo","organization_id":"'
        + ORG
        + '","display_name":"Ledger","description":"The books.","url":"https://ledger.demo.example/",'
        + '"owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://ledger.demo.example/","settings":[]}'
    )
    var head = String(
        '{"environment_id":"demo","app_id":"' + LEDGER_ID + '","version":1,"state":"active",'
        + '"changed_by":{"person":"' + PERSON + '"},"changed_at":"2027-01-15T08:00:01.234Z"'
    )
    assert_equal(_text(r), head + ',"record":' + record + "}")
    svc.clock().now = NOW_US + 5_000_000
    var got = _fetch(svc, String(LEDGER))
    assert_equal(
        _text(got),
        head
        + ',"health":{"state":"unknown","since":"2027-01-15T08:00:00.000Z"},"record":'
        + record
        + "}",
    )


def test_a_page_reply_is_exact_json() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var first = _post(svc, _record())
    var one = _fetch(svc, String(APPS))
    var text = _text(one)
    var opening = String('{"environment_id":"demo","apps":[{')
    assert_true(text.startswith(opening))
    assert_true(text.endswith('}],"next_cursor":null}'))
    assert_true(
        ',"health":{"state":"unknown","since":"2027-01-15T08:00:00.000Z"},"record":' in text
    )
    var items = _json(one).get(String("apps"))
    assert_equal(items.array_len(), 1)
    assert_equal(items.element_at(0).get(String("app_id")).as_string(), LEDGER_ID)
    assert_equal(items.element_at(0).get(String("version")).as_int64(), 1)
    assert_equal(items.element_at(0).get(String("state")).as_string(), "active")
    assert_equal(items.element_at(0).get(String("changed_by")).get(String("person")).as_string(), PERSON)
    assert_equal(
        items.element_at(0).get(String("changed_at")).as_string(), "2027-01-15T08:00:00.000Z"
    )
    assert_equal(_json(one).get(String("environment_id")).as_string(), "demo")


def test_the_same_name_with_another_record_is_409_name_taken() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    var r = _post(svc, _record(display="Another"))
    _error_is(r, 409, "name_taken")
    assert_equal(_message(r), "the name belongs to an app with another record")


def test_a_retired_name_is_409_name_retired() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    assert_equal(Int(_retire(svc, String("ledger")).status), 204)
    var r = _post(svc, _record())
    _error_is(r, 409, "name_retired")
    assert_equal(_message(r), "the name belongs to a retired app")


def test_a_record_refusal_keeps_its_pointer_and_no_reply_holds_a_secret() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var auth = (
        String('{"credential_keys":[{"kty":"EC","crv":"P-256","x":"')
        + KEY_X
        + '","y":"'
        + KEY_Y
        + '","d":"'
        + PRIVATE_D
        + '"}]}'
    )
    var r = _post(svc, _record(auth=auth))
    _error_is(r, 400, "secret_field_refused", field="/auth/credential_keys/0/d")
    assert_false(_registered(svc))
    var clean = _post(svc, _record(auth=String('{"credential_keys":[{"kty":"EC","crv":"P-256","x":"') + KEY_X + '","y":"' + KEY_Y + '"}]}'))
    assert_equal(Int(clean.status), 201)
    var got = _fetch(svc, String(LEDGER))
    assert_false(String('"d":') in _text(got))


def test_register_refuses_another_environment_or_organization() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var env = _post(svc, _record(env="staging"))
    _error_is(env, 400, "environment_mismatch", field="/environment_id")
    assert_equal(_message(env), "the record's environment_id is not this registry's")
    var org = _post(svc, _record(org=OTHER_ORG))
    _error_is(org, 400, "organization_mismatch", field="/organization_id")
    assert_equal(_message(org), "the record's organization_id is not this registry's organization")
    assert_false(_registered(svc))


def test_register_with_no_app_id_is_500_internal() raises:
    var svc = _service(Login(200, String(ALLOW)))
    svc._ids.broken = True
    var r = _post(svc, _record())
    _error_is(r, 500, "internal")
    assert_equal(_message(r), "no app id could be drawn")
    svc._ids.broken = False
    assert_false(_registered(svc))
    assert_equal(Int(_post(svc, _record()).status), 201)


# --- Update ------------------------------------------------------------------


def test_update_with_the_current_base_version_is_200_version_2() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    svc.clock().now = NOW_US + 90_000_000
    var r = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    assert_equal(Int(r.status), 200)
    var body = _json(r)
    assert_equal(body.get(String("version")).as_int64(), 2)
    assert_equal(body.get(String("app_id")).as_string(), LEDGER_ID)
    assert_equal(body.get(String("state")).as_string(), "active")
    assert_equal(body.get(String("changed_at")).as_string(), "2027-01-15T08:01:30.000Z")
    assert_equal(body.get(String("record")).get(String("display_name")).as_string(), "Ledger 2")
    assert_false(body.has(String("health")))


def test_update_to_the_same_record_keeps_the_version() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    var r = _put(svc, String("ledger"), 1, _record())
    assert_equal(Int(r.status), 200)
    assert_equal(_json(r).get(String("version")).as_int64(), 1)
    _ = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    var same = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    assert_equal(Int(same.status), 200)
    assert_equal(_json(same).get(String("version")).as_int64(), 2)


def test_update_from_a_stale_base_version_is_409_version_conflict() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    _ = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    var r = _put(svc, String("ledger"), 1, _record(display="Ledger 3"))
    _error_is(r, 409, "version_conflict")
    assert_equal(_json(r).get(String("error")).get(String("current_version")).as_int64(), 2)


def test_update_from_a_base_version_above_the_current_is_400() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    var r = _put(svc, String("ledger"), 2, _record(display="Ledger 2"))
    _error_is(r, 400, "invalid_value", field="/base_version")
    assert_equal(_message(r), "base_version is above the current version")


def test_update_record_refusals_point_under_record() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    var name = _put(svc, String("ledger"), 1, _record(name="other"))
    _error_is(name, 400, "name_mismatch", field="/record/name")
    assert_equal(_message(name), "the record's name is not the path's")
    var env = _put(svc, String("ledger"), 1, _record(env="staging"))
    _error_is(env, 400, "environment_mismatch", field="/record/environment_id")
    var org = _put(svc, String("ledger"), 1, _record(org=OTHER_ORG))
    _error_is(org, 400, "organization_mismatch", field="/record/organization_id")
    var secret = _put(
        svc,
        String("ledger"),
        1,
        _record(auth=String('{"credential_keys":[{"kty":"EC","crv":"P-256","x":"') + KEY_X + '","y":"' + KEY_Y + '","d":"' + PRIVATE_D + '"}]}'),
    )
    _error_is(secret, 400, "secret_field_refused", field="/record/auth/credential_keys/0/d")


def test_update_of_a_retired_or_unknown_app_is_refused() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var unknown = _put(svc, String("ghost"), 1, _record(name="ghost"))
    _error_is(unknown, 404, "app_not_found")
    _ = _register(svc)
    _ = _retire(svc, String("ledger"))
    var retired = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    _error_is(retired, 409, "app_retired")
    assert_equal(_message(retired), "the app is retired")


# --- Retire ------------------------------------------------------------------


def test_retire_is_204_with_no_body_and_a_repeat_adds_no_version() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    var r = _retire(svc, String("ledger"))
    assert_equal(Int(r.status), 204)
    assert_equal(len(r.body), 0)
    assert_equal(r.headers[String("cache-control")], "no-store")
    assert_equal(svc.issuer().disabled, 1)
    assert_equal(svc.notifier().resolved, 1)
    var again = _retire(svc, String("ledger"))
    assert_equal(Int(again.status), 204)
    assert_equal(len(again.body), 0)
    assert_equal(svc.issuer().disabled, 1)
    assert_equal(svc.notifier().resolved, 1)
    var history = _fetch(svc, String(LEDGER) + "/versions")
    assert_equal(_json(history).get(String("versions")).array_len(), 2)


def test_retire_of_an_unknown_app_is_404() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _error_is(_retire(svc, String("ghost")), 404, "app_not_found")
    assert_equal(svc.issuer().disabled, 0)


def test_a_failing_issuer_still_retires_and_pass_on_retired_retries_it() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    svc.issuer().failing = True
    var r = _retire(svc, String("ledger"))
    assert_equal(Int(r.status), 204)
    assert_equal(svc.issuer().disabled, 1)
    assert_equal(svc.notifier().resolved, 0)
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    assert_equal(svc.pass_on_retired[Rt](reactor), 1)
    assert_equal(svc.issuer().disabled, 2)
    svc.issuer().failing = False
    assert_equal(svc.pass_on_retired[Rt](reactor), 0)
    assert_equal(svc.issuer().disabled, 3)
    assert_equal(svc.notifier().resolved, 1)
    assert_equal(svc.pass_on_retired[Rt](reactor), 0)
    assert_equal(svc.issuer().disabled, 3)


def test_a_failing_notifier_still_retires_and_pass_on_retired_retries_it() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    svc.notifier().failing = True
    assert_equal(Int(_retire(svc, String("ledger")).status), 204)
    assert_equal(svc.issuer().disabled, 1)
    assert_equal(svc.notifier().resolved, 1)
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    assert_equal(svc.pass_on_retired[Rt](reactor), 1)
    svc.notifier().failing = False
    assert_equal(svc.pass_on_retired[Rt](reactor), 0)
    assert_equal(svc.issuer().disabled, 3)
    assert_equal(svc.notifier().resolved, 3)


# --- Get ---------------------------------------------------------------------


def test_get_current_has_health_unknown_since_the_service_started() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    svc.clock().now = NOW_US + 3_600_000_000
    var r = _fetch(svc, String(LEDGER))
    assert_equal(Int(r.status), 200)
    var health = _json(r).get(String("health"))
    assert_equal(health.get(String("state")).as_string(), "unknown")
    assert_equal(health.get(String("since")).as_string(), "2027-01-15T08:00:00.000Z")


def test_get_a_version_has_no_health_and_a_missing_one_is_404() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    _ = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    var v1 = _fetch(svc, String(LEDGER), String("version=1"))
    assert_equal(Int(v1.status), 200)
    var body = _json(v1)
    assert_equal(body.get(String("version")).as_int64(), 1)
    assert_equal(body.get(String("record")).get(String("display_name")).as_string(), "Ledger")
    assert_false(body.has(String("health")))
    var v2 = _fetch(svc, String(LEDGER), String("version=2"))
    assert_equal(_json(v2).get(String("record")).get(String("display_name")).as_string(), "Ledger 2")
    var missing = _fetch(svc, String(LEDGER), String("version=3"))
    _error_is(missing, 404, "version_not_found", param="version")


def test_get_of_an_unknown_app_is_404_and_a_bad_version_is_invalid_param() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _error_is(_fetch(svc, String("/v1/apps/ghost")), 404, "app_not_found")
    _ = _register(svc)
    var bad = List[String]()
    bad.append(String("version=0"))
    bad.append(String("version=abc"))
    bad.append(String("version=01"))
    for i in range(len(bad)):
        var r = _fetch(svc, String(LEDGER), bad[i])
        _error_is(r, 400, "invalid_param", param="version")
        assert_equal(_message(r), "version must be an integer of at least 1")
    var empty = _fetch(svc, String(LEDGER), String("version="))
    _error_is(empty, 400, "invalid_param", param="version")


def test_get_of_a_retired_app_shows_it_retired() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    svc.clock().now = NOW_US + 2_000_000
    _ = _retire(svc, String("ledger"))
    var r = _fetch(svc, String(LEDGER))
    assert_equal(Int(r.status), 200)
    var body = _json(r)
    assert_equal(body.get(String("state")).as_string(), "retired")
    assert_equal(body.get(String("version")).as_int64(), 2)
    assert_equal(body.get(String("changed_at")).as_string(), "2027-01-15T08:00:02.000Z")


# --- List --------------------------------------------------------------------


def _three(mut svc: Service) raises:
    _ = _register(svc, String("charlie"))
    _ = _register(svc, String("alpha"))
    _ = _register(svc, String("bravo"))
    _ = _retire(svc, String("bravo"))


def test_list_is_sorted_by_name_and_hides_retired_apps() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _three(svc)
    var r = _fetch(svc, String(APPS))
    assert_equal(Int(r.status), 200)
    var names = _names(r, String("apps"))
    assert_equal(len(names), 2)
    assert_equal(names[0], "alpha")
    assert_equal(names[1], "charlie")
    assert_true(_next_cursor(r) is None)
    var explicit = _fetch(svc, String(APPS), String("include_retired=false"))
    assert_equal(_text(explicit), _text(r))
    var empty = _service(Login(200, String(ALLOW)))
    var none = _fetch(empty, String(APPS))
    assert_equal(_text(none), String('{"environment_id":"demo","apps":[],"next_cursor":null}'))


def test_list_with_include_retired_shows_every_app() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _three(svc)
    var r = _fetch(svc, String(APPS), String("include_retired=true"))
    var names = _names(r, String("apps"))
    assert_equal(len(names), 3)
    assert_equal(names[0], "alpha")
    assert_equal(names[1], "bravo")
    assert_equal(names[2], "charlie")
    var items = _json(r).get(String("apps"))
    assert_equal(items.element_at(0).get(String("state")).as_string(), "active")
    assert_equal(items.element_at(1).get(String("state")).as_string(), "retired")


def test_list_pages_with_a_cursor_to_a_null_next_cursor() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _three(svc)
    var alpha = _fetch(svc, String("/v1/apps/alpha"))
    var alpha_id = _app_id(alpha)
    svc.clock().now = NOW_US + 100_000_000
    assert_equal(
        Int(_report(svc, _app_token(alpha_id), String("alpha"), String('{"state":"degraded"}')).status), 204
    )
    var seen = List[String]()
    var query = String("include_retired=true&limit=1")
    var pages = 0
    while True:
        var r = _fetch(svc, String(APPS), query)
        assert_equal(Int(r.status), 200)
        var names = _names(r, String("apps"))
        assert_equal(len(names), 1)
        seen.append(names[0])
        if pages == 0:
            var health = _json(r).get(String("apps")).element_at(0).get(String("health"))
            assert_equal(health.get(String("state")).as_string(), "degraded")
            assert_equal(health.get(String("since")).as_string(), "2027-01-15T08:01:40.000Z")
        else:
            var other = _json(r).get(String("apps")).element_at(0).get(String("health"))
            assert_equal(other.get(String("state")).as_string(), "unknown")
        pages += 1
        var next = _next_cursor(r)
        if not next:
            break
        query = String("include_retired=true&limit=1&cursor=") + next.value()
    assert_equal(pages, 3)
    assert_equal(seen[0], "alpha")
    assert_equal(seen[1], "bravo")
    assert_equal(seen[2], "charlie")
    var active = _fetch(svc, String(APPS), String("limit=1"))
    var next_active = _next_cursor(active)
    assert_true(Bool(next_active))
    var last = _fetch(svc, String(APPS), String("limit=1&cursor=") + next_active.value())
    assert_equal(_names(last, String("apps"))[0], "charlie")
    assert_true(_next_cursor(last) is None)
    var exact = _fetch(svc, String(APPS), String("limit=2"))
    assert_equal(len(_names(exact, String("apps"))), 2)
    assert_true(_next_cursor(exact) is None)
    # A cursor of the active list is not good for the full list.
    var wrong = _fetch(svc, String(APPS), String("include_retired=true&cursor=") + next_active.value())
    _error_is(wrong, 400, "invalid_cursor", param="cursor")


def test_list_refuses_bad_parameters() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var flag = _fetch(svc, String(APPS), String("include_retired=maybe"))
    _error_is(flag, 400, "invalid_param", param="include_retired")
    assert_equal(_message(flag), "include_retired must be true or false")
    var limits = List[String]()
    limits.append(String("limit=0"))
    limits.append(String("limit=201"))
    limits.append(String("limit=-1"))
    limits.append(String("limit=x"))
    limits.append(String("limit=1234567890123456789"))
    for i in range(len(limits)):
        var r = _fetch(svc, String(APPS), limits[i])
        _error_is(r, 400, "invalid_param", param="limit")
        assert_equal(_message(r), "limit must be 1 to 200")
    _error_is(_fetch(svc, String(APPS), String("limit=")), 400, "invalid_param", param="limit")
    assert_equal(Int(_fetch(svc, String(APPS), String("limit=1")).status), 200)
    assert_equal(Int(_fetch(svc, String(APPS), String("limit=200")).status), 200)
    _error_is(_fetch(svc, String(APPS), String("cursor=garbage")), 400, "invalid_cursor", param="cursor")
    _error_is(_fetch(svc, String(APPS), String("color=red")), 400, "invalid_param", param="color")


# --- History -----------------------------------------------------------------


def test_history_is_oldest_first_and_pages_with_a_cursor() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _ = _register(svc)
    _ = _put(svc, String("ledger"), 1, _record(display="Ledger 2"))
    svc.clock().now = NOW_US + 60_000_000
    _ = _retire(svc, String("ledger"))
    var all = _fetch(svc, String(LEDGER) + "/versions")
    assert_equal(Int(all.status), 200)
    var items = _json(all).get(String("versions"))
    assert_equal(items.array_len(), 3)
    for i in range(3):
        assert_equal(items.element_at(i).get(String("version")).as_int64(), Int64(i + 1))
        assert_false(items.element_at(i).has(String("health")))
    assert_equal(items.element_at(1).get(String("record")).get(String("display_name")).as_string(), "Ledger 2")
    assert_equal(items.element_at(2).get(String("state")).as_string(), "retired")
    assert_equal(items.element_at(2).get(String("changed_at")).as_string(), "2027-01-15T08:01:00.000Z")
    assert_true(_next_cursor(all) is None)
    var first = _fetch(svc, String(LEDGER) + "/versions", String("limit=2"))
    assert_equal(_json(first).get(String("versions")).array_len(), 2)
    var cursor = _next_cursor(first)
    assert_true(Bool(cursor))
    var second = _fetch(svc, String(LEDGER) + "/versions", String("limit=2&cursor=") + cursor.value())
    var rest = _json(second).get(String("versions"))
    assert_equal(rest.array_len(), 1)
    assert_equal(rest.element_at(0).get(String("version")).as_int64(), 3)
    assert_true(_next_cursor(second) is None)
    assert_equal(_json(second).get(String("environment_id")).as_string(), "demo")
    var bad = _fetch(svc, String(LEDGER) + "/versions", String("limit=0"))
    _error_is(bad, 400, "invalid_param", param="limit")
    _ = _register(svc, String("other"))
    var foreign = _fetch(svc, String("/v1/apps/other/versions"), String("cursor=") + cursor.value())
    _error_is(foreign, 400, "invalid_cursor", param="cursor")


def test_history_of_an_unknown_app_is_404() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _error_is(_fetch(svc, String("/v1/apps/ghost/versions")), 404, "app_not_found")


# --- Report health -----------------------------------------------------------


def test_an_app_reports_its_own_health() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var id = _register(svc)
    var asked = len(svc.authz().transport().questions)
    svc.clock().now = NOW_US + 100_000_000
    var r = _report(svc, _app_token(id), String("ledger"), String('{"state":"up"}'))
    assert_equal(Int(r.status), 204)
    assert_equal(len(r.body), 0)
    assert_equal(len(svc.authz().transport().questions), asked)
    var health = _json(_fetch(svc, String(LEDGER))).get(String("health"))
    assert_equal(health.get(String("state")).as_string(), "up")
    assert_equal(health.get(String("since")).as_string(), "2027-01-15T08:01:40.000Z")
    svc.clock().now = NOW_US + 200_123_999
    var detail = _report(
        svc, _app_token(id), String("ledger"), String('{"state":"down","detail":"the database is unreachable"}')
    )
    assert_equal(Int(detail.status), 204)
    var down = _json(_fetch(svc, String(LEDGER))).get(String("health"))
    assert_equal(down.get(String("state")).as_string(), "down")
    assert_equal(down.get(String("since")).as_string(), "2027-01-15T08:03:20.123Z")
    var versions = _fetch(svc, String(LEDGER) + "/versions")
    assert_equal(_json(versions).get(String("versions")).array_len(), 1)


def test_a_report_of_the_same_state_keeps_since() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var id = _register(svc)
    svc.clock().now = NOW_US + 10_000_000
    _ = _report(svc, _app_token(id), String("ledger"), String('{"state":"degraded"}'))
    svc.clock().now = NOW_US + 20_000_000
    var again = _report(svc, _app_token(id), String("ledger"), String('{"state":"degraded","detail":"slow"}'))
    assert_equal(Int(again.status), 204)
    var health = _json(_fetch(svc, String(LEDGER))).get(String("health"))
    assert_equal(health.get(String("state")).as_string(), "degraded")
    assert_equal(health.get(String("since")).as_string(), "2027-01-15T08:00:10.000Z")
    _ = _report(svc, _app_token(id), String("ledger"), String('{"state":"up"}'))
    var up = _json(_fetch(svc, String(LEDGER))).get(String("health"))
    assert_equal(up.get(String("since")).as_string(), "2027-01-15T08:00:20.000Z")


def test_health_is_refused_for_the_wrong_caller() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var id = _register(svc)
    var other = _register(svc, String("other"))
    var body = String('{"state":"up"}')
    var person = _report(svc, _person(), String("ledger"), body)
    _error_is(person, 403, "wrong_app")
    assert_equal(_message(person), "an app reports only its own health, with its own service token")
    var someone_else = _report(svc, _app_token(other), String("ledger"), body)
    _error_is(someone_else, 403, "wrong_app")
    # The caller is judged before the body.
    var unchecked = _report(svc, _person(), String("ledger"), String("not json"))
    _error_is(unchecked, 403, "wrong_app")
    var health = _json(_fetch(svc, String(LEDGER))).get(String("health"))
    assert_equal(health.get(String("state")).as_string(), "unknown")
    assert_equal(Int(_report(svc, _app_token(id), String("ledger"), body).status), 204)


def test_health_of_an_unknown_or_retired_app_is_refused() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var id = _register(svc)
    var body = String('{"state":"up"}')
    var unknown = _report(svc, _app_token(id), String("ghost"), body)
    _error_is(unknown, 404, "app_not_found")
    _ = _retire(svc, String("ledger"))
    var retired = _report(svc, _app_token(id), String("ledger"), body)
    _error_is(retired, 409, "app_retired")
    assert_equal(_message(retired), "the app is retired")
    var bad = _report(svc, _app_token(id), String("ledger"), String('{"state":"sideways"}'))
    _error_is(bad, 400, "invalid_value", field="/state")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

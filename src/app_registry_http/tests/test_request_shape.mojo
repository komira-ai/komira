# =============================================================================
# test_request_shape.mojo -- the shape of a request: its route, the name in
#   its path, its query, its content type and size, the page cursor, the error
#   replies, the resource ids, the command-line settings and the sources.
# =============================================================================
#
# The unit tests call request.mojo, cursor.mojo, wire_error.mojo, config.mojo,
# flags.mojo and sources.mojo directly; the service tests drive
# `RegistryService` in process over a memory store, as test_service_auth.mojo
# does.
#
#   test_match_call_names_every_route: each method and path of the route table is its call
#   test_match_call_refuses_paths_that_are_no_route: /v1, /v2/apps, a trailing slash,
#       extra or other segments and an empty name are route_not_found
#   test_the_service_answers_405_and_404_before_any_token: a method a path does not
#       take (HEAD and OPTIONS included) is 405 with its sorted Allow, an unknown
#       path is 404, a taken method reaches the token check
#   test_is_app_name_holds_the_grammar_and_lengths: 2 and 40 characters pass, 1 and 41,
#       uppercase, a leading digit, double or trailing hyphens do not
#   test_a_bad_name_is_app_not_found_after_the_token: 404 after the token, before the query
#   test_parse_query_reads_each_parameter_once
#   test_parse_query_refuses_what_is_not_a_parameter: unknown, repeated, empty, bare and
#       nameless parameters, naming the one at fault
#   test_a_parameter_on_a_write_call_is_invalid_param: POST, PUT, DELETE, Report health,
#       and a parameter another GET takes
#   test_include_retired_is_true_or_false
#   test_limit_is_one_to_two_hundred: 0, 201, 01, abc are refused; 1 and 200 are not
#   test_version_is_a_positive_integer
#   test_a_cursor_round_trips
#   test_cursor_text_that_does_not_decode_is_refused: not base64url, not UTF-8, wrong
#       field count or version tag
#   test_a_cursor_belongs_to_its_call_and_filter
#   test_a_cursor_is_good_for_24_hours: 86400 s old passes, one more and a future issue do not
#   test_a_cursor_after_is_a_name_or_a_version
#   test_list_and_history_pages_follow_their_cursors: a served next_cursor pages on; another
#       call, filter or app refuses it
#   test_a_forged_cursor_is_refused_through_the_service
#   test_is_json_content_type_takes_the_json_forms
#   test_check_body_shape_checks_type_before_size
#   test_a_body_needs_a_json_content_type: missing, text/plain and charset=latin1 are 415,
#       a mixed-case type with spaces and charset=UTF-8 is accepted
#   test_a_record_body_may_be_262144_bytes: 262144 passes the size check, 262145 is 413
#   test_another_call_body_may_be_65536_bytes: 65536 passes, 65537 is 413
#   test_wire_error_response_is_the_json_envelope: the exact body, with and without
#       field and param
#   test_a_401_and_a_405_carry_their_headers: WWW-Authenticate and Allow
#   test_a_503_carries_retry_after_between_1_and_300
#   test_a_version_conflict_carries_current_version
#   test_a_record_error_carries_its_field_under_the_prefix
#   test_wire_error_message_is_escaped_and_writes_status_code_message
#   test_status_of_maps_every_code
#   test_resource_id_is_a_stable_version_8_uuid
#   test_resource_id_differs_by_type_environment_and_name
#   test_registry_settings_declare_two_required_strings
#   test_registry_config_reads_a_good_line
#   test_a_bad_environment_id_names_the_flag
#   test_a_bad_organization_id_names_the_flag
#   test_a_line_without_app_id_names_the_flag
#   test_a_line_without_a_required_setting_is_refused: parse refusal, exit status 2
#   test_the_clocks_read_the_wall_clock_and_a_fixed_value
#   test_uuid_v7_app_ids_are_distinct
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import AppFlags, permission_check, token_verifier
from app_record import RecordError
from app_registry import AppKey, MemoryRegistryStore, RegistryError
from app_registry_http import FixedRegistryClock, RESOURCE_TYPE_APP, RESOURCE_TYPE_APP_LIST, RegistryService
from app_registry_http import registry_config, registry_settings, resource_id
from app_registry_http.flags import is_environment_id
from app_registry_http.cursor import CURSOR_LIFETIME_S, CURSOR_LIST, CURSOR_VERSIONS, FILTER_RETIRED
from app_registry_http.cursor import decode_cursor, encode_cursor
from app_registry_http.request import CALL_GET, CALL_HISTORY, CALL_LIST, CALL_REGISTER, CALL_REPORT_HEALTH
from app_registry_http.request import CALL_RETIRE, CALL_UPDATE, check_body_shape, check_name, is_app_name
from app_registry_http.request import is_json_content_type, match_call, parse_query
from app_registry_http.sources import AppIdSource, SystemRegistryClock, UuidV7AppIds
from app_registry_http.wire_error import WireError, status_of
from app_registry import IssuerPort, NotificationPort
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from authz_live import AuthzCheckCall, AuthzCheckReply, AuthzCheckTransport, AuthzClock
from db import Uuid, from_hyphenated
from encoding import base64_url_encode_nopad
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
comptime PERSON = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime LEDGER_ID = "019a0000-0000-7000-8000-000000000001"
comptime LOGIN_KEY = 0x40
comptime REGISTRY_KEY = 0x41
comptime KID = "k1"
comptime ALLOW = '{"allow":true}'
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

comptime BAD_CURSOR = "the cursor is expired or was not issued by this call with these filters"
comptime NOW_S: Int64 = 1_000_000


def _text(r: HttpResponse) raises -> String:
    return String(from_utf8=Span(r.body))


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _padded(n: Int) -> List[UInt8]:
    """A JSON object of exactly `n` bytes."""
    var out = List[UInt8](String('{"x":"').as_bytes())
    for _ in range(n - 8):
        out.append(UInt8(ord("a")))
    out.extend(Span(String('"}').as_bytes()))
    return out^


def _typed(method: HttpMethod, path: String, auth: String, var body: List[UInt8], content_type: String) -> HttpRequest:
    var r = HttpRequest(method, path)
    if auth.byte_length() > 0:
        r.headers[String("authorization")] = auth
    if content_type.byte_length() > 0:
        r.headers[String("content-type")] = content_type
    r.body = body^
    return r^


def _get(mut svc: Service, path: String, query: String = "") raises -> HttpResponse:
    return _call(svc, _request(HttpMethod.get(), path, _bearer(_token()), String(""), query))


def _register(mut svc: Service, name: String) raises -> Int:
    return Int(_call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record(name))).status)


def _seeded() raises -> Service:
    """A service holding `ledger` (versions 1 and 2) and `books`."""
    var svc = _service(Login(200, String(ALLOW)))
    assert_equal(_register(svc, String("ledger")), 201)
    assert_equal(_register(svc, String("books")), 201)
    var update = String('{"base_version":1,"record":') + _record().replace("Ledger", "Ledger Two") + "}"
    var r = _call(svc, _request(HttpMethod.put(), String("/v1/apps/ledger"), _bearer(_token()), update))
    assert_equal(Int(r.status), 200)
    return svc^


def _is(r: HttpResponse, status: Int, code: String, message: String = "") raises:
    assert_equal(Int(r.status), status)
    assert_equal(_code(r), code)
    if message.byte_length() > 0:
        assert_equal(_message(r), message)


def _bad_param(r: HttpResponse, param: String, message: String) raises:
    _is(r, 400, "invalid_param", message)
    assert_equal(_json(r).get(String("error")).get(String("param")).as_string(), param)


def _bad_cursor(r: HttpResponse) raises:
    _is(r, 400, "invalid_cursor", BAD_CURSOR)
    assert_equal(_json(r).get(String("error")).get(String("param")).as_string(), "cursor")


def _all_methods() -> List[HttpMethod]:
    return [HttpMethod.get(), HttpMethod.post(), HttpMethod.put(), HttpMethod.delete(), HttpMethod.head(), HttpMethod.options(), HttpMethod.patch()]


def _route_error(method: HttpMethod, path: String) raises -> WireError:
    try:
        _ = match_call(method, path)
    except e:
        return e^
    raise Error("expected the route to be refused")


def _name_error(name: String) raises -> WireError:
    try:
        check_name(name)
    except e:
        return e^
    raise Error("expected the name to be refused")


def _shape_error(req: HttpRequest, max_bytes: Int) raises -> WireError:
    try:
        check_body_shape(req, max_bytes)
    except e:
        return e^
    raise Error("expected the body to be refused")


def _query_error(query: String, *allowed: StaticString) raises -> WireError:
    var names = List[String]()
    for n in allowed:
        names.append(String(n))
    try:
        _ = parse_query(query, names)
    except e:
        return e^
    raise Error("expected the query to be refused")


def _cursor_error(cursor: String, call: StaticString, filter: String, now_s: Int64) raises -> WireError:
    try:
        _ = decode_cursor(cursor, call, filter, now_s)
    except e:
        return e^
    raise Error("expected the cursor to be refused")


def _forge(text: String) -> String:
    return base64_url_encode_nopad(text.as_bytes())


def _refused(cursor: String, call: StaticString, filter: String, now_s: Int64 = NOW_S) raises:
    var e = _cursor_error(cursor, call, filter, now_s)
    assert_equal(e.code, "invalid_cursor")
    assert_equal(e.param, "cursor")
    assert_equal(e.message, BAD_CURSOR)
    assert_equal(e.status(), 400)


def _check_served(mut svc: Service, path: String, allowed: String, allow: String) raises:
    """Every method: those in `allowed` reach the token check, the rest are 405."""
    var all = _all_methods()
    var names = String("GET POST PUT DELETE HEAD OPTIONS PATCH").split(" ")
    for i in range(len(all)):
        var r = _call(svc, _request(all[i], path))
        if String(names[i]) in allowed:
            _is(r, 401, "missing_token")
        else:
            _is(r, 405, "method_not_allowed", "the path does not take this method")
            assert_equal(r.headers[String("allow")], allow)
            assert_equal(_call(svc, _request(all[i], path + "x/y/z")).status, 404)


def test_match_call_names_every_route() raises:
    var cases = [
        (HttpMethod.get(), "/v1/apps", CALL_LIST, ""),
        (HttpMethod.post(), "/v1/apps", CALL_REGISTER, ""),
        (HttpMethod.get(), "/v1/apps/ledger", CALL_GET, "ledger"),
        (HttpMethod.put(), "/v1/apps/ledger", CALL_UPDATE, "ledger"),
        (HttpMethod.delete(), "/v1/apps/ledger", CALL_RETIRE, "ledger"),
        (HttpMethod.get(), "/v1/apps/ledger/versions", CALL_HISTORY, "ledger"),
        (HttpMethod.post(), "/v1/apps/Any_Name/health", CALL_REPORT_HEALTH, "Any_Name"),
    ]
    for c in cases:
        var call = match_call(c[0], String(c[1]))
        assert_equal(call.call, c[2])
        assert_equal(call.name, c[3])


def test_match_call_refuses_paths_that_are_no_route() raises:
    for path in [
        "", "/", "/v1", "/v1/", "/v2/apps", "/V1/apps", "/v1/Apps", "apps/v1/x", "/v1/app", "/v1/apps/",
        "/v1/apps/x/y/z", "/v1/apps/x/other", "/v1/apps//versions", "/v1/apps/x/versions/", "/v1/apps/x/Health",
    ]:
        var e = _route_error(HttpMethod.get(), String(path))
        assert_equal(e.status(), 404)
        assert_equal(e.code, "route_not_found")
        assert_equal(e.message, "no such path")


def test_the_service_answers_405_and_404_before_any_token() raises:
    var svc = _service(Login(200, String(ALLOW)))
    _check_served(svc, String("/v1/apps"), String("GET POST"), String("GET, POST"))
    _check_served(svc, String("/v1/apps/ledger"), String("GET PUT DELETE"), String("DELETE, GET, PUT"))
    _check_served(svc, String("/v1/apps/ledger/versions"), String("GET"), String("GET"))
    _check_served(svc, String("/v1/apps/ledger/health"), String("POST"), String("POST"))
    for path in ["/v1", "/v2/apps", "/v1/apps/", "/v1/apps/x/other", "/v1/apps//versions"]:
        var r = _call(svc, _request(HttpMethod.get(), String(path)))
        _is(r, 404, "route_not_found", "no such path")
        assert_false(String("allow") in r.headers)


def test_is_app_name_holds_the_grammar_and_lengths() raises:
    for ok in ["ab", "a1", "my-app-2", _repeat(String("a"), 40)]:
        assert_true(is_app_name(String(ok)))
    for bad in ["a", "", _repeat(String("a"), 41), "Ledger", "lEdger", "9ab", "-ab", "a--b", "ab-", "a_b", "a.b"]:
        assert_false(is_app_name(String(bad)))
    check_name(String("ledger"))
    var e = _name_error(String("Ledger"))
    assert_equal(e.code, "app_not_found")
    assert_equal(e.status(), 404)
    assert_equal(e.message, "no app has this name")


def test_a_bad_name_is_app_not_found_after_the_token() raises:
    var svc = _seeded()
    for name in ["Ledger", "lEdger", "9ab", "a--b", "ab-", "-ab", "a", "a_b", _repeat(String("a"), 41)]:
        _is(_get(svc, String("/v1/apps/") + String(name)), 404, "app_not_found", "no app has this name")
    # The name is checked before the query, and on every call that has one.
    _is(_get(svc, String("/v1/apps/Ledger"), String("limit=0")), 404, "app_not_found")
    var calls = List[HttpRequest]()
    calls.append(_request(HttpMethod.put(), String("/v1/apps/Ledger"), _bearer(_token())))
    calls.append(_request(HttpMethod.delete(), String("/v1/apps/Ledger"), _bearer(_token())))
    calls.append(_request(HttpMethod.get(), String("/v1/apps/Ledger/versions"), _bearer(_token())))
    calls.append(_request(HttpMethod.post(), String("/v1/apps/Ledger/health"), _bearer(_token())))
    while len(calls) > 0:
        _is(_call(svc, calls.pop(0)), 404, "app_not_found")
    # The token comes first.
    _is(_call(svc, _request(HttpMethod.get(), String("/v1/apps/Ledger"))), 401, "missing_token")


def test_parse_query_reads_each_parameter_once() raises:
    var allowed = ["limit", "cursor"]
    var names = List[String]()
    for a in allowed:
        names.append(String(a))
    assert_equal(len(parse_query(String(""), names)), 0)
    assert_equal(len(parse_query(String(""), List[String]())), 0)
    var params = parse_query(String("limit=5&cursor=a=b%20c"), names)
    assert_equal(len(params), 2)
    assert_equal(params[0].name, "limit")
    assert_equal(params[0].value, "5")
    assert_equal(params[1].name, "cursor")
    assert_equal(params[1].value, "a=b%20c")


def test_parse_query_refuses_what_is_not_a_parameter() raises:
    var unknown = _query_error(String("limit=1&other=2"), "limit")
    assert_equal(unknown.code, "invalid_param")
    assert_equal(unknown.param, "other")
    assert_equal(unknown.message, "this call takes no such query parameter")
    assert_equal(_query_error(String("limit=1")).param, "limit")
    assert_equal(_query_error(String("flag"), "limit").param, "flag")
    var repeated = _query_error(String("limit=1&limit=2"), "limit")
    assert_equal(repeated.param, "limit")
    assert_equal(repeated.message, "the query parameter is repeated")
    for empty in ["limit=", "limit"]:
        var e = _query_error(String(empty), "limit")
        assert_equal(e.param, "limit")
        assert_equal(e.message, "the query parameter is empty")
    for nameless in ["=x", "limit=1&"]:
        var e = _query_error(String(nameless), "limit")
        assert_equal(e.param, "")
        assert_equal(e.message, "a query parameter has no name")


def test_a_parameter_on_a_write_call_is_invalid_param() raises:
    var svc = _seeded()
    var token = _bearer(_token())
    var message = String("this call takes no such query parameter")
    var update = String('{"base_version":2,"record":') + _record() + "}"
    var service_token = _bearer(_token(sub=LEDGER_ID, kind="service"))
    var calls = List[HttpRequest]()
    calls.append(_request(HttpMethod.post(), String("/v1/apps"), token, _record("other"), String("x=1")))
    calls.append(_request(HttpMethod.put(), String("/v1/apps/ledger"), token, update, String("x=1")))
    calls.append(_request(HttpMethod.delete(), String("/v1/apps/ledger"), token, String(""), String("x=1")))
    calls.append(_request(HttpMethod.post(), String("/v1/apps/ledger/health"), service_token, String(""), String("x=1")))
    while len(calls) > 0:
        _bad_param(_call(svc, calls.pop(0)), String("x"), message)
    # A parameter another GET takes is not this GET's.
    _bad_param(_get(svc, String("/v1/apps/ledger"), String("limit=1")), String("limit"), message)
    _bad_param(_get(svc, String("/v1/apps/ledger/versions"), String("include_retired=true")), String("include_retired"), message)
    _bad_param(_get(svc, String("/v1/apps"), String("version=1")), String("version"), message)
    _bad_param(_get(svc, String("/v1/apps"), String("limit=1&limit=2")), String("limit"), "the query parameter is repeated")
    _bad_param(_get(svc, String("/v1/apps"), String("limit=")), String("limit"), "the query parameter is empty")
    assert_equal(
        _text(_get(svc, String("/v1/apps"), String("=x"))),
        '{"error":{"code":"invalid_param","message":"a query parameter has no name"}}',
    )


def test_include_retired_is_true_or_false() raises:
    var svc = _seeded()
    assert_equal(Int(_get(svc, String("/v1/apps"), String("include_retired=true")).status), 200)
    assert_equal(Int(_get(svc, String("/v1/apps"), String("include_retired=false")).status), 200)
    for value in ["yes", "TRUE", "1", "true%20"]:
        _bad_param(
            _get(svc, String("/v1/apps"), String("include_retired=") + String(value)),
            String("include_retired"),
            "include_retired must be true or false",
        )


def test_limit_is_one_to_two_hundred() raises:
    var svc = _seeded()
    for path in ["/v1/apps", "/v1/apps/ledger/versions"]:
        assert_equal(Int(_get(svc, String(path), String("limit=1")).status), 200)
        assert_equal(Int(_get(svc, String(path), String("limit=200")).status), 200)
        for bad in ["0", "201", "01", "abc", "-1", "1234567890123456789"]:
            _bad_param(
                _get(svc, String(path), String("limit=") + String(bad)), String("limit"), "limit must be 1 to 200"
            )


def test_version_is_a_positive_integer() raises:
    var svc = _seeded()
    var one = _get(svc, String("/v1/apps/ledger"), String("version=1"))
    assert_equal(_json(one).get(String("version")).as_int64(), 1)
    for bad in ["0", "01", "-1", "abc", "1234567890123456789"]:
        _bad_param(
            _get(svc, String("/v1/apps/ledger"), String("version=") + String(bad)),
            String("version"),
            "version must be an integer of at least 1",
        )
    _is(_get(svc, String("/v1/apps/ledger"), String("version=999999999999999999")), 404, "version_not_found")


def test_a_cursor_round_trips() raises:
    var c = encode_cursor(CURSOR_LIST, String("active"), NOW_S, String("ledger"))
    assert_equal(c, _forge(String("v1|list|active|1000000|ledger")))
    assert_equal(decode_cursor(c, CURSOR_LIST, String("active"), NOW_S), "ledger")
    var v = encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW_S, String("12"))
    assert_equal(decode_cursor(v, CURSOR_VERSIONS, String("ledger"), NOW_S), "12")


def test_cursor_text_that_does_not_decode_is_refused() raises:
    for text in ["!!!!", "a", "YQ==", ""]:
        _refused(String(text), CURSOR_LIST, String("active"))
    var not_utf8 = List[UInt8]()
    not_utf8.append(UInt8(0xFF))
    not_utf8.append(UInt8(0xFE))
    _refused(base64_url_encode_nopad(Span(not_utf8)), CURSOR_LIST, String("active"))
    for plain in [
        "v1|list|active|1000000",
        "v1|list|active|1000000|ledger|x",
        "v1|list|active|1000000|led|ger",
        "v2|list|active|1000000|ledger",
        "V1|list|active|1000000|ledger",
    ]:
        _refused(_forge(String(plain)), CURSOR_LIST, String("active"))


def test_a_cursor_belongs_to_its_call_and_filter() raises:
    var list = encode_cursor(CURSOR_LIST, String("active"), NOW_S, String("ledger"))
    _refused(list, CURSOR_VERSIONS, String("ledger"))
    _refused(list, CURSOR_LIST, String(FILTER_RETIRED))
    var versions = encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW_S, String("3"))
    _refused(versions, CURSOR_LIST, String("ledger"))
    _refused(versions, CURSOR_VERSIONS, String("books"))


def test_a_cursor_is_good_for_24_hours() raises:
    assert_equal(CURSOR_LIFETIME_S, 86400)
    var now = NOW_S + 500_000
    var exact = encode_cursor(CURSOR_LIST, String("active"), now - 86400, String("ledger"))
    assert_equal(decode_cursor(exact, CURSOR_LIST, String("active"), now), "ledger")
    _refused(encode_cursor(CURSOR_LIST, String("active"), now - 86401, String("ledger")), CURSOR_LIST, String("active"), now)
    var same = encode_cursor(CURSOR_LIST, String("active"), now, String("ledger"))
    assert_equal(decode_cursor(same, CURSOR_LIST, String("active"), now), "ledger")
    _refused(encode_cursor(CURSOR_LIST, String("active"), now + 1, String("ledger")), CURSOR_LIST, String("active"), now)
    for bad in ["", "0", "0100", "12a", "-5", "1234567890123456789"]:
        _refused(_forge(String("v1|list|active|") + String(bad) + "|ledger"), CURSOR_LIST, String("active"), now)


def test_a_cursor_after_is_a_name_or_a_version() raises:
    for name in ["Ledger", "a", "", "a--b", "12"]:
        _refused(encode_cursor(CURSOR_LIST, String("active"), NOW_S, String(name)), CURSOR_LIST, String("active"))
    for version in ["0", "01", "x1", "", "-1", "1234567890123456789", "ledger"]:
        _refused(
            encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW_S, String(version)), CURSOR_VERSIONS, String("ledger")
        )
    var longest = _repeat(String("9"), 18)
    var cursor = encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW_S, longest)
    assert_equal(decode_cursor(cursor, CURSOR_VERSIONS, String("ledger"), NOW_S), longest)


def _first_name(r: JsonValue) raises -> String:
    return r.get(String("apps")).element_at(0).get(String("record")).get(String("name")).as_string()


def _first_version(r: JsonValue) raises -> Int64:
    return r.get(String("versions")).element_at(0).get(String("version")).as_int64()


def test_list_and_history_pages_follow_their_cursors() raises:
    var svc = _seeded()
    var first = _json(_get(svc, String("/v1/apps"), String("limit=1")))
    assert_equal(first.get(String("apps")).array_len(), 1)
    assert_equal(_first_name(first), "books")
    var list_cursor = first.get(String("next_cursor")).as_string()
    var second = _json(_get(svc, String("/v1/apps"), String("limit=1&cursor=") + list_cursor))
    assert_equal(_first_name(second), "ledger")
    assert_true(second.get(String("next_cursor")).is_null())
    _bad_cursor(_get(svc, String("/v1/apps"), String("include_retired=true&cursor=") + list_cursor))
    _bad_cursor(_get(svc, String("/v1/apps/ledger/versions"), String("cursor=") + list_cursor))
    var h1 = _json(_get(svc, String("/v1/apps/ledger/versions"), String("limit=1")))
    assert_equal(_first_version(h1), 1)
    var history_cursor = h1.get(String("next_cursor")).as_string()
    var h2 = _json(_get(svc, String("/v1/apps/ledger/versions"), String("limit=1&cursor=") + history_cursor))
    assert_equal(_first_version(h2), 2)
    assert_true(h2.get(String("next_cursor")).is_null())
    _bad_cursor(_get(svc, String("/v1/apps/books/versions"), String("cursor=") + history_cursor))
    _bad_cursor(_get(svc, String("/v1/apps"), String("cursor=") + history_cursor))


def test_a_forged_cursor_is_refused_through_the_service() raises:
    var svc = _seeded()
    for issued in [NOW - 86400, NOW]:
        var ok = encode_cursor(CURSOR_LIST, String("active"), issued, String("books"))
        assert_equal(Int(_get(svc, String("/v1/apps"), String("cursor=") + ok).status), 200)
    for issued in [NOW - 86401, NOW + 1]:
        var bad = encode_cursor(CURSOR_LIST, String("active"), issued, String("books"))
        _bad_cursor(_get(svc, String("/v1/apps"), String("cursor=") + bad))
    _bad_cursor(_get(svc, String("/v1/apps"), String("cursor=!!")))
    _bad_cursor(_get(svc, String("/v1/apps"), String("cursor=") + _forge(String("v1|list|active|1000|Books"))))
    var good = encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW, String("1"))
    var r = _get(svc, String("/v1/apps/ledger/versions"), String("cursor=") + good)
    assert_equal(_first_version(_json(r)), 2)
    var zero = encode_cursor(CURSOR_VERSIONS, String("ledger"), NOW, String("0"))
    _bad_cursor(_get(svc, String("/v1/apps/ledger/versions"), String("cursor=") + zero))


def test_is_json_content_type_takes_the_json_forms() raises:
    for ok in ["application/json", "APPLICATION/JSON", " 	application/json	 ", "application/json;charset=utf-8", "Application/JSON ; Charset=UTF-8", "application/json;	charset=utf-8 "]:
        assert_true(is_json_content_type(String(ok)))
    for bad in ["", "text/plain", "application/jsonx", "application/json;", "application/json; charset=latin1", "application/json; charset=utf-8; x=1", "application/json; foo=bar", "text/json; charset=utf-8"]:
        assert_false(is_json_content_type(String(bad)))


def test_check_body_shape_checks_type_before_size() raises:
    var post = HttpMethod.post()
    var json = String("application/json")
    check_body_shape(HttpRequest(post, String("/v1/apps")), 10)
    check_body_shape(_typed(post, String("/v1/apps"), String(""), _padded(10), json), 10)
    var big = _shape_error(_typed(post, String("/v1/apps"), String(""), _padded(11), json), 10)
    assert_equal(big.status(), 413)
    assert_equal(big.code, "body_too_large")
    assert_equal(big.message, "the body is over this call's limit of 10 bytes")
    var wrong = _shape_error(_typed(post, String("/v1/apps"), String(""), _padded(11), String("text/plain")), 10)
    assert_equal(wrong.status(), 415)
    assert_equal(wrong.code, "unsupported_media_type")
    assert_equal(wrong.message, "the body must be application/json")
    assert_equal(_shape_error(_typed(post, String("/v1/apps"), String(""), _padded(9), String("")), 10).status(), 415)


def test_a_body_needs_a_json_content_type() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var token = _bearer(_token())
    var body = _record().as_bytes()
    for refused in ["", "text/plain", "application/json; charset=latin1", "application/jsonp"]:
        var r = _call(svc, _typed(HttpMethod.post(), String("/v1/apps"), token, List[UInt8](body), String(refused)))
        _is(r, 415, "unsupported_media_type", "the body must be application/json")
    assert_false(_registered(svc))
    var mixed = String("Application/JSON ; Charset=UTF-8")
    var ok = _call(svc, _typed(HttpMethod.post(), String("/v1/apps"), token, List[UInt8](body), mixed))
    assert_equal(Int(ok.status), 201)


def test_a_record_body_may_be_262144_bytes() raises:
    var svc = _service(Login(200, String(ALLOW)))
    var token = _bearer(_token())
    var json = String("application/json")
    var over = String("the body is over this call's limit of 262144 bytes")
    for path in ["/v1/apps", "/v1/apps/ledger"]:
        var method = HttpMethod.post() if path == "/v1/apps" else HttpMethod.put()
        assert_equal(Int(_call(svc, _typed(method, String(path), token, _padded(262144), json)).status), 400)
        _is(_call(svc, _typed(method, String(path), token, _padded(262145), json)), 413, "body_too_large", over)
    var wrong = _typed(HttpMethod.post(), String("/v1/apps"), token, _padded(262145), String("text/plain"))
    assert_equal(Int(_call(svc, wrong^).status), 415)


def test_another_call_body_may_be_65536_bytes() raises:
    var svc = _seeded()
    var token = _bearer(_token())
    var json = String("application/json")
    var at = _call(svc, _typed(HttpMethod.get(), String("/v1/apps"), token, _padded(65536), json))
    _is(at, 400, "unknown_field")
    var over = String("the body is over this call's limit of 65536 bytes")
    _is(_call(svc, _typed(HttpMethod.get(), String("/v1/apps"), token, _padded(65537), json)), 413, "body_too_large", over)
    for path in ["/v1/apps/ledger", "/v1/apps/ledger/versions"]:
        _is(_call(svc, _typed(HttpMethod.get(), String(path), token, _padded(65537), json)), 413, "body_too_large")
    _is(_call(svc, _typed(HttpMethod.delete(), String("/v1/apps/ledger"), token, _padded(65537), json)), 413, "body_too_large")


def test_wire_error_response_is_the_json_envelope() raises:
    var r = WireError("invalid_value", String("bad")).response()
    assert_equal(Int(r.status), 400)
    assert_equal(_text(r), '{"error":{"code":"invalid_value","message":"bad"}}')
    assert_equal(r.headers[String("content-type")], "application/json")
    assert_equal(r.headers[String("cache-control")], "no-store")
    assert_equal(r.headers[String("content-length")], String(len(r.body)))
    for header in ["www-authenticate", "allow", "retry-after"]:
        assert_false(String(header) in r.headers)
    var field = WireError("invalid_value", String("bad"), field=String("/record/name"))
    assert_equal(_text(field.response()), '{"error":{"code":"invalid_value","message":"bad","field":"/record/name"}}')
    var param = WireError("invalid_param", String("bad"), param=String("limit"))
    assert_equal(_text(param.response()), '{"error":{"code":"invalid_param","message":"bad","param":"limit"}}')
    var both = WireError("invalid_param", String("bad"), field=String("/a"), param=String("p"))
    assert_equal(
        _text(both.response()), '{"error":{"code":"invalid_param","message":"bad","field":"/a","param":"p"}}'
    )


def test_a_401_and_a_405_carry_their_headers() raises:
    var missing = WireError("missing_token", String("m")).response()
    assert_equal(Int(missing.status), 401)
    assert_equal(missing.headers[String("www-authenticate")], "Bearer")
    assert_equal(_text(missing), '{"error":{"code":"missing_token","message":"m"}}')
    var invalid = WireError("invalid_token", String("m")).response()
    assert_equal(Int(invalid.status), 401)
    assert_equal(invalid.headers[String("www-authenticate")], 'Bearer error="invalid_token"')
    assert_false(String("allow") in invalid.headers)
    var r = WireError.not_allowed(String("GET, POST")).response()
    assert_equal(Int(r.status), 405)
    assert_equal(r.headers[String("allow")], "GET, POST")
    assert_false(String("www-authenticate") in r.headers)
    assert_equal(_text(r), '{"error":{"code":"method_not_allowed","message":"the path does not take this method"}}')


def test_a_503_carries_retry_after_between_1_and_300() raises:
    var seconds = [-5, 0, 1, 5, 300, 301, 100000]
    var expected = ["1", "1", "1", "5", "300", "300", "300"]
    for i in range(len(seconds)):
        var r = WireError.unavailable(String("later"), seconds[i]).response()
        assert_equal(Int(r.status), 503)
        assert_equal(r.headers[String("retry-after")], expected[i])
        assert_equal(_text(r), '{"error":{"code":"unavailable","message":"later"}}')
    assert_equal(WireError("unavailable", String("later")).response().headers[String("retry-after")], "5")


def test_a_version_conflict_carries_current_version() raises:
    var store = RegistryError("version_conflict", String("moved"), field=String("/base_version"), current_version=Int64(7))
    var e = WireError.from_store(store)
    assert_equal(e.status(), 409)
    assert_equal(
        _text(e.response()),
        '{"error":{"code":"version_conflict","message":"moved","field":"/base_version","current_version":7}}',
    )
    var plain = WireError.from_store(RegistryError("name_taken", String("taken"), param=String("p")))
    assert_equal(plain.status(), 409)
    assert_equal(_text(plain.response()), '{"error":{"code":"name_taken","message":"taken","param":"p"}}')


def test_a_record_error_carries_its_field_under_the_prefix() raises:
    var rec = RecordError("invalid_value", String("/url"), String("not a URL"))
    assert_equal(
        _text(WireError.from_record(rec, "/record").response()),
        '{"error":{"code":"invalid_value","message":"not a URL","field":"/record/url"}}',
    )
    assert_equal(WireError.from_record(rec, "").field, "/url")
    var whole = WireError.from_record(RecordError("invalid_json", String(""), String("no")), "")
    assert_equal(_text(whole.response()), '{"error":{"code":"invalid_json","message":"no"}}')


def test_wire_error_message_is_escaped_and_writes_status_code_message() raises:
    var e = WireError("route_not_found", String('say "x"\n'))
    assert_equal(_text(e.response()), '{"error":{"code":"route_not_found","message":"say \\"x\\"\\n"}}')
    assert_equal(String(e), '404 route_not_found: say "x"\n')


def _expect_status(codes: String, status: Int) raises:
    for c in codes.split(" "):
        assert_equal(status_of(String(c)), status)


def test_status_of_maps_every_code() raises:
    _expect_status(String("missing_token invalid_token"), 401)
    _expect_status(String("permission_denied wrong_app"), 403)
    _expect_status(String("route_not_found app_not_found version_not_found"), 404)
    _expect_status(String("method_not_allowed"), 405)
    _expect_status(String("version_conflict name_taken name_retired app_retired"), 409)
    _expect_status(String("body_too_large"), 413)
    _expect_status(String("unsupported_media_type"), 415)
    _expect_status(String("internal"), 500)
    _expect_status(String("unavailable"), 503)
    _expect_status(
        String(
            "invalid_request invalid_json invalid_value missing_field unknown_field invalid_param invalid_cursor"
            " name_mismatch environment_mismatch organization_mismatch immutable_field something_new"
        ),
        400,
    )


def test_resource_id_is_a_stable_version_8_uuid() raises:
    for name in ["", "ledger", "books"]:
        for t in range(1, 3):
            var a = resource_id(t, String("demo"), String(name)).to_hyphenated()
            assert_equal(a, resource_id(t, String("demo"), String(name)).to_hyphenated())
            assert_equal(a.byte_length(), 36)
            assert_equal(a.as_bytes()[14], UInt8(ord("8")))
            assert_true(String(a[byte=19:20]) in "89ab")


def test_resource_id_differs_by_type_environment_and_name() raises:
    var base = resource_id(RESOURCE_TYPE_APP, String("demo"), String("ledger")).to_hyphenated()
    assert_true(base != resource_id(RESOURCE_TYPE_APP_LIST, String("demo"), String("ledger")).to_hyphenated())
    assert_true(base != resource_id(RESOURCE_TYPE_APP, String("prod"), String("ledger")).to_hyphenated())
    assert_true(base != resource_id(RESOURCE_TYPE_APP, String("demo"), String("books")).to_hyphenated())
    assert_true(base != resource_id(RESOURCE_TYPE_APP, String("demo"), String("")).to_hyphenated())
    # The parts are separated: moving a character across a boundary changes the id.
    assert_true(
        resource_id(RESOURCE_TYPE_APP, String("ab"), String("c")).to_hyphenated()
        != resource_id(RESOURCE_TYPE_APP, String("a"), String("bc")).to_hyphenated()
    )


def _line(env: String, org: String, app: Bool = True, with_env: Bool = True, with_org: Bool = True) -> List[String]:
    var line = List[String]()
    line.append(String("--issuer-url=") + ISSUER)
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    if app:
        line.append(String("--app-id=") + REGISTRY_APP)
    if with_env:
        line.append(String("--environment-id=") + env)
    if with_org:
        line.append(String("--organization-id=") + org)
    return line^


def _config_error(var line: List[String]) raises -> String:
    var start = AppFlags.parse(line, registry_settings(), version=String("1"))
    assert_true(start.runs())
    var flags = start.take_flags()
    try:
        _ = registry_config(flags)
    except e:
        return String(e)
    return String("")


def test_registry_settings_declare_two_required_strings() raises:
    var s = registry_settings()
    assert_equal(len(s), 2)
    assert_equal(s[0].name, "environment_id")
    assert_equal(s[1].name, "organization_id")
    assert_true(s[0].required and s[1].required)


def test_registry_config_reads_a_good_line() raises:
    var start = AppFlags.parse(_line(String("demo"), String(ORG)), registry_settings(), version=String("1"))
    assert_true(start.runs())
    var config = registry_config(start.take_flags())
    assert_equal(config.environment_id, "demo")
    assert_equal(config.organization_id, ORG)
    assert_equal(config.app_id.to_hyphenated(), REGISTRY_APP)
    for env in ["de", "a-b2", _repeat(String("a"), 32)]:
        assert_equal(_config_error(_line(String(env), String(ORG))), "")


def test_a_bad_environment_id_names_the_flag() raises:
    for bad in ["a", _repeat(String("a"), 33), "Demo", "2demo", "de--mo", "demo-", "de_mo"]:
        assert_equal(
            _config_error(_line(String(bad), String(ORG))), "app_registry_http: invalid value for --environment-id="
        )
    assert_false(is_environment_id(String("")))
    assert_true(is_environment_id(String("demo")))


def test_a_bad_organization_id_names_the_flag() raises:
    for bad in ["not-a-uuid", String(ORG).upper(), String(ORG) + "0"]:
        assert_equal(
            _config_error(_line(String("demo"), String(bad))), "app_registry_http: invalid value for --organization-id="
        )


def test_a_line_without_app_id_names_the_flag() raises:
    assert_equal(_config_error(_line(String("demo"), String(ORG), app=False)), "app_framework: --app-id is missing")


def test_a_line_without_a_required_setting_is_refused() raises:
    var no_env = _line(String("demo"), String(ORG), with_env=False)
    var no_org = _line(String("demo"), String(ORG), with_org=False)
    var flags = ["--environment-id", "--organization-id"]
    for i in range(2):
        var start = AppFlags.parse(no_env if i == 0 else no_org, registry_settings(), version=String("1"))
        assert_false(start.runs())
        assert_equal(start.exit_status(), 2)
        assert_true(String(flags[i]) in start.stderr_line())


def test_the_clocks_read_the_wall_clock_and_a_fixed_value() raises:
    var system = SystemRegistryClock()
    assert_true(system.now_us() > 0)
    var clock = FixedRegistryClock(NOW_US)
    assert_equal(clock.now_us(), NOW_US)
    clock.now = 7
    assert_equal(clock.now_us(), 7)


def test_uuid_v7_app_ids_are_distinct() raises:
    var ids = UuidV7AppIds()
    var a = ids.next_app_id().to_hyphenated()
    var b = ids.next_app_id().to_hyphenated()
    assert_true(a != b)
    assert_equal(a.byte_length(), 36)
    assert_equal(a.as_bytes()[14], UInt8(ord("7")))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_bodies.mojo -- the bodies the wire reads beyond a bare record: the empty
#   body of most calls, Update's `{"base_version","record"}` and Report
#   health's `{"state","detail"}`.
# =============================================================================
#
# The functions of app_registry_http.body are called directly and the typed
# refusal is read back by code and field; a few tests drive the service to
# show the wire uses them.
#
#   test_an_empty_body_and_an_empty_object_take_no_member
#       check_empty_body passes on no bytes and on `{}`, and a member is
#       unknown_field at its pointer
#   test_a_body_that_is_not_one_json_object_is_invalid_json
#       `[]`, `1`, `nul`, bad UTF-8, trailing text, no bytes: invalid_json
#   test_a_pointer_escapes_slash_and_tilde
#       a member `a/b` is `/a~1b` and `a~b` is `/a~0b`
#   test_a_key_twice_is_duplicate_key_at_the_second
#       at the root, nested and inside an array's object
#   test_a_secret_looking_name_is_refused_before_unknown_field
#       at the root and nested, and before a later duplicate-free unknown member
#   test_a_credential_looking_value_is_secret_value_refused
#       in a root member, nested in an object and in an array
#   test_a_cloud_looking_name_is_cloud_field_refused
#   test_the_passes_run_in_order
#       duplicate, secret name, secret value, cloud name
#   test_update_parses_a_record_and_a_base_version
#   test_update_refuses_an_unknown_wrapper_member
#   test_update_names_the_missing_member
#   test_update_refuses_a_bad_base_version
#       0, -1, 1.5, 1e2, "1", true, null and an Int64 overflow; the largest
#       Int64 and 1 pass
#   test_update_refuses_a_record_that_is_not_an_object
#       a number, string, null, array or boolean is invalid_value /record,
#       after the passes have walked it as any other member
#   test_update_record_refusals_carry_their_pointer_under_record
#   test_update_setting_value_is_refused_under_record
#   test_update_refuses_in_document_order_across_passes
#       the secret-name pass reaches a member after the record before the
#       record's secret value; the record's own comes before a later member
#   test_update_wrapper_duplicate_keys
#   test_update_checks_the_passes_before_the_schema
#   test_update_checks_the_wrapper_before_the_record
#   test_report_health_parses_a_state_and_a_detail
#   test_report_health_refuses_a_bad_state
#   test_report_health_refuses_unknown_and_missing_members
#   test_report_health_refuses_a_detail_that_is_not_one_line_of_text
#       length 1 to 500 code points at the bounds, control characters,
#       U+2028, U+2029, edge white space, non-NFC text
#   test_report_health_runs_the_member_passes
#   test_the_service_checks_an_update_body
#   test_the_service_checks_a_retire_body
#   test_the_service_checks_a_report_health_body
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
from app_registry_http.body import check_empty_body, parse_body_object, parse_health_body, parse_update_body, scan_root
from app_registry_http.wire_error import WireError
from app_record import RecordError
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



# --- helpers for the bodies --------------------------------------------------


def _b(s: String) -> List[UInt8]:
    return List[UInt8](s.as_bytes())


def _rep(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _none() -> WireError:
    return WireError("accepted", String("the body was accepted"))


def _empty_err(body: String) -> WireError:
    try:
        check_empty_body(_b(body))
    except e:
        return e.copy()
    return _none()


def _update_err(body: String) -> WireError:
    try:
        _ = parse_update_body(_b(body))
    except e:
        return e.copy()
    return _none()


def _health_err(body: String) -> WireError:
    try:
        _ = parse_health_body(_b(body))
    except e:
        return e.copy()
    return _none()


def _expect(e: WireError, code: String, field: String) raises:
    assert_equal(e.code, code)
    assert_equal(e.field, field)


def _rec(root_extra: String = "", display: String = "Ledger", description: String = "The books.", settings: String = "") -> String:
    return (
        String('{"name":"ledger","environment_id":"demo","organization_id":"')
        + ORG
        + '","display_name":"'
        + display
        + '","description":"'
        + description
        + '","url":"https://ledger.demo.example/","owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://ledger.demo.example/","settings":['
        + settings
        + "]"
        + root_extra
        + "}"
    )


def _upd(record: String, base: String = "1") -> String:
    return String('{"base_version":') + base + ',"record":' + record + "}"


def _setting(extra: String = "") -> String:
    return String('{"name":"retries","type":"integer","required":true,"description":"A setting."') + extra + "}"


# --- the empty body and the shape of a body -----------------------------------


def test_an_empty_body_and_an_empty_object_take_no_member() raises:
    check_empty_body(List[UInt8]())
    check_empty_body(_b("{}"))
    check_empty_body(_b(" {  } "))
    _expect(_empty_err('{"a":1}'), "unknown_field", "/a")
    assert_equal(_empty_err('{"a":1}').message, "this call takes no body")
    _expect(_empty_err('{"b":1,"a":2}'), "unknown_field", "/b")


def test_a_body_that_is_not_one_json_object_is_invalid_json() raises:
    var bad = List[String]()
    bad.append("[]")
    bad.append("1")
    bad.append("nul")
    bad.append('"x"')
    bad.append("null")
    bad.append("{} x")
    bad.append('{"a":')
    for i in range(len(bad)):
        var e = _empty_err(bad[i])
        _expect(e, "invalid_json", "")
        assert_equal(e.message, "the body is not one UTF-8 JSON object")
        _expect(_update_err(bad[i]), "invalid_json", "")
        _expect(_health_err(bad[i]), "invalid_json", "")
    _expect(_update_err(""), "invalid_json", "")
    _expect(_health_err(""), "invalid_json", "")
    var raised = 0
    var raw = List[UInt8]()
    raw.append(UInt8(ord("{")))
    raw.append(UInt8(ord('"')))
    raw.append(UInt8(0xFF))
    raw.append(UInt8(ord('"')))
    raw.append(UInt8(ord(":")))
    raw.append(UInt8(ord("1")))
    raw.append(UInt8(ord("}")))
    try:
        check_empty_body(raw)
    except e:
        _expect(e, "invalid_json", "")
        raised += 1
    try:
        _ = parse_body_object(raw)
    except e:
        _expect(e, "invalid_json", "")
        raised += 1
    assert_equal(raised, 2)
    var doc = parse_body_object(_b('{"a":1}'))
    assert_equal(len(doc.obj_keys), 1)
    assert_equal(doc.obj_keys[0], "a")


def test_a_pointer_escapes_slash_and_tilde() raises:
    _expect(_empty_err('{"a/b":1}'), "unknown_field", "/a~1b")
    _expect(_empty_err('{"a~b":1}'), "unknown_field", "/a~0b")
    _expect(_empty_err('{"x":{"a/b":1,"c":1,"c":2}}'), "duplicate_key", "/x/c")
    _expect(_empty_err('{"a/b":{"p~q":1,"p~q":2}}'), "duplicate_key", "/a~1b/p~0q")
    _expect(_empty_err('{"a/b":{"client_secret":1}}'), "secret_field_refused", "/a~1b/client_secret")


def test_a_key_twice_is_duplicate_key_at_the_second() raises:
    var e = _empty_err('{"a":1,"a":2}')
    _expect(e, "duplicate_key", "/a")
    assert_equal(e.message, "the object names this member twice")
    _expect(_empty_err('{"a":{"b":1,"b":2}}'), "duplicate_key", "/a/b")
    _expect(_empty_err('{"a":[1,{"k":1,"k":2}]}'), "duplicate_key", "/a/1/k")
    _expect(_empty_err('{"a":[[{"k":1},{"k":1}]],"a":3}'), "duplicate_key", "/a")
    _expect(_empty_err('{"a":{"b":1},"c":{"b":2}}'), "unknown_field", "/a")
    _expect(_health_err('{"state":"up","state":"down"}'), "duplicate_key", "/state")
    _expect(_empty_err('{"a":{"b":1,"b":2},"a":3}'), "duplicate_key", "/a/b")


def test_a_secret_looking_name_is_refused_before_unknown_field() raises:
    var e = _empty_err('{"client_secret":1}')
    _expect(e, "secret_field_refused", "/client_secret")
    assert_equal(e.message, "the member's name looks like a secret, and the call defines no such member")
    _expect(_empty_err('{"a":1,"password":2}'), "secret_field_refused", "/password")
    _expect(_empty_err('{"a":{"b":[{"api_key":1}]}}'), "secret_field_refused", "/a/b/0/api_key")
    _expect(_empty_err('{"a":{"token":1},"password":2}'), "secret_field_refused", "/a/token")
    _expect(_empty_err('{"max_tokens":1}'), "unknown_field", "/max_tokens")


def test_a_credential_looking_value_is_secret_value_refused() raises:
    var e = _empty_err('{"a":"-----BEGIN PRIVATE KEY-----"}')
    _expect(e, "secret_value_refused", "/a")
    assert_equal(e.message, "the member holds a value that looks like a credential")
    _expect(_empty_err('{"a":{"b":"postgres://u:p@db.example/db"}}'), "secret_value_refused", "/a/b")
    _expect(_empty_err('{"a":["x","-----BEGIN y"]}'), "secret_value_refused", "/a/1")
    _expect(_empty_err('{"a":["x",3,true,null,1.5]}'), "unknown_field", "/a")


def test_a_cloud_looking_name_is_cloud_field_refused() raises:
    var e = _empty_err('{"aws":1}')
    _expect(e, "cloud_field_refused", "/aws")
    assert_equal(e.message, "the member's name names a cloud provider or a cloud account")
    _expect(_empty_err('{"a":{"azure":1}}'), "cloud_field_refused", "/a/azure")
    _expect(_empty_err('{"a":[{"google_cloud":1}]}'), "cloud_field_refused", "/a/0/google_cloud")
    _expect(_empty_err('{"clouds":1}'), "unknown_field", "/clouds")


def test_the_passes_run_in_order() raises:
    # Each later problem comes first in the body; the earlier pass wins.
    _expect(_empty_err('{"client_secret":1,"a":{"k":1,"k":2}}'), "duplicate_key", "/a/k")
    _expect(_empty_err('{"a":"-----BEGIN x","password":1}'), "secret_field_refused", "/password")
    _expect(_empty_err('{"aws":1,"a":"-----BEGIN x"}'), "secret_value_refused", "/a")
    _expect(_empty_err('{"a":1,"aws":2}'), "cloud_field_refused", "/aws")
    _expect(_empty_err('{"a":1,"aws":2,"a":3}'), "duplicate_key", "/a")
    # scan_root directly, with no record.
    var doc = parse_body_object(_b('{"a":1}'))
    var defined = List[String]()
    defined.append("a")
    scan_root(doc, defined, -1, Optional[RecordError]())


# --- Update ------------------------------------------------------------------


def test_update_parses_a_record_and_a_base_version() raises:
    var ok = parse_update_body(_b(_upd(_rec(), "3")))
    assert_equal(ok.base_version, 3)
    assert_equal(ok.record.name, "ledger")
    var swapped = parse_update_body(_b(String('{"record":') + _rec() + ',"base_version":7}'))
    assert_equal(swapped.base_version, 7)
    var big = parse_update_body(_b(_upd(_rec(), "9223372036854775807")))
    assert_equal(big.base_version, 9223372036854775807)
    assert_equal(parse_update_body(_b(_upd(_rec(), "1"))).base_version, 1)


def test_update_refuses_an_unknown_wrapper_member() raises:
    var e = _update_err(String('{"base_version":1,"record":') + _rec() + ',"extra":1}')
    _expect(e, "unknown_field", "/extra")
    assert_equal(e.message, "the body has a member Update does not define")
    _expect(_update_err(String('{"zzz":1,"aaa":2,"base_version":1,"record":') + _rec() + "}"), "unknown_field", "/zzz")
    _expect(_update_err(String('{"a":1}')), "unknown_field", "/a")


def test_update_names_the_missing_member() raises:
    var e = _update_err(String('{"record":') + _rec() + "}")
    _expect(e, "missing_field", "/base_version")
    assert_equal(e.message, "the body has no base_version")
    var r = _update_err('{"base_version":1}')
    _expect(r, "missing_field", "/record")
    assert_equal(r.message, "the body has no record")
    _expect(_update_err("{}"), "missing_field", "/base_version")


def test_update_refuses_a_bad_base_version() raises:
    var values = List[String]()
    values.append("0")
    values.append("-1")
    values.append("1.5")
    values.append("1e2")
    values.append('"1"')
    values.append("true")
    values.append("null")
    values.append("[1]")
    values.append("99999999999999999999")
    values.append("9223372036854775808")
    for i in range(len(values)):
        var e = _update_err(_upd(_rec(), values[i]))
        _expect(e, "invalid_value", "/base_version")
        assert_equal(e.message, "base_version must be an integer of at least 1")
    # The base_version is checked before the record, so a bad record behind it is not reached.
    _expect(_update_err(_upd("5", "0")), "invalid_value", "/base_version")
    _expect(_update_err(_upd('{"x":1}', "0")), "invalid_value", "/base_version")


def test_update_refuses_a_record_that_is_not_an_object() raises:
    var values = List[String]()
    values.append("5")
    values.append('"x"')
    values.append("null")
    values.append("[]")
    values.append("true")
    for i in range(len(values)):
        var e = _update_err(_upd(values[i]))
        _expect(e, "invalid_value", "/record")
        assert_equal(e.message, "record must be an object")
    # A record of another type is walked by the passes before its type is
    # refused: a credential-looking string, a key twice and a cloud-looking
    # name inside it are refused first, with their own pointer.
    _expect(_update_err(_upd('"-----BEGIN x"')), "secret_value_refused", "/record")
    _expect(_update_err(_upd('[{"a":1,"a":2}]')), "duplicate_key", "/record/0/a")
    _expect(_update_err(_upd('[{"aws":1}]')), "cloud_field_refused", "/record/0/aws")


def test_update_record_refusals_carry_their_pointer_under_record() raises:
    _expect(_update_err(_upd(_rec(display=" Ledger"))), "invalid_value", "/record/display_name")
    _expect(_update_err(_upd(_rec(display=""))), "invalid_value", "/record/display_name")
    _expect(_update_err(_upd(_rec(root_extra=',"nope":1'))), "unknown_field", "/record/nope")
    var missing = _update_err(_upd("{}"))
    assert_equal(missing.code, "missing_field")
    assert_true(missing.field.startswith("/record/"))
    _expect(_update_err(_upd(_rec(root_extra=',"url":"https://x.example/"'))), "duplicate_key", "/record/url")


def test_update_setting_value_is_refused_under_record() raises:
    var e = _update_err(_upd(_rec(settings=_setting(',"value":3'))))
    _expect(e, "setting_value_refused", "/record/settings/0/value")
    var two = _setting() + "," + _setting(',"default":1')
    _expect(_update_err(_upd(_rec(settings=two))), "setting_value_refused", "/record/settings/1/default")
    # A setting value wins over a credential-looking value elsewhere in the record.
    _expect(
        _update_err(_upd(_rec(description="-----BEGIN x", settings=_setting(',"value":3')))),
        "setting_value_refused",
        "/record/settings/0/value",
    )


def test_update_refuses_in_document_order_across_passes() raises:
    # A secret-looking member after the record is met by the secret-name pass
    # before the record's credential-looking value is met by the value pass.
    var after = String('{"base_version":1,"record":') + _rec(description="-----BEGIN x") + ',"client_secret":1}'
    _expect(_update_err(after), "secret_field_refused", "/client_secret")
    # A secret-looking name inside the record, and one after it: the record's is first.
    var both = String('{"base_version":1,"record":') + _rec(root_extra=',"password":1') + ',"client_secret":1}'
    _expect(_update_err(both), "secret_field_refused", "/record/password")
    # A secret-looking member before the record comes first.
    var before = String('{"token":1,"base_version":1,"record":') + _rec(root_extra=',"password":1') + "}"
    _expect(_update_err(before), "secret_field_refused", "/token")
    # A wrapper member that holds a credential-looking value, before and after the record.
    var v_before = String('{"base_version":"-----BEGIN x","record":') + _rec(description="-----BEGIN y") + "}"
    _expect(_update_err(v_before), "secret_value_refused", "/base_version")
    var v_after = String('{"record":') + _rec(description="-----BEGIN y") + ',"base_version":"-----BEGIN x"}'
    _expect(_update_err(v_after), "secret_value_refused", "/record/description")
    var v_only_after = String('{"record":') + _rec() + ',"base_version":"-----BEGIN x"}'
    _expect(_update_err(v_only_after), "secret_value_refused", "/base_version")
    # A cloud-looking member after a record that holds a cloud-looking member.
    var cloud = String('{"record":') + _rec(root_extra=',"aws":1') + ',"azure":1}'
    _expect(_update_err(cloud), "cloud_field_refused", "/record/aws")
    var cloud_after = String('{"record":') + _rec() + ',"azure":1}'
    _expect(_update_err(cloud_after), "cloud_field_refused", "/azure")
    # The record's duplicate beats a wrapper secret-looking name.
    var dup = String('{"record":') + _rec(root_extra=',"url":"x"') + ',"client_secret":1}'
    _expect(_update_err(dup), "duplicate_key", "/record/url")


def test_update_wrapper_duplicate_keys() raises:
    _expect(_update_err(String('{"record":') + _rec() + ',"record":' + _rec() + "}"), "duplicate_key", "/record")
    _expect(_update_err(String('{"base_version":1,"base_version":2,"record":') + _rec() + "}"), "duplicate_key", "/base_version")
    _expect(
        _update_err(String('{"record":') + _rec() + ',"base_version":1,"base_version":2}'), "duplicate_key", "/base_version"
    )


def test_update_checks_the_passes_before_the_schema() raises:
    _expect(_update_err(String('{"record":') + _rec(root_extra=',"password":1') + "}"), "secret_field_refused", "/record/password")
    _expect(_update_err(String('{"zzz":1,"password":1,"record":') + _rec() + "}"), "secret_field_refused", "/password")
    _expect(_update_err(String('{"base_version":1,"record":') + _rec() + ',"x":"-----BEGIN y"}'), "secret_value_refused", "/x")


def test_update_checks_the_wrapper_before_the_record() raises:
    _expect(_update_err(String('{"x":1,"base_version":1,"record":') + _rec(display="") + "}"), "unknown_field", "/x")
    _expect(_update_err(String('{"record":') + _rec(display="") + "}"), "missing_field", "/base_version")
    _expect(_update_err(_upd(_rec(display=""))), "invalid_value", "/record/display_name")


# --- Report health -----------------------------------------------------------


def test_report_health_parses_a_state_and_a_detail() raises:
    var states = List[String]()
    states.append("up")
    states.append("degraded")
    states.append("down")
    for i in range(len(states)):
        var h = parse_health_body(_b(String('{"state":"') + states[i] + '"}'))
        assert_equal(h.state, states[i])
        assert_false(Bool(h.detail))
        var d = parse_health_body(_b(String('{"detail":"queue is late","state":"') + states[i] + '"}'))
        assert_equal(d.state, states[i])
        assert_equal(d.detail.value(), "queue is late")


def test_report_health_refuses_a_bad_state() raises:
    var values = List[String]()
    values.append('"sideways"')
    values.append("7")
    values.append('"UP"')
    values.append('""')
    values.append("null")
    values.append("true")
    values.append('["up"]')
    for i in range(len(values)):
        var e = _health_err(String('{"state":') + values[i] + "}")
        _expect(e, "invalid_value", "/state")
        assert_equal(e.message, "state must be up, degraded or down")


def test_report_health_refuses_unknown_and_missing_members() raises:
    var e = _health_err('{"state":"up","extra":1}')
    _expect(e, "unknown_field", "/extra")
    assert_equal(e.message, "the body has a member Report health does not define")
    _expect(_health_err('{"x":1}'), "unknown_field", "/x")
    var m = _health_err("{}")
    _expect(m, "missing_field", "/state")
    assert_equal(m.message, "the body has no state")
    _expect(_health_err('{"detail":"x"}'), "missing_field", "/state")


def _detail_err(escaped: String) -> WireError:
    return _health_err(String('{"state":"up","detail":"') + escaped + '"}')


def test_report_health_refuses_a_detail_that_is_not_one_line_of_text() raises:
    var not_string = _health_err('{"state":"up","detail":5}')
    _expect(not_string, "invalid_value", "/detail")
    assert_equal(not_string.message, "detail must be a string")
    _expect(_health_err('{"state":"up","detail":null}'), "invalid_value", "/detail")
    var length = "detail must be 1 to 500 code points"
    var empty = _detail_err("")
    _expect(empty, "invalid_value", "/detail")
    assert_equal(empty.message, length)
    assert_equal(parse_health_body(_b(String('{"state":"up","detail":"') + _rep("a", 1) + '"}')).detail.value(), "a")
    var ok500 = parse_health_body(_b(String('{"state":"up","detail":"') + _rep("a", 500) + '"}'))
    assert_equal(ok500.detail.value().byte_length(), 500)
    var wide500 = parse_health_body(_b(String('{"state":"up","detail":"') + _rep("é", 500) + '"}'))
    assert_equal(wide500.detail.value().byte_length(), 1000)
    var over = _detail_err(_rep("a", 501))
    _expect(over, "invalid_value", "/detail")
    assert_equal(over.message, length)
    _expect(_detail_err(_rep("é", 501)), "invalid_value", "/detail")
    var line = "detail must be one line with no control character"
    var lines = List[String]()
    lines.append("a\\u0007b")
    lines.append("a\\nb")
    lines.append("a\\tb")
    lines.append("a\\u007fb")
    lines.append("a\\u2028b")
    lines.append("a\\u2029b")
    for i in range(len(lines)):
        var e = _detail_err(lines[i])
        _expect(e, "invalid_value", "/detail")
        assert_equal(e.message, line)
    var edge = "detail must not start or end with white space"
    var lead = _detail_err(" a")
    _expect(lead, "invalid_value", "/detail")
    assert_equal(lead.message, edge)
    var trail = _detail_err("a ")
    _expect(trail, "invalid_value", "/detail")
    assert_equal(trail.message, edge)
    _expect(_detail_err(" "), "invalid_value", "/detail")
    var nfc = _detail_err("e\\u0301")
    _expect(nfc, "invalid_value", "/detail")
    assert_equal(nfc.message, "detail must be in Unicode Normalization Form C")
    var inner = parse_health_body(_b(String('{"state":"down","detail":"a  b é"}')))
    assert_equal(inner.detail.value(), "a  b é")


def test_report_health_runs_the_member_passes() raises:
    _expect(_health_err('{"state":"up","token":"x"}'), "secret_field_refused", "/token")
    _expect(_health_err('{"state":"up","aws":"x"}'), "cloud_field_refused", "/aws")
    _expect(_health_err('{"state":"up","detail":"-----BEGIN x"}'), "secret_value_refused", "/detail")
    _expect(_health_err('{"state":"up","detail":"a","detail":"b"}'), "duplicate_key", "/detail")
    _expect(_health_err('{"state":"sideways","password":1}'), "secret_field_refused", "/password")


# --- through the service ------------------------------------------------------


def _registered_svc() raises -> Service:
    var svc = _service(Login(200, String(ALLOW)))
    var r = _call(svc, _request(HttpMethod.post(), String("/v1/apps"), _bearer(_token()), _record()))
    assert_equal(Int(r.status), 201)
    return svc^


def test_the_service_checks_an_update_body() raises:
    var svc = _registered_svc()
    var path = String("/v1/apps/ledger")
    var bad = _call(svc, _request(HttpMethod.put(), path, _bearer(_token()), _upd(_record(), "0")))
    assert_equal(Int(bad.status), 400)
    assert_equal(_code(bad), "invalid_value")
    assert_equal(_json(bad).get(String("error")).get(String("field")).as_string(), "/base_version")
    var extra = _call(
        svc, _request(HttpMethod.put(), path, _bearer(_token()), String('{"base_version":1,"record":') + _record() + ',"password":1}')
    )
    assert_equal(Int(extra.status), 400)
    assert_equal(_code(extra), "secret_field_refused")
    assert_equal(_json(extra).get(String("error")).get(String("field")).as_string(), "/password")
    var ok = _call(svc, _request(HttpMethod.put(), path, _bearer(_token()), _upd(_rec(description="Changed."), "1")))
    assert_equal(Int(ok.status), 200)
    assert_equal(_json(ok).get(String("version")).as_int64(), 2)


def test_the_service_checks_a_retire_body() raises:
    var svc = _registered_svc()
    var path = String("/v1/apps/ledger")
    var bad = _call(svc, _request(HttpMethod.delete(), path, _bearer(_token()), String('{"a":1}')))
    assert_equal(Int(bad.status), 400)
    assert_equal(_code(bad), "unknown_field")
    assert_equal(_json(bad).get(String("error")).get(String("field")).as_string(), "/a")
    var ok = _call(svc, _request(HttpMethod.delete(), path, _bearer(_token()), String("{}")))
    assert_equal(Int(ok.status), 204)


def test_the_service_checks_a_report_health_body() raises:
    var svc = _registered_svc()
    var path = String("/v1/apps/ledger/health")
    var app = _bearer(_token(sub=LEDGER_ID, kind="service"))
    var bad = _call(svc, _request(HttpMethod.post(), path, app, String('{"state":"sideways"}')))
    assert_equal(Int(bad.status), 400)
    assert_equal(_code(bad), "invalid_value")
    assert_equal(_json(bad).get(String("error")).get(String("field")).as_string(), "/state")
    var ok = _call(svc, _request(HttpMethod.post(), path, app, String('{"state":"degraded","detail":"slow"}')))
    assert_equal(Int(ok.status), 204)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

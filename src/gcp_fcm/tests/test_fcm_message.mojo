# =============================================================================
# gcp_fcm/tests/test_fcm_message.mojo -- the request: body, path,
#   refusals, and the scope Application Default Credentials asks for.
# =============================================================================
#
# What each test proves, and the defect it catches:
#   * test_golden_body: the body for a fixed wake, byte for byte, against a
#     literal spelled from FCM's v1 REST reference (`message.token`,
#     `message.data`, `message.android.priority` = HIGH, `message.apns`,
#     `message.webpush`). Catches a field added to the data map (a `title`
#     makes the wake carry content), a `notification` block (no longer
#     data-only), a priority or stanza spelled any other way.
#   * test_data_key_set: the body parsed back: `message` holds exactly
#     token, data, android, apns and webpush, and `data` exactly id, kind
#     and source. The same defects as the golden, stated as the
#     content-blind rule rather than as bytes.
#   * test_build_fcm_message_json_background_wake_shape: the stanzas that
#     wake an app in the background on each platform, read back from the
#     body: Android priority HIGH; APNs headers exactly `apns-priority` "5"
#     and `apns-push-type` "background", and a payload of exactly
#     `{"aps":{"content-available":1}}` with the 1 a JSON number; Web Push
#     headers exactly `Urgency` "high" and `TTL` "3600". Catches a dropped
#     stanza, an APNs priority of 10 (refused for a background push), a
#     `content-available` written as the string "1", and an extra header.
#   * test_wake_without_source_sends_no_source_key: a wake built with no
#     source, or with `None`, has `data` of exactly id and kind, byte for
#     byte, and no `source` key anywhere in the body (not an empty string,
#     not null).
#   * test_escaping: a `"` and `\` in every value round-trip through a JSON
#     parse; a builder that concatenated raw strings would break the body.
#   * test_refusals: an empty token or wake field, and a project id that
#     could leave its path segment (a `/`, `?`, upper case, or a `.`/`..`
#     dot segment a normalising server would remove), each refused with its
#     exact message.
#   * test_adc_scope_on_the_wire: `fcm_adc_options()` given to
#     gcp_core's ADC over a scripted metadata server asks for exactly
#     the firebase.messaging scope (the token request target, whole); a
#     scope list with cloud-platform, or none, fails it. That the production
#     entry passes these options is test_fcm_loopback's step 5.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from gcp_core import (
    FixedWallClock,
    GcpHttpTransport,
    MapEnv,
    MapFiles,
    TokenHttpRequest,
    TokenHttpResponse,
    application_default_token_source_with,
)
from json import JsonValue, parse_json_bytes
from retry import ManualClock

from gcp_fcm import (
    FCM_SCOPE,
    FcmWake,
    fcm_adc_options,
    fcm_message_json,
    fcm_send_path,
)


comptime _TOKEN = "dXJnOkFQQTkxYi1mYWtl:APA91b-fake_registration-token"


def _wake() -> FcmWake:
    return FcmWake(
        String("evt-0001"), String("job.failed"), String("jobs.example.com")
    )


comptime _STANZAS = (
    '"android":{"priority":"HIGH"},'
    '"apns":{"headers":{"apns-priority":"5","apns-push-type":"background"},'
    '"payload":{"aps":{"content-available":1}}},'
    '"webpush":{"headers":{"Urgency":"high","TTL":"3600"}}'
)


def test_golden_body() raises:
    assert_equal(
        fcm_message_json(String(_TOKEN), _wake()),
        String('{"message":{"token":"')
        + _TOKEN
        + '","data":{"id":"evt-0001","kind":"job.failed",'
        + '"source":"jobs.example.com"},'
        + _STANZAS
        + "}}",
    )
    print("  test_golden_body PASS")


def _message(doc_text: String) raises -> JsonValue:
    var bytes = List[UInt8]()
    bytes.extend(Span(doc_text.as_bytes()))
    return parse_json_bytes(bytes, 16).get(String("message"))


def _member_keys(at: JsonValue) raises -> List[String]:
    var out = List[String]()
    for i in range(at.num_members()):
        out.append(at.key_at(i))
    return out^


def _keys(doc_text: String, path: String) raises -> List[String]:
    var at = _message(doc_text)
    if path == "data":
        at = at.get(String("data"))
    return _member_keys(at)


def _expect(got: List[String], want: List[String], what: String) raises:
    assert_equal(len(got), len(want), what + ": key count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + " key #" + String(i))


def test_data_key_set() raises:
    var body = fcm_message_json(String(_TOKEN), _wake())
    _expect(
        _keys(body, String("message")),
        [
            String("token"),
            String("data"),
            String("android"),
            String("apns"),
            String("webpush"),
        ],
        String("message"),
    )
    _expect(
        _keys(body, String("data")),
        [String("id"), String("kind"), String("source")],
        String("data"),
    )
    print("  test_data_key_set PASS")


def test_build_fcm_message_json_background_wake_shape() raises:
    var m = _message(
        fcm_message_json(
            String("tokX"), FcmWake(String("n1"), String("job_failed"))
        )
    )
    assert_equal(m.get(String("token")).as_string(), "tokX", "the token")
    var data = m.get(String("data"))
    assert_equal(data.get(String("id")).as_string(), "n1", "the id")
    assert_equal(data.get(String("kind")).as_string(), "job_failed", "the kind")
    assert_false(m.has(String("notification")), "data-only: no notification")

    var android = m.get(String("android"))
    _expect(_member_keys(android), [String("priority")], String("android"))
    assert_equal(
        android.get(String("priority")).as_string(),
        "HIGH",
        "the android high-priority wake",
    )

    var apns = m.get(String("apns"))
    _expect(
        _member_keys(apns), [String("headers"), String("payload")], String("apns")
    )
    var apns_headers = apns.get(String("headers"))
    _expect(
        _member_keys(apns_headers),
        [String("apns-priority"), String("apns-push-type")],
        String("apns.headers"),
    )
    assert_equal(
        apns_headers.get(String("apns-priority")).as_string(),
        "5",
        "the only APNs priority of a background push",
    )
    assert_equal(
        apns_headers.get(String("apns-push-type")).as_string(),
        "background",
        "the apns background push type",
    )
    var payload = apns.get(String("payload"))
    _expect(_member_keys(payload), [String("aps")], String("apns.payload"))
    var aps = payload.get(String("aps"))
    _expect(
        _member_keys(aps), [String("content-available")], String("apns.aps")
    )
    var available = aps.get(String("content-available"))
    assert_true(
        available.is_integral_number(),
        "content-available is a JSON number, not a string",
    )
    assert_equal(
        available.as_int64(), Int64(1), "the iOS background-fetch wake"
    )

    var webpush = m.get(String("webpush"))
    _expect(_member_keys(webpush), [String("headers")], String("webpush"))
    var webpush_headers = webpush.get(String("headers"))
    _expect(
        _member_keys(webpush_headers),
        [String("Urgency"), String("TTL")],
        String("webpush.headers"),
    )
    assert_equal(
        webpush_headers.get(String("Urgency")).as_string(),
        "high",
        "the webpush high-urgency wake",
    )
    assert_equal(
        webpush_headers.get(String("TTL")).as_string(),
        "3600",
        "an hour in the push service for an offline browser",
    )
    print("  test_build_fcm_message_json_background_wake_shape PASS")


def test_wake_without_source_sends_no_source_key() raises:
    var two = FcmWake(String("evt-0001"), String("job.failed"))
    assert_true(not two.source, "no source given")
    var golden = (
        String('{"message":{"token":"')
        + _TOKEN
        + '","data":{"id":"evt-0001","kind":"job.failed"},'
        + _STANZAS
        + "}}"
    )
    var body = fcm_message_json(String(_TOKEN), two)
    assert_equal(body, golden)
    assert_true(String('"source"') not in body, "no source key at all")
    _expect(
        _keys(body, String("data")),
        [String("id"), String("kind")],
        String("data"),
    )
    var none = FcmWake(String("evt-0001"), String("job.failed"), None)
    assert_equal(fcm_message_json(String(_TOKEN), none), golden)
    print("  test_wake_without_source_sends_no_source_key PASS")


def test_escaping() raises:
    var odd = String('a"b\\c')
    var body = fcm_message_json(odd, FcmWake(odd, odd, odd))
    var bytes = List[UInt8]()
    bytes.extend(Span(body.as_bytes()))
    var m = parse_json_bytes(bytes, 16).get(String("message"))
    assert_equal(m.get(String("token")).as_string(), odd)
    var d = m.get(String("data"))
    assert_equal(d.get(String("id")).as_string(), odd)
    assert_equal(d.get(String("kind")).as_string(), odd)
    assert_equal(d.get(String("source")).as_string(), odd)
    print("  test_escaping PASS")


def _refusal_of_body(token: String, wake: FcmWake) -> String:
    try:
        _ = fcm_message_json(token, wake)
    except e:
        return String(e)
    return String("<not refused>")


def _refusal_of_path(project: String) -> String:
    try:
        _ = fcm_send_path(project)
    except e:
        return String(e)
    return String("<not refused>")


def test_refusals() raises:
    var t = String(_TOKEN)
    var e = String()
    assert_equal(
        _refusal_of_body(e, _wake()),
        "gcp_fcm: the device token is empty",
    )
    assert_equal(
        _refusal_of_body(t, FcmWake(e, String("k"), String("s"))),
        "gcp_fcm: the wake id is empty",
    )
    assert_equal(
        _refusal_of_body(t, FcmWake(String("i"), e, String("s"))),
        "gcp_fcm: the wake kind is empty",
    )
    assert_equal(
        _refusal_of_body(t, FcmWake(String("i"), String("k"), e)),
        "gcp_fcm: the wake source is empty",
    )
    assert_equal(
        fcm_send_path(String("example-project-123")),
        "/v1/projects/example-project-123/messages:send",
    )
    assert_equal(
        fcm_send_path(String("example.com:legacy-project")),
        "/v1/projects/example.com:legacy-project/messages:send",
    )
    assert_equal(_refusal_of_path(e), "gcp_fcm: the project id is empty")
    var outside = String(
        "gcp_fcm: the project id holds a byte outside [a-z0-9.:-]"
    )
    assert_equal(_refusal_of_path(String("p/../other")), outside)
    assert_equal(_refusal_of_path(String("p?x=1")), outside)
    assert_equal(_refusal_of_path(String("Project")), outside)
    # A dot segment: every byte is allowed, so only the first-byte rule
    # refuses it.
    var start = String(
        "gcp_fcm: the project id does not start with [a-z0-9]"
    )
    assert_equal(_refusal_of_path(String("..")), start)
    assert_equal(_refusal_of_path(String(".")), start)
    assert_equal(_refusal_of_path(String("-p")), start)
    print("  test_refusals PASS")


# -----------------------------------------------------------------------------
# A scripted metadata server: answers each token request with `body` and
# keeps each request target in `targets` (shared with the test).
# -----------------------------------------------------------------------------


struct _Metadata(GcpHttpTransport, Movable, Deinitable):
    var targets: ArcPointer[List[String]]

    def __init__(out self, targets: ArcPointer[List[String]]):
        self.targets = targets

    def send[RT: Runtime](
        mut self, req: TokenHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> TokenHttpResponse:
        self.targets[].append(req.target.copy())
        var body = List[UInt8]()
        body.extend(
            Span(String('{"access_token":"ya29.FCM","expires_in":3599}').as_bytes())
        )
        return TokenHttpResponse(200, body^)


def test_adc_scope_on_the_wire() raises:
    var targets = ArcPointer(List[String]())
    var env = MapEnv()
    env.set(String("GCE_METADATA_HOST"), String("127.0.0.1:8080"))
    var files = MapFiles()
    comptime _RT = BlockingRuntime[NoopSink]
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var src = application_default_token_source_with[_RT](
        env,
        files,
        _Metadata(targets),
        _Metadata(targets),
        _Metadata(targets),
        FixedWallClock(1_790_000_000),
        ManualClock(0),
        fcm_adc_options(),
        rt.reactor(),
    )
    assert_equal(src.access_token[_RT](rt.reactor()), "ya29.FCM")
    assert_equal(len(targets[]), 1, "one token request")
    assert_equal(
        targets[][0],
        "/computeMetadata/v1/instance/service-accounts/default/token"
        "?scopes=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Ffirebase.messaging",
    )
    assert_equal(len(fcm_adc_options().scopes), 1)
    assert_equal(fcm_adc_options().scopes[0], String(FCM_SCOPE))
    print("  test_adc_scope_on_the_wire PASS")


def main() raises:
    test_golden_body()
    test_data_key_set()
    test_build_fcm_message_json_background_wake_shape()
    test_wake_without_source_sends_no_source_key()
    test_escaping()
    test_refusals()
    test_adc_scope_on_the_wire()
    print("PASS gcp_fcm message")

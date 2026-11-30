# =============================================================================
# notify_client/tests/test_notice_and_reply.mojo -- the request body, the
#   reading of each answer, the failure line and the endpoint, without a
#   socket.
# =============================================================================
#
# What each test proves:
#   * test_the_body_byte_for_byte: `notice_json` for the least notice (kind
#     and title), for every field in its order, with an explicit empty
#     recipient list, and with `resolve`; a quote, a backslash, a newline and
#     a control byte escaped. Catches a field sent empty instead of left out,
#     an empty recipient list dropped (it would mean "the owner and the
#     subscribers"), and `resolve` sent on a publish.
#   * test_each_answer_read: every row of the service's reply table read to
#     its outcome, with its status and id; an error's code and message kept;
#     and every reply that is not the service's (not JSON, not an object, no
#     `notification`, a notification without a string id, a publish without
#     `created`) read as FAILED with the status, never raised.
#   * test_the_names_and_the_line: every outcome's name, an unknown kind's,
#     `ok()` for each kind, and the failure line for a notice with and
#     without a key, and a control byte in the kind, the key or the detail
#     replaced by `?` so a failure is always one line.
#   * test_the_endpoint: the https URL and the loopback one, each refusal with
#     its exact message, and a client refusing at construction a plaintext
#     endpoint for a host other than 127.0.0.1.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding import base64_url_decode_nopad
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from jose import JwsSigner
from oauth import ClientCredentialSource, TokenEndpointReply, TokenEndpointTransport
from secret_store import SecretValue

from notify_client import (
    NOTIFY_CREATED,
    NOTIFY_FAILED,
    NOTIFY_NOTHING_LIVE,
    NOTIFY_NO_RECIPIENTS,
    NOTIFY_PATH,
    NOTIFY_REPEATED,
    NOTIFY_RESOLVED,
    SEVERITY_CRITICAL,
    SEVERITY_ERROR,
    SEVERITY_INFO,
    SEVERITY_WARNING,
    Notice,
    NotifyClient,
    NotifyEndpoint,
    NotifyOutcome,
    NotifyPerson,
    failure_line,
    notice_json,
    notify_outcome_name,
    read_notify_reply,
)


def _b(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _name(o: NotifyOutcome) -> String:
    return notify_outcome_name(o.kind)


def test_the_body_byte_for_byte() raises:
    assert_equal(
        notice_json(Notice(String("job_failed"), String("A job failed")), False),
        '{"kind":"job_failed","title":"A job failed"}',
    )
    var people: List[NotifyPerson] = [NotifyPerson(String("https://iss.example"), String("p-1"))]
    var full = Notice(
        String("review_pending"),
        String("Waiting"),
        severity=String(SEVERITY_WARNING),
        body=String("review=r-7"),
        source_ref=String("review:r-7"),
        link=String("https://reviews.example/r-7"),
        dedupe_key=String("review_pending:r-7"),
        recipients=people^,
    )
    var want = String(
        '{"kind":"review_pending","severity":"warning","title":"Waiting",'
        '"body":"review=r-7","sourceRef":"review:r-7",'
        '"link":"https://reviews.example/r-7","dedupeKey":"review_pending:r-7",'
        '"recipients":[{"iss":"https://iss.example","sub":"p-1"}]'
    )
    assert_equal(notice_json(full, False), want + "}")
    assert_equal(notice_json(full, True), want + ',"resolve":true}')
    var two: List[NotifyPerson] = [
        NotifyPerson(String("i"), String("a")),
        NotifyPerson(String("i"), String("b")),
    ]
    assert_equal(
        notice_json(Notice(String("k"), String("t"), recipients=two^), False),
        '{"kind":"k","title":"t","recipients":[{"iss":"i","sub":"a"},{"iss":"i","sub":"b"}]}',
    )
    assert_equal(
        notice_json(Notice(String("k"), String("t"), recipients=List[NotifyPerson]()), False),
        '{"kind":"k","title":"t","recipients":[]}',
    )
    assert_equal(
        notice_json(Notice(String("k"), String('say "hi"\\\n') + chr(1)), False),
        '{"kind":"k","title":"say \\"hi\\"\\\\\\n\\u0001"}',
    )
    assert_equal(SEVERITY_INFO, "info")
    assert_equal(SEVERITY_ERROR, "error")
    assert_equal(SEVERITY_CRITICAL, "critical")
    print("  test_the_body_byte_for_byte PASS")


def test_each_answer_read() raises:
    var n = String('{"id":"env-1.n.9","state":"open"}')
    var o = read_notify_reply(201, _b('{"notification":' + n + ',"created":true}'), False)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(o.http_status, 201)
    assert_equal(o.notification_id, "env-1.n.9")
    assert_equal(o.code, "")
    assert_equal(o.detail, "")
    o = read_notify_reply(200, _b('{"notification":' + n + ',"created":false}'), False)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_REPEATED))
    assert_equal(o.notification_id, "env-1.n.9")
    o = read_notify_reply(200, _b('{"notification":null,"created":false}'), False)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_NO_RECIPIENTS))
    assert_equal(o.notification_id, "")
    o = read_notify_reply(200, _b('{"notification":' + n + "}"), True)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_RESOLVED))
    assert_equal(o.notification_id, "env-1.n.9")
    o = read_notify_reply(200, _b('{"notification":null}'), True)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_NOTHING_LIVE))
    assert_equal(o.http_status, 200)

    # Errors: the code and the message are kept.
    o = read_notify_reply(403, _b('{"code":"app_retired","message":"the app is retired"}'), False)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(o.http_status, 403)
    assert_equal(o.code, "app_retired")
    assert_equal(o.detail, "HTTP 403 app_retired: the app is retired")
    assert_equal(o.notification_id, "")
    o = read_notify_reply(422, _b('{"code":"unknown_kind"}'), False)
    assert_equal(o.detail, "HTTP 422 unknown_kind")
    o = read_notify_reply(500, _b('{"message":"boom"}'), False)
    assert_equal(o.code, "")
    assert_equal(o.detail, "HTTP 500: boom")
    o = read_notify_reply(502, _b('{"code":7,"message":["x"]}'), False)
    assert_equal(o.code, "", "a code that is not a string is not kept")
    assert_equal(o.detail, "HTTP 502")
    o = read_notify_reply(504, _b("<html>gateway</html>"), False)
    assert_equal(o.detail, "HTTP 504")
    o = read_notify_reply(503, _b('["not", "an object"]'), False)
    assert_equal(o.detail, "HTTP 503")
    o = read_notify_reply(199, _b("{}"), False)
    assert_equal(_name(o), notify_outcome_name(NOTIFY_FAILED), "199 is not a success")
    assert_equal(o.detail, "HTTP 199")
    o = read_notify_reply(300, _b("{}"), True)
    assert_equal(o.detail, "HTTP 300", "300 is not a success")

    # A 2xx that is not the service's reply.
    var unreadable = String(", a reply that is not the service's")
    var bad: List[String] = [
        String("not json"),
        String('"a string"'),
        String("{}"),
        String('{"notification":7,"created":true}'),
        String('{"notification":{"state":"open"},"created":true}'),
        String('{"notification":{"id":9},"created":true}'),
        String('{"notification":' + n + "}"),
        String('{"notification":' + n + ',"created":"yes"}'),
    ]
    for i in range(len(bad)):
        o = read_notify_reply(201, _b(bad[i]), False)
        assert_equal(_name(o), notify_outcome_name(NOTIFY_FAILED), bad[i])
        assert_equal(o.http_status, 201)
        assert_equal(o.detail, String("HTTP 201") + unreadable, bad[i])
    # A resolve needs no `created`; a resolve's 2xx without a notification is
    # unreadable too.
    o = read_notify_reply(299, _b('{"created":true}'), True)
    assert_equal(o.detail, String("HTTP 299") + unreadable)
    print("  test_each_answer_read PASS")


def test_the_names_and_the_line() raises:
    assert_equal(notify_outcome_name(NOTIFY_CREATED), "created")
    assert_equal(notify_outcome_name(NOTIFY_REPEATED), "repeated")
    assert_equal(notify_outcome_name(NOTIFY_NO_RECIPIENTS), "no_recipients")
    assert_equal(notify_outcome_name(NOTIFY_RESOLVED), "resolved")
    assert_equal(notify_outcome_name(NOTIFY_NOTHING_LIVE), "nothing_live")
    assert_equal(notify_outcome_name(NOTIFY_FAILED), "failed")
    assert_equal(notify_outcome_name(17), "unknown(17)")
    for k in range(5):
        assert_true(NotifyOutcome(k, 200, String(), String(), String()).ok(), notify_outcome_name(k))
    assert_false(NotifyOutcome.failed(0, String(), String("x")).ok())
    var keyed = Notice(String("job_failed"), String("Title"), dedupe_key=String("job_failed:j-1"))
    assert_equal(
        failure_line(String("publish"), keyed, String("HTTP 503")),
        "notify_client: publish of kind job_failed, key job_failed:j-1, failed: HTTP 503",
    )
    assert_equal(
        failure_line(String("resolve"), Notice(String("job_failed"), String("Title")), String("x")),
        "notify_client: resolve of kind job_failed, key none, failed: x",
    )
    # A newline in the service's message, a tab in a hand-built key and a DEL
    # in the kind cannot split the line or forge a second one.
    var odd = Notice(String("job") + chr(0x7F), String("Title"), dedupe_key=String("k:a\tb"))
    var line = failure_line(
        String("publish"), odd, String("HTTP 500: first\nnotify_client: forged caf") + chr(0xE9)
    )
    assert_equal(
        line,
        String(
            "notify_client: publish of kind job?, key k:a?b, failed:"
            " HTTP 500: first?notify_client: forged caf"
        ) + chr(0xE9),
    )
    print("  test_the_names_and_the_line PASS")


struct _NoTokens(TokenEndpointTransport, Movable):
    def __init__(out self):
        pass

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        raise Error("never asked")


def _refused(var e: NotifyEndpoint) raises -> String:
    var d = base64_url_decode_nopad("jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI")
    var tokens = ClientCredentialSource[_NoTokens](
        _NoTokens(),
        JwsSigner.es256(SecretValue(Span(d))),
        client_id="app-jobs",
        token_endpoint="https://issuer.example/token",
        assertion_audience="https://issuer.example",
        resource="https://notify.example",
        scope="",
    )
    try:
        var c = NotifyClient[KernelTcpConnector, _NoTokens](
            HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()), tokens^, e^
        )
        return String("<built for ") + c.endpoint().host + ">"
    except err:
        return String(err)


def test_the_endpoint() raises:
    assert_equal(NOTIFY_PATH, "/v1/notifications")
    var e = NotifyEndpoint.https(String("notify.example.com"), 443)
    assert_true(e.tls)
    var u = e.url()
    assert_true(u.is_https())
    assert_equal(u.authority(), "notify.example.com")
    assert_equal(u.request_target(), "/v1/notifications")
    var lb = NotifyEndpoint.loopback_plaintext(8123)
    assert_false(lb.tls)
    assert_equal(lb.host, "127.0.0.1")
    var lu = lb.url()
    assert_false(lu.is_https())
    assert_equal(lu.authority(), "127.0.0.1:8123")

    var msg = String()
    try:
        _ = NotifyEndpoint.https(String(""), 443)
    except err:
        msg = String(err)
    assert_equal(msg, "notify_client: the service host is empty")
    msg = String()
    try:
        _ = NotifyEndpoint.https(String("notify.example.com@evil"), 443)
    except err:
        msg = String(err)
    assert_equal(msg, "notify_client: the service host holds a byte outside [a-z0-9.-]")
    msg = String()
    try:
        _ = NotifyEndpoint.https(String("Notify.example.com"), 443)
    except err:
        msg = String(err)
    assert_equal(msg, "notify_client: the service host holds a byte outside [a-z0-9.-]")
    msg = String()
    try:
        _ = NotifyEndpoint.https(String("a-1.b"), 0)
    except err:
        msg = String(err)
    assert_equal(msg, "notify_client: the service port is 0")
    msg = String()
    try:
        _ = NotifyEndpoint.loopback_plaintext(0)
    except err:
        msg = String(err)
    assert_equal(msg, "notify_client: the service port is 0")

    # A plaintext endpoint built by hand for another host: refused when the
    # client is built, before any call.
    assert_equal(
        _refused(NotifyEndpoint(String("localhost"), 8123, False)),
        "notify_client: plain http is only for 127.0.0.1; the bearer token"
        " would cross the network in clear",
    )
    assert_equal(_refused(NotifyEndpoint.loopback_plaintext(8123)), "<built for 127.0.0.1>")
    print("  test_the_endpoint PASS")


def main() raises:
    test_the_body_byte_for_byte()
    test_each_answer_read()
    test_the_names_and_the_line()
    test_the_endpoint()
    print("PASS notify_client notice and reply")

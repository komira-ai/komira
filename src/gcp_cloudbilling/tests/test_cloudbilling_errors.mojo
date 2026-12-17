# A non-2xx answer to ListSkus raises through gcp_core's `gcp_status_error`:
# the error names the verb, the RPC, the HTTP status and the canonical code
# of the `google.rpc.Status` envelope, and counts bytes. It never repeats a
# byte of the body: a Cloud Billing error `message` can name the project and
# the service asked for, and each test checks for them.
#
# The envelopes are the errors a caller of ListSkus meets (the Cloud Billing
# API not enabled on the caller's project, a service id that names no
# service, the read quota spent) and a proxy's page that is not JSON,
# hand-written in the form the Cloud APIs error model documents. The
# connector is http_core's ScriptedConnector; no socket is used.
from std.testing import assert_equal, assert_false

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_cloudbilling.cloud_catalog import CloudCatalogClient, ListSkusRequest
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _envelope(code: Int, status: String, message: String) -> String:
    return (
        String('{"error":{"code":')
        + String(code)
        + ',"message":"'
        + message
        + '","status":"'
        + status
        + '"}}'
    )


def _raised(status_line: String, content_type: String, body: String) raises -> String:
    """The error ListSkus raises on the answer; fails if it returns."""
    var answer = _bytes(
        String("HTTP/1.1 ")
        + status_line
        + "\r\nContent-Type: "
        + content_type
        + "\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )
    var c = CloudCatalogClient[ScriptedConnector, StaticTokenSource](
        HttpClient[ScriptedConnector].with_defaults(
            ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(answer^))
        ),
        StaticTokenSource(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    try:
        _ = c.list_skus[_RT](
            decode_json[ListSkusRequest](
                '{"parent":"services/6F81-5844-456A","currencyCode":"USD"}'
            ),
            reactor,
        )
    except e:
        return String(e)
    raise Error("ListSkus returned on a non-2xx answer")


def _expected(head: String, message: String, body: String) -> String:
    return (
        head
        + ", error.message "
        + String(message.byte_length())
        + " bytes, body "
        + String(body.byte_length())
        + " bytes"
    )


def test_the_api_not_enabled_is_permission_denied() raises:
    var message = String(
        "Cloud Billing API has not been used in project private-project before"
        + " or it is disabled."
    )
    var body = _envelope(403, "PERMISSION_DENIED", message)
    var got = _raised("403 Forbidden", "application/json", body)
    assert_equal(
        got,
        _expected("GET ListSkus: HTTP 403, PERMISSION_DENIED (code 7)", message, body),
    )
    assert_false("private-project" in got)


def test_an_unknown_service_is_not_found() raises:
    var message = String("Service services/6F81-5844-456A was not found.")
    var body = _envelope(404, "NOT_FOUND", message)
    var got = _raised("404 Not Found", "application/json", body)
    assert_equal(
        got, _expected("GET ListSkus: HTTP 404, NOT_FOUND (code 5)", message, body)
    )
    assert_false("6F81" in got)


def test_a_spent_quota_is_resource_exhausted() raises:
    var message = String("Quota exceeded for quota metric 'Read requests'.")
    var body = _envelope(429, "RESOURCE_EXHAUSTED", message)
    var got = _raised("429 Too Many Requests", "application/json", body)
    assert_equal(
        got,
        _expected("GET ListSkus: HTTP 429, RESOURCE_EXHAUSTED (code 8)", message, body),
    )
    assert_false("Read requests" in got)


def test_a_page_that_is_not_json_is_counted_not_quoted() raises:
    var body = String("<html><body>upstream connect error</body></html>")
    var got = _raised("502 Bad Gateway", "text/html", body)
    assert_equal(
        got,
        String("GET ListSkus: HTTP 502, UNAVAILABLE (code 14), ")
        + "body is not a JSON document, body "
        + String(body.byte_length())
        + " bytes",
    )


def main() raises:
    test_the_api_not_enabled_is_permission_denied()
    test_an_unknown_service_is_not_found()
    test_a_spent_quota_is_resource_exhausted()
    test_a_page_that_is_not_json_is_counted_not_quoted()
    print("OK")

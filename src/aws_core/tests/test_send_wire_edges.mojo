# =============================================================================
# aws_core/tests/test_send_wire_edges.mojo
# =============================================================================
#
# The transport half of a send at the edges test_aws_send does not reach:
# every HTTP method an AWS operation uses mapped to http_client's,
# an unknown one refused; the request URL of an IPv6-literal host (no
# brackets, which http_client's Url holds bare); a request sent
# over the restXml echo (method, target and an escaped header back in the
# <Error> answer); an error body with leading XML whitespace read as XML;
# the echo stream's own IoStream surface (unread replays, no fd); and the
# free `send_sigv4_signed_request` on the caller's reactor: through a
# connector factory, a transport's HTTP client built from the config it is
# given, and three sends to every service, DynamoDB included.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from http_client.client import HttpClientConfig
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import TRANSPORT_KIND_KERNEL_TCP
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

from aws_core import (
    AWS_ECHO_CODE,
    AwsConnectorTransport,
    AwsCredential,
    AwsEchoConnector,
    AwsEchoStream,
    AwsEndpoint,
    AwsRetryQuota,
    CredentialHttpRequest,
    Header,
    HttpResult,
    aws_response_error_code,
    aws_xml_error_info,
    send_sigv4_signed_request,
)
from aws_core.aws_send import _http_method, _url_of


comptime _RT = BlockingRuntime[NoopSink]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def test_methods() raises:
    assert_equal(_http_method("GET").code, HttpMethod.get().code)
    assert_equal(_http_method("PUT").code, HttpMethod.put().code)
    assert_equal(_http_method("POST").code, HttpMethod.post().code)
    assert_equal(_http_method("DELETE").code, HttpMethod.delete().code)
    assert_equal(_http_method("HEAD").code, HttpMethod.head().code)
    assert_equal(_http_method("PATCH").code, HttpMethod.patch().code)
    assert_equal(_http_method("OPTIONS").code, HttpMethod.options().code)
    # Seven distinct codes: no two methods share one.
    var codes = List[Int]()
    for m in ["GET", "PUT", "POST", "DELETE", "HEAD", "PATCH", "OPTIONS"]:
        var c = Int(_http_method(m).code)
        for k in range(len(codes)):
            assert_true(codes[k] != c, "two methods share a code: " + m)
        codes.append(c)
    for bad in ["TRACE", "get", ""]:
        try:
            _ = _http_method(bad)
            raise Error("method accepted: " + bad)
        except e:
            assert_equal(
                String(e), "an AWS request method is not one HTTP sends: " + bad
            )


def test_url_of_ipv6_host() raises:
    var u = _url_of(CredentialHttpRequest("GET", "http", "[::1]", 8080, "/p?q=1"))
    assert_equal(u.host, "::1")
    assert_equal(u.port, UInt16(8080))
    assert_equal(u.path, "/p")
    assert_equal(u.query, "q=1")
    var v = _url_of(CredentialHttpRequest("GET", "https", "example.com", 443, "/"))
    assert_equal(v.host, "example.com")
    assert_equal(v.query, "")


def test_xml_echo() raises:
    var t = AwsConnectorTransport[AwsEchoConnector](AwsEchoConnector.xml())
    var req = CredentialHttpRequest("DELETE", "http", "127.0.0.1", 9000, "/k?x=1")
    req.headers.append(Header(String("Host"), String("127.0.0.1:9000")))
    req.headers.append(Header(String("X-Probe"), String("a<b&c>")))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var res = t.send[_RT](req, rt.reactor())
    assert_equal(res.status, 400)
    assert_equal(res.header(String("content-type")), "application/xml")
    # The XML reading: the code is the echo's, the message the request head
    # with '<', '&' and '>' escaped on the wire and read back as text.
    assert_equal(aws_response_error_code(res), AWS_ECHO_CODE)
    var msg = aws_xml_error_info(res.status, res.body, String("")).message
    assert_true(msg.startswith("DELETE /k?x=1 HTTP/1.1 | "), msg)
    assert_true(msg.find("a<b&c>").or_else(-1) >= 0, msg)
    var c = AwsEchoConnector.xml()
    assert_equal(Int(c.transport_kind()), Int(TRANSPORT_KIND_KERNEL_TCP))
    assert_true(not c.is_tls())


def test_error_code_after_whitespace() raises:
    # XML whitespace (SP, TAB, LF, CR) before '<' still reads as XML.
    var res = HttpResult(400, _bytes(" \t\r\n<Error><Code>Busy</Code></Error>"))
    assert_equal(aws_response_error_code(res), "Busy")
    var json = HttpResult(400, _bytes(' {"__type":"Busy"}'))
    assert_equal(aws_response_error_code(json), "Busy")


def test_echo_stream_surface() raises:
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    var s = AwsEchoStream(False)
    assert_equal(Int(s.fd()), -1)
    var head = _bytes("GET / HTTP/1.1\r\nHost: h\r\n\r\n")
    var w = s.try_write[PerCoreAsyncRuntime[NoopSink]](reactor, Span(head))
    assert_true(w.is_ready())
    var buf = Array[UInt8, 8](fill=UInt8(0))
    var r = s.try_read[PerCoreAsyncRuntime[NoopSink]](reactor=reactor, dst=Span[UInt8](buf))
    assert_equal(r.n_bytes(), Int64(8))
    var first = String("")
    for i in range(8):
        first += chr(Int(buf[i]))
    assert_equal(first, "HTTP/1.1")
    # Pushed back, the same bytes are read again, then the rest follows.
    var back = List[UInt8]()
    for i in range(8):
        back.append(buf[i])
    s.unread(Span(back))
    var buf2 = Array[UInt8, 8](fill=UInt8(0))
    var r2 = s.try_read[PerCoreAsyncRuntime[NoopSink]](reactor=reactor, dst=Span[UInt8](buf2))
    assert_equal(r2.n_bytes(), Int64(8))
    var again = String("")
    for i in range(8):
        again += chr(Int(buf2[i]))
    assert_equal(again, "HTTP/1.1")
    var r3 = s.try_read[PerCoreAsyncRuntime[NoopSink]](reactor=reactor, dst=Span[UInt8](buf2))
    assert_equal(r3.n_bytes(), Int64(8))
    assert_equal(chr(Int(buf2[0])) + chr(Int(buf2[1])) + chr(Int(buf2[2])), " 40")


def _cred() -> AwsCredential:
    return AwsCredential(
        String("AKIDEXAMPLE"),
        String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
        String(""),
    )


def _endpoint() raises -> AwsEndpoint:
    return AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("test"))


def _response(
    status: Int, reason: String, body: String, extra: String = ""
) -> ScriptedStream:
    """A scripted server answer, closing the connection after it."""
    var head = (
        String("HTTP/1.1 ")
        + String(status)
        + " "
        + reason
        + "\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n"
        + extra
        + "\r\n"
    )
    return ScriptedStream.from_read_script(_bytes(head + body))


def _mk_ok() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _response(200, "OK", "{}", "x-amzn-RequestId: r-1\r\n")
    )


def test_the_free_send_through_a_factory() raises:
    var extra = List[Header]()
    extra.append(Header(String("X-Amz-Target"), String("AmazonSQS.ListQueues")))
    var quota = AwsRetryQuota()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var res = send_sigv4_signed_request[_RT](
        _mk_ok,
        HttpClientConfig.defaults(),
        quota,
        String("POST"),
        _cred(),
        String("us-east-1"),
        String("sqs"),
        _endpoint(),
        String("/"),
        String("application/x-amz-json-1.0"),
        _bytes(String("{}")),
        extra^,
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    assert_equal(res.header(String("x-amzn-RequestId")), "r-1")
    assert_equal(quota.available(), 500)


def test_the_transport_builds_its_client_from_the_callers_config() raises:
    # The two-argument transport builds its HTTP client from the config it
    # is given; the one-argument one from the defaults.
    var cfg = HttpClientConfig.for_serving_ceiling(4_500_000)
    var t = AwsConnectorTransport[ScriptedConnector](cfg, _mk_ok())
    assert_equal(t.http_config().context_ceiling_us, 4_500_000)
    assert_true(t.http_config().budget_was_clamped())
    var d = AwsConnectorTransport[ScriptedConnector](_mk_ok())
    assert_equal(d.http_config().context_ceiling_us, 0)
    assert_false(d.http_config().budget_was_clamped())


def _mk_five_500s() raises -> ScriptedConnector:
    """Five 500s, the n-th one's body `n`, so a caller reads which send's
    answer it was given."""
    var c = ScriptedConnector.with_stream(_response(500, "Internal Server Error", "1"))
    for n in range(2, 6):
        c.arm_next(_response(500, "Internal Server Error", String(n)))
    return c^


def _free_send_of(service: String) raises -> HttpResult:
    var quota = AwsRetryQuota()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    return send_sigv4_signed_request[_RT](
        _mk_five_500s,
        HttpClientConfig.defaults(),
        quota,
        String("POST"),
        _cred(),
        String("us-east-1"),
        service,
        _endpoint(),
        String("/"),
        String("application/x-amz-json-1.0"),
        _bytes(String("{}")),
        List[Header](),
        rt.reactor(),
    )


def test_the_free_send_makes_three_attempts() raises:
    # botocore's default `DEFAULT_MAX_ATTEMPTS` for every service: its
    # `_SERVICE_MAX_ATTEMPTS` (four for DynamoDB) is read only behind the
    # off-by-default `NEW_RETRIES_ENABLED`. The last answer is returned.
    var ddb = _free_send_of(String("dynamodb"))
    assert_equal(ddb.status, 500)
    assert_equal(String(unsafe_from_utf8=Span(ddb.body)), "3")
    var sqs = _free_send_of(String("sqs"))
    assert_equal(sqs.status, 500)
    assert_equal(String(unsafe_from_utf8=Span(sqs.body)), "3")


def main() raises:
    var failed = 0
    try:
        test_methods()
    except e:
        print("FAIL test_methods:", e)
        failed += 1
    try:
        test_url_of_ipv6_host()
    except e:
        print("FAIL test_url_of_ipv6_host:", e)
        failed += 1
    try:
        test_xml_echo()
    except e:
        print("FAIL test_xml_echo:", e)
        failed += 1
    try:
        test_error_code_after_whitespace()
    except e:
        print("FAIL test_error_code_after_whitespace:", e)
        failed += 1
    try:
        test_echo_stream_surface()
    except e:
        print("FAIL test_echo_stream_surface:", e)
        failed += 1
    try:
        test_the_free_send_through_a_factory()
    except e:
        print("FAIL test_the_free_send_through_a_factory:", e)
        failed += 1
    try:
        test_the_transport_builds_its_client_from_the_callers_config()
    except e:
        print("FAIL test_the_transport_builds_its_client_from_the_callers_config:", e)
        failed += 1
    try:
        test_the_free_send_makes_three_attempts()
    except e:
        print("FAIL test_the_free_send_makes_three_attempts:", e)
        failed += 1
    if failed > 0:
        raise Error(String(failed) + " test(s) failed")
    print("OK")

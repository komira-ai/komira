# =============================================================================
# aws_core/tests/test_aws_send_outcome.mojo
# =============================================================================
#
# How far a request got, as the transports report it from what their HTTP
# client recorded (`HttpClient.last_send_outcome`), never from an error's
# text. `AwsConnectorTransport.request_outcome` folds every attempt since
# `begin_request`: a stall anywhere is STALLED, an answer (or a failure the
# client does not record) anywhere means the request may have reached the
# service, and only a request no attempt of which reached it is
# CONNECT_FAILED or URL_INVALID. `AwsStreamingTransport.last_outcome` is
# the one attempt's.
#
# Every connector is http_core's ScriptedConnector, no socket; the stall rows
# read their deadline from a manual clock the stuck stream moves.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsConnectorTransport, AwsStreamingTransport, CredentialHttpRequest
from http_client.body import EmptyBody
from http_client.client import HttpClientConfig
from http_client.error import (
    HTTP_ERROR_CONNECT_FAILED,
    HTTP_ERROR_NONE,
    HTTP_ERROR_STALLED,
    HTTP_ERROR_URL_INVALID,
)
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime _BUDGET_US: Int = 150_000
comptime _STEP_US: Int = 10_000
comptime _RT = BlockingRuntime[NoopSink]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _config() -> HttpClientConfig:
    var c = HttpClientConfig.defaults()
    c.request_timeout_us = _BUDGET_US
    return c


def _req(scheme: String = "http", method: String = "GET") -> CredentialHttpRequest:
    return CredentialHttpRequest(method, scheme, String("127.0.0.1"), 9000, String("/k"))


def _answer(status: Int, reason: String) -> ScriptedStream:
    return ScriptedStream.from_read_script(
        _bytes(String("HTTP/1.1 ") + String(status) + " " + reason + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    )


def _stuck(clock: ArcPointer[Int]) -> ScriptedStream:
    var s = ScriptedStream.empty()
    s.queue_read_pending(50_000_000)
    s.advance_clock_on_read(clock, _STEP_US)
    return s^


def _buffered(var c: ScriptedConnector, clock: ArcPointer[Int]) raises -> AwsConnectorTransport[ScriptedConnector]:
    var t = AwsConnectorTransport[ScriptedConnector](_config(), c^)
    t.set_test_clock(clock)
    return t^


def _fails(mut t: AwsConnectorTransport[ScriptedConnector], req: CredentialHttpRequest) raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    try:
        _ = t.send[_RT](req, rt.reactor())
    except:
        return
    raise Error("the send was answered")


def test_every_attempt_refused_is_connect_failed() raises:
    var t = _buffered(ScriptedConnector(), ArcPointer[Int](0))
    t.begin_request()
    assert_equal(t.request_outcome(), HTTP_ERROR_NONE)
    _fails(t, _req())
    _fails(t, _req())
    assert_equal(t.request_outcome(), HTTP_ERROR_CONNECT_FAILED)
    # The next request starts again.
    t.begin_request()
    assert_equal(t.request_outcome(), HTTP_ERROR_NONE)


def test_an_answered_attempt_then_a_refused_one_may_have_reached() raises:
    var t = _buffered(ScriptedConnector.with_stream(_answer(503, "Slow Down")), ArcPointer[Int](0))
    t.begin_request()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    assert_equal(t.send[_RT](_req(), rt.reactor()).status, 503)
    _fails(t, _req())
    assert_equal(t.request_outcome(), HTTP_ERROR_NONE)


def test_a_stall_on_any_attempt_is_stalled() raises:
    var clock = ArcPointer[Int](1_000_000_000)
    var stall_first = _buffered(ScriptedConnector.with_stream(_stuck(clock)), clock)
    stall_first.begin_request()
    _fails(stall_first, _req())
    assert_equal(stall_first.request_outcome(), HTTP_ERROR_STALLED)
    _fails(stall_first, _req())
    assert_equal(stall_first.request_outcome(), HTTP_ERROR_STALLED)

    var c = ScriptedConnector()
    c.arm_connect_error(111)
    c.arm_next(_stuck(clock))
    var refused_first = _buffered(c^, clock)
    refused_first.begin_request()
    _fails(refused_first, _req())
    assert_equal(refused_first.request_outcome(), HTTP_ERROR_CONNECT_FAILED)
    _fails(refused_first, _req())
    assert_equal(refused_first.request_outcome(), HTTP_ERROR_STALLED)


def test_a_refused_url_is_url_invalid() raises:
    var t = _buffered(ScriptedConnector(), ArcPointer[Int](0))
    t.begin_request()
    _fails(t, _req("https"))
    assert_equal(t.request_outcome(), HTTP_ERROR_URL_INVALID)


def test_a_request_refused_before_the_client_sends_it_may_have_reached() raises:
    """A method HTTP does not send is refused before the client: nothing it
    recorded for an earlier attempt is read for it."""
    var t = _buffered(ScriptedConnector(), ArcPointer[Int](0))
    t.begin_request()
    _fails(t, _req())
    _fails(t, _req(method="BREW"))
    assert_equal(t.request_outcome(), HTTP_ERROR_NONE)


def _streaming(var c: ScriptedConnector, clock: ArcPointer[Int]) raises -> AwsStreamingTransport[ScriptedConnector]:
    var t = AwsStreamingTransport[ScriptedConnector](_config(), c^)
    t.set_test_clock(clock)
    return t^


def _stream_fails(mut t: AwsStreamingTransport[ScriptedConnector], req: CredentialHttpRequest) raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    try:
        _ = t.send[_RT](req, EmptyBody.new(), rt.reactor())
    except:
        return
    raise Error("the streamed send was answered")


def test_the_streaming_transport_reports_its_one_attempt() raises:
    var clock = ArcPointer[Int](1_000_000_000)
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    c.arm_next(_stuck(clock))
    # An error answer whose body is cut short: answered, so not recorded.
    c.arm_next(
        ScriptedStream.from_read_script(_bytes("HTTP/1.1 500 Internal\r\nContent-Length: 10\r\nConnection: close\r\n\r\n01"))
    )
    var t = _streaming(c^, clock)
    assert_equal(t.last_outcome(), HTTP_ERROR_NONE)
    _stream_fails(t, _req())
    assert_equal(t.last_outcome(), HTTP_ERROR_CONNECT_FAILED)
    _stream_fails(t, _req())
    assert_equal(t.last_outcome(), HTTP_ERROR_STALLED)
    _stream_fails(t, _req())
    assert_equal(t.last_outcome(), HTTP_ERROR_NONE)
    # A request the transport refuses before its client starts afresh.
    _stream_fails(t, _req())
    assert_equal(t.last_outcome(), HTTP_ERROR_CONNECT_FAILED)
    var with_bytes = _req()
    with_bytes.body = _bytes("x")
    _stream_fails(t, with_bytes)
    assert_equal(t.last_outcome(), HTTP_ERROR_NONE)


def main() raises:
    test_every_attempt_refused_is_connect_failed()
    test_an_answered_attempt_then_a_refused_one_may_have_reached()
    test_a_stall_on_any_attempt_is_stalled()
    test_a_refused_url_is_url_invalid()
    test_a_request_refused_before_the_client_sends_it_may_have_reached()
    test_the_streaming_transport_reports_its_one_attempt()
    print("OK")

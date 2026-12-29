# =============================================================================
# http_client/tests/test_send_outcome.mojo
#   `HttpClient.last_send_outcome`: how far the last `send` or
#   `send_buffered` got, recorded by where it failed, never read from text.
# =============================================================================
#
# CONNECT_FAILED: the dial raised (here a refused connect, and a connector
# with nothing armed). URL_INVALID: the URL's scheme did not match the
# connector. STALLED: the request went out and the deadline passed with no
# byte of an answer, on a fresh connection and on a reused keepalive one.
# NONE: a success, an answer whose head came in part before the deadline, a
# 1xx then the deadline (both raise the same `HttpError[TIMEOUT]` text as a
# stall), and a peer that closed before answering. Each send starts at NONE.
#
# Every connector is a ScriptedConnector, no socket. The deadline rows read
# a manual clock (`set_test_clock`) the stuck stream moves a fixed step on
# every read it leaves pending; nothing reads the real clock.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.runtime import PerCoreAsyncRuntime

from http_client.body import EmptyBody
from http_client.client import HttpClient, build_get_request
from http_client.error import (
    HTTP_ERROR_CONNECT_FAILED,
    HTTP_ERROR_NONE,
    HTTP_ERROR_STALLED,
    HTTP_ERROR_URL_INVALID,
    HttpError,
)
from http_client.header_map import HeaderMap
from http_client.service import ClientRequest
from http_client.url import Url
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime _RT = PerCoreAsyncRuntime[NoopSink]
comptime _BUDGET_US: Int = 150_000
comptime _STEP_US: Int = 10_000
comptime _DEADLINE = "HttpError[TIMEOUT]: request deadline exceeded"


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _client(var c: ScriptedConnector, clock: ArcPointer[Int]) -> HttpClient[ScriptedConnector]:
    var client = HttpClient[ScriptedConnector].with_request_timeout_us(c^, _BUDGET_US)
    client.set_test_clock(clock)
    return client^


def _get(url: String = "http://127.0.0.1:8080/k") raises -> ClientRequest[EmptyBody]:
    return build_get_request(Url.parse(url), HeaderMap())


def _silent_after(text: String, clock: ArcPointer[Int]) -> ScriptedStream:
    """`text`, then a peer that holds the connection and sends nothing."""
    var s = ScriptedStream.from_read_script(_bytes(text))
    s.set_pending_after_script(50_000_000)
    s.advance_clock_on_read(clock, _STEP_US)
    return s^


def _buffered_error(mut client: HttpClient[ScriptedConnector], url: String = "http://127.0.0.1:8080/k") raises -> String:
    var reactor = _reactor()
    try:
        _ = client.send_buffered[_RT](_get(url)^, reactor)
    except e:
        return String(e)
    raise Error("send_buffered was answered")


def _streamed_error(mut client: HttpClient[ScriptedConnector], url: String = "http://127.0.0.1:8080/k") raises -> String:
    var reactor = _reactor()
    try:
        _ = client.send[_RT](_get(url)^, reactor)
    except e:
        return String(e)
    raise Error("send was answered")


def test_a_failed_dial_records_connect_failed() raises:
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    var client = _client(c^, ArcPointer[Int](0))
    _ = _buffered_error(client)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_CONNECT_FAILED)
    # Nothing armed: the dial raises text that names no kind.
    var e = _streamed_error(client)
    assert_true(e.startswith("ScriptedConnector.connect: "), e)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_CONNECT_FAILED)


def test_a_url_the_connector_cannot_dial_records_url_invalid() raises:
    var client = _client(ScriptedConnector(), ArcPointer[Int](0))
    _ = _buffered_error(client, "https://127.0.0.1:8443/k")
    assert_equal(client.last_send_outcome(), HTTP_ERROR_URL_INVALID)
    _ = _streamed_error(client, "https://127.0.0.1:8443/k")
    assert_equal(client.last_send_outcome(), HTTP_ERROR_URL_INVALID)


def test_no_byte_of_an_answer_by_the_deadline_records_stalled() raises:
    var clock = ArcPointer[Int](1_000_000_000)
    var c = ScriptedConnector()
    c.arm_next(_silent_after("", clock))
    c.arm_next(_silent_after("", clock))
    var client = _client(c^, clock)
    var e = _buffered_error(client)
    assert_true(e.startswith(_DEADLINE), e)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_STALLED)
    var s = _streamed_error(client)
    assert_true(s.startswith(_DEADLINE), s)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_STALLED)


def test_a_reused_connection_that_goes_silent_records_stalled() raises:
    """One keepalive answer, then the same connection says nothing to the
    second request (the cached-connection arm of `send_buffered`)."""
    var clock = ArcPointer[Int](1_000_000_000)
    var stream = _silent_after("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", clock)
    var client = _client(ScriptedConnector.with_stream(stream^), clock)
    var reactor = _reactor()
    var first = client.send_buffered[_RT](_get()^, reactor)
    assert_equal(Int(first.status), 200)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
    var e = _buffered_error(client)
    assert_true(e.startswith(_DEADLINE), e)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_STALLED)


def test_any_byte_of_an_answer_before_the_deadline_records_nothing() raises:
    """The same TIMEOUT text as a stall: part of a head, or a 1xx."""
    var clock = ArcPointer[Int](1_000_000_000)
    var c = ScriptedConnector()
    c.arm_next(_silent_after("HTTP/1.1 200 OK\r\nContent-", clock))
    c.arm_next(_silent_after("HTTP/1.1 100 Continue\r\n\r\n", clock))
    c.arm_next(_silent_after("HTTP/1.1 200 OK\r\nContent-", clock))
    var client = _client(c^, clock)
    var half = _buffered_error(client)
    assert_true(half.startswith(_DEADLINE), half)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
    var interim = _buffered_error(client)
    assert_true(interim.startswith(_DEADLINE), interim)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
    var streamed = _streamed_error(client)
    assert_true(streamed.startswith(_DEADLINE), streamed)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)


def test_a_peer_that_closes_before_answering_records_nothing() raises:
    var client = _client(ScriptedConnector.with_stream(ScriptedStream.empty()), ArcPointer[Int](0))
    var e = _streamed_error(client)
    assert_true(e.startswith("HttpError[RETRYABLE_TRANSPORT]"), e)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)


def test_each_send_starts_at_none() raises:
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    c.arm_next(ScriptedStream.from_read_script(_bytes("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")))
    c.arm_next(ScriptedStream.from_read_script(_bytes("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")))
    var client = _client(c^, ArcPointer[Int](0))
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
    _ = _buffered_error(client)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_CONNECT_FAILED)
    var reactor = _reactor()
    var ok = client.send_buffered[_RT](_get()^, reactor)
    assert_equal(Int(ok.status), 200)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
    _ = _streamed_error(client, "https://127.0.0.1:8443/k")
    var streamed = client.send[_RT](_get()^, reactor)
    assert_equal(Int(streamed.status), 204)
    assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)


def test_the_stalled_kind_has_a_name() raises:
    assert_equal(HttpError(HTTP_ERROR_STALLED, String("")).kind_name(), "STALLED")
    assert_equal(Int(HTTP_ERROR_STALLED), 74)


def main() raises:
    test_a_failed_dial_records_connect_failed()
    test_a_url_the_connector_cannot_dial_records_url_invalid()
    test_no_byte_of_an_answer_by_the_deadline_records_stalled()
    test_a_reused_connection_that_goes_silent_records_stalled()
    test_any_byte_of_an_answer_before_the_deadline_records_nothing()
    test_a_peer_that_closes_before_answering_records_nothing()
    test_each_send_starts_at_none()
    test_the_stalled_kind_has_a_name()
    print("OK")

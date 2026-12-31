# A request that got no answer is named by how far it got (errors.mojo,
# `s3_send_error`): NOT_SENT when it never reached a store (the dial failed,
# the URL was refused, no credential could be had), STALLED when it was sent
# and no byte of an answer came within the request timeout, TRANSPORT for
# everything else (an answer cut short, a peer that closed before
# answering). Each row runs the buffered verbs (S3Store, retried) and the
# streamed ones (S3Streams, sent once).
#
# The kind comes from where the HTTP client failed, never from the error's
# text: the streamed deadline rows raise the same `HttpError[TIMEOUT]` text,
# and only the one with no byte of an answer is STALLED.
#
# No row reads a real clock: a stuck server moves a manual clock a fixed
# step on every read it leaves pending, and the store and the streams read
# their deadline from that clock (`set_test_clock`). Every connector is a
# ScriptedConnector but the closed-port row's, which dials a loopback port
# that was bound and closed (port 0: the kernel picks it).

from std.ffi import _Global
from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_setup import inet_loopback_be
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener
from aws_core import AwsCredential, AwsCredsSource, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from http_client.error import (
    HTTP_ERROR_CONNECT_FAILED,
    HTTP_ERROR_NONE,
    HTTP_ERROR_STALLED,
    HTTP_ERROR_TIMEOUT,
    HTTP_ERROR_URL_INVALID,
)
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from objectstore.refined_store import ChunkSink, ChunkSource
from objectstore.types import (
    STORE_ERR_NOT_SENT,
    STORE_ERR_STALLED,
    STORE_ERR_TRANSPORT,
    StoreError,
    WritePrecondition,
)
from objectstore_s3 import (
    AddressingStyle,
    S3Config,
    S3StreamConfig,
    S3Store,
    S3Streams,
    store_error_kind_from_message,
    store_error_kind_name,
)
from objectstore_s3.errors import s3_send_kind
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


comptime _Store = S3Store[_RT, ScriptedConnector, StaticCredsSource, FixedClock]
comptime _Streams = S3Streams[_RT, ScriptedConnector, FixedClock]
comptime _NoCredStore = S3Store[_RT, ScriptedConnector, _NoCreds, FixedClock]
comptime _TcpStore = S3Store[_RT, KernelTcpConnector, StaticCredsSource, FixedClock]
comptime _TcpStreams = S3Streams[_RT, KernelTcpConnector, FixedClock]

comptime _BUDGET_US: Int = 150_000
"""The request timeout of the deadline rows (150 ms)."""

comptime _STEP_US: Int = 10_000
"""How far the manual clock moves on each read left pending (10 ms)."""

comptime _CLOCK_START_US: Int = 1_000_000_000

comptime _ENDPOINT = "http://127.0.0.1:9000"


def _new_clock_cell() -> ArcPointer[Int]:
    return ArcPointer[Int](_CLOCK_START_US)


comptime _Clock = _Global["komira_objectstore_s3_test_send_error_kinds_clock", _new_clock_cell]
"""The manual clock of the deadline rows. A store's connector factory is a
thin function that keeps no state, so the one cell its streams advance and
the store reads lives in the process, where both reach it."""


def _clock() raises -> ArcPointer[Int]:
    return _Clock.get_or_create_ptr()[].copy()


def _config(endpoint: String = _ENDPOINT) raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint=endpoint,
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=3,
            deadline_ms=Int64(60_000),
        ),
        streams=S3StreamConfig(piece_bytes=_MIB, read_pieces=2, part_pieces=5),
    )


def _http() -> HttpClientConfig:
    var cfg = HttpClientConfig.defaults()
    cfg.request_timeout_us = _BUDGET_US
    return cfg


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


struct _NoCreds(AwsCredsSource, Movable):
    """A credential source that has none."""

    def __init__(out self):
        pass

    def credentials(mut self) raises -> AwsCredential:
        raise Error("no credential is configured")


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _raw(text: String) -> ScriptedStream:
    return ScriptedStream.from_read_script(_bytes(text))


def _stuck() raises -> ScriptedStream:
    """A server that takes the connection and sends nothing."""
    var s = ScriptedStream.empty()
    s.queue_read_pending(50_000_000)
    s.advance_clock_on_read(_clock(), _STEP_US)
    return s^


def _half_head() raises -> ScriptedStream:
    """A server that sends part of an answer's head, then nothing."""
    var s = _raw("HTTP/1.1 200 OK\r\nContent-")
    s.set_pending_after_script(50_000_000)
    s.advance_clock_on_read(_clock(), _STEP_US)
    return s^


def _cut_body() -> ScriptedStream:
    """An answer whose body ends after 4 of its 10 bytes."""
    return _raw("HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\n0123")


# ---- the connectors a store's factory makes ----------------------------------


def _mk_unarmed() raises -> ScriptedConnector:
    """A connector whose every dial raises (nothing is armed)."""
    return ScriptedConnector()


def _mk_refused() raises -> ScriptedConnector:
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    return c^


def _mk_stuck() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(_stuck())


def _mk_half_head() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(_half_head())


def _mk_cut() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(_cut_body())


def _mk_503_then_unarmed() raises -> ScriptedConnector:
    """A 503 (retried), then dials that fail: one attempt was answered."""
    return ScriptedConnector.with_stream(
        _raw("HTTP/1.1 503 Slow Down\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    )


def _mk_tcp() raises -> KernelTcpConnector:
    return KernelTcpConnector.new()


# ---- one verb, its error ----------------------------------------------------


struct _Sink(ChunkSink, Movable):
    def __init__(out self):
        pass

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        pass


struct _Zeros(ChunkSource, Movable):
    var left: Int

    def __init__(out self, n: Int):
        self.left = n

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(len(dst), self.left)
        for i in range(n):
            dst[i] = 0
        self.left -= n
        return n


def _head_error(mut store: _Store) raises -> String:
    _clock()[] = _CLOCK_START_US
    store.set_test_clock(_clock())
    try:
        _ = store.head("b", "k")
    except e:
        return String(e)
    raise Error("the HEAD was answered")


def _store(mk: def () raises thin -> ScriptedConnector) raises -> _Store:
    return _Store(_config(), mk, _reactor(), _http(), _creds(), FixedClock(_T0))


def _signer() raises -> _Store:
    return _store(_mk_unarmed)


def _streams(var c: ScriptedConnector, endpoint: String = _ENDPOINT) raises -> _Streams:
    var s = _Streams(_config(endpoint), _http(), c^, _reactor(), FixedClock(_T0))
    _clock()[] = _CLOCK_START_US
    s.set_test_clock(_clock())
    return s^


def _get_error(var c: ScriptedConnector, endpoint: String = _ENDPOINT) raises -> String:
    var store = _signer()
    var streams = _streams(c^, endpoint)
    var sink = _Sink()
    try:
        _ = streams.get(store, "b", "k", None, 4096, sink)
    except e:
        return String(e)
    raise Error("the GET was answered")


def _put_error(var c: ScriptedConnector) raises -> String:
    var store = _signer()
    var streams = _streams(c^)
    var body = _Zeros(3)
    try:
        _ = streams.put(store, "b", "k", WritePrecondition.none(), 1 << 16, body)
    except e:
        return String(e)
    raise Error("the PUT was answered")


def _assert_kind(msg: String, kind: UInt8, prefix: String) raises:
    assert_equal(StoreError.kind_of(msg), kind, msg)
    assert_true(msg.startswith(prefix), msg)


# ---- NOT_SENT -----------------------------------------------------------------


def test_a_connect_to_a_closed_loopback_port_is_not_sent() raises:
    var listener = TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(1))
    var endpoint = String("http://127.0.0.1:") + String(Int(listener.local_port()))
    _ = listener^
    var store = _TcpStore(_config(endpoint), _mk_tcp, _reactor(), _http(), _creds(), FixedClock(_T0))
    try:
        _ = store.head("b", "k")
        raise Error("a HEAD to a closed port was answered")
    except e:
        _assert_kind(String(e), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] HEAD s3://b/k: ")
    var streams = _TcpStreams(_config(endpoint), _http(), KernelTcpConnector.new(), _reactor(), FixedClock(_T0))
    var sink = _Sink()
    try:
        _ = streams.get(store, "b", "k", None, 4096, sink)
        raise Error("a GET to a closed port was answered")
    except e:
        _assert_kind(String(e), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] GetObject s3://b/k: ")


def test_a_refused_or_failed_dial_is_not_sent() raises:
    var refused = _store(_mk_refused)
    _assert_kind(_head_error(refused), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] HEAD s3://b/k: ")
    var unarmed = _store(_mk_unarmed)
    _assert_kind(_head_error(unarmed), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] HEAD s3://b/k: ")
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    _assert_kind(_get_error(c^), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] GetObject s3://b/k: ")
    _assert_kind(_put_error(ScriptedConnector()), STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] PutObject s3://b/k: ")


def test_a_url_the_connector_cannot_dial_is_not_sent() raises:
    """An https:// endpoint over a plaintext connector is refused before a
    dial."""
    var e = _get_error(ScriptedConnector(), "https://127.0.0.1:9000")
    _assert_kind(e, STORE_ERR_NOT_SENT, "StoreError[NOT_SENT] GetObject s3://b/k: ")


def test_no_credential_is_not_sent_and_dials_nothing() raises:
    """The connector raises on any dial; the exact message is the credential
    source's refusal, so nothing was dialed."""
    var store = _NoCredStore(_config(), _mk_unarmed, _reactor(), _http(), _NoCreds(), FixedClock(_T0))
    var want = "StoreError[NOT_SENT] no credential for s3://b: no credential is configured"
    try:
        _ = store.head("b", "k")
        raise Error("a HEAD with no credential was answered")
    except e:
        assert_equal(String(e), want)
    var streams = _streams(ScriptedConnector())
    var sink = _Sink()
    try:
        _ = streams.get(store, "b", "k", None, 4096, sink)
        raise Error("a GET with no credential was answered")
    except e:
        assert_equal(String(e), want)


# ---- STALLED ------------------------------------------------------------------


def test_a_server_that_takes_the_request_and_never_answers_is_stalled() raises:
    var store = _store(_mk_stuck)
    var e = _head_error(store)
    _assert_kind(e, STORE_ERR_STALLED, "StoreError[STALLED] HEAD s3://b/k: ")
    # The deadline ended it, on the manual clock: within one step of it.
    assert_true(_clock()[] - _CLOCK_START_US >= _BUDGET_US, e)
    var g = _get_error(ScriptedConnector.with_stream(_stuck()))
    _assert_kind(g, STORE_ERR_STALLED, "StoreError[STALLED] GetObject s3://b/k: ")
    # The streams send once, so their text is the one attempt's: a timeout.
    assert_true(g.find("HttpError[TIMEOUT]").or_else(-1) >= 0, g)
    var p = _put_error(ScriptedConnector.with_stream(_stuck()))
    _assert_kind(p, STORE_ERR_STALLED, "StoreError[STALLED] PutObject s3://b/k: ")


# ---- TRANSPORT ----------------------------------------------------------------


def test_part_of_a_head_then_the_deadline_is_transport() raises:
    """The same TIMEOUT text as a stall, but a byte of the answer came."""
    var store = _store(_mk_half_head)
    var e = _head_error(store)
    _assert_kind(e, STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] HEAD s3://b/k: ")
    var g = _get_error(ScriptedConnector.with_stream(_half_head()))
    _assert_kind(g, STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] GetObject s3://b/k: ")
    assert_true(g.find("HttpError[TIMEOUT]").or_else(-1) >= 0, g)


def test_an_answer_cut_short_is_transport() raises:
    var store = _store(_mk_cut)
    store.set_test_clock(_clock())
    try:
        _ = store.get_range("b", "k", 0, 10)
        raise Error("a cut GET was read")
    except e:
        _assert_kind(String(e), STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] GET s3://b/k: ")
    var g = _get_error(ScriptedConnector.with_stream(_cut_body()))
    _assert_kind(g, STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] GetObject s3://b/k: ")


def test_a_peer_that_closes_before_answering_is_transport() raises:
    var g = _get_error(ScriptedConnector.with_stream(ScriptedStream.empty()))
    _assert_kind(g, STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] GetObject s3://b/k: ")


def test_a_retried_request_one_attempt_of_which_was_answered_is_transport() raises:
    """A 503, then dials that fail: the request may have reached S3, so it is
    not NOT_SENT however its last attempt failed."""
    var store = _store(_mk_503_then_unarmed)
    _assert_kind(_head_error(store), STORE_ERR_TRANSPORT, "StoreError[TRANSPORT] HEAD s3://b/k: ")


# ---- the names and the mapping ------------------------------------------------


def test_the_new_kinds_read_back_and_map_from_the_client_outcome() raises:
    assert_equal(store_error_kind_name(STORE_ERR_NOT_SENT), "NOT_SENT")
    assert_equal(store_error_kind_name(STORE_ERR_STALLED), "STALLED")
    assert_equal(store_error_kind_from_message("StoreError[NOT_SENT] HEAD s3://b/k: x"), STORE_ERR_NOT_SENT)
    assert_equal(store_error_kind_from_message("StoreError[STALLED] HEAD s3://b/k: x"), STORE_ERR_STALLED)
    assert_equal(s3_send_kind(HTTP_ERROR_CONNECT_FAILED), STORE_ERR_NOT_SENT)
    assert_equal(s3_send_kind(HTTP_ERROR_URL_INVALID), STORE_ERR_NOT_SENT)
    assert_equal(s3_send_kind(HTTP_ERROR_STALLED), STORE_ERR_STALLED)
    assert_equal(s3_send_kind(HTTP_ERROR_NONE), STORE_ERR_TRANSPORT)
    assert_equal(s3_send_kind(HTTP_ERROR_TIMEOUT), STORE_ERR_TRANSPORT)


def main() raises:
    test_a_connect_to_a_closed_loopback_port_is_not_sent()
    test_a_refused_or_failed_dial_is_not_sent()
    test_a_url_the_connector_cannot_dial_is_not_sent()
    test_no_credential_is_not_sent_and_dials_nothing()
    test_a_server_that_takes_the_request_and_never_answers_is_stalled()
    test_part_of_a_head_then_the_deadline_is_transport()
    test_an_answer_cut_short_is_transport()
    test_a_peer_that_closes_before_answering_is_transport()
    test_a_retried_request_one_attempt_of_which_was_answered_is_transport()
    test_the_new_kinds_read_back_and_map_from_the_client_outcome()
    print("OK")

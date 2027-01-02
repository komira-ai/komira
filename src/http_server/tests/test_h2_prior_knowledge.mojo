# =============================================================================
# test_h2_prior_knowledge.mojo: HTTP/1.1 and HTTP/2 on one plaintext port, and
# the drain of HTTP/2 connections
# =============================================================================
#
# `HttpServerConfig.h2_prior_knowledge`: a plaintext connection whose first
# bytes are the HTTP/2 client preface (RFC 9113 §3.3) is served as h2, any
# other as HTTP/1.1, as hyper's automatic builder serves a gRPC and JSON port.
# A real server on a loopback port the kernel picks, a client in this process
# that writes HTTP/2 frames by hand, and the server stepped one poll at a
# time by `serve_one_iteration` (the loop that served h2 over TLS before) or
# by `serve_one_iteration_dispatch_chained` (the loop with the user
# middleware slot) or `serve_one_iteration_dispatch`. The server reads the
# time from a `ManualClock`; no test sleeps or asserts how long anything took.
#
# The behaviour each test holds:
#   * a preface on the HTTP/1.1 port is answered as HTTP/2 (the server's
#     SETTINGS, then the answer on stream 1), on each of the three loops;
#   * an HTTP/1.1 request on the same port is answered as HTTP/1.1;
#   * a preface split across segments is still told apart and served;
#   * without the setting, a preface is read as an HTTP/1.1 request and
#     refused as one (a 5xx) and the connection closed;
#   * a client that ends before sending a byte is removed;
#   * told apart one read at a time, a connection with nothing to read
#     waits, a part of the preface waits in the head carry, and the rest
#     makes it an h2 connection in the preface wait;
#   * an h2 connection has no header clock, but the read limit cuts it;
#   * a drain tells an h2 client GOAWAY (NO_ERROR, the last stream it
#     opened) and closes the connection; when the socket cannot take the
#     GOAWAY yet, the drain waits for it and closes once it is written;
#   * an h2 client that closes, or resets, is removed; a write the socket
#     refuses closes the connection.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from clock import ManualClock

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_connect, try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    set_so_rcvbuf,
    set_so_sndbuf,
    shutdown_write,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.h2.frame import (
    FLAG_ACK,
    FLAG_END_HEADERS,
    FLAG_END_STREAM,
    FRAME_DATA,
    FRAME_GOAWAY,
    FRAME_HEADERS,
    FRAME_PING,
    FRAME_SETTINGS,
    H2_ERR_NO_ERROR,
    decode_frame,
    encode_frame_header,
)
from http_core.codec.h2.hpack import HpackDecoder, HpackEncoder, HpackHeader
from http_core.codec.types import HttpMethod, HttpRequest, HttpResponse
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.conn_limits import ConnectionLimits
from http_server.connection import (
    CONN_STATE_H2_ACTIVE,
    CONN_STATE_H2_PREFACE_WAIT,
    REQ_BUF_BYTES,
)
from http_server.dispatch import CtxRequestDispatcher
from http_server.h2_io import _SNIFF_H2, _SNIFF_WAIT, _sniff_preface
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(2_000)
comptime _S: UInt64 = 1_000_000_000
comptime _PINGS = 4000
comptime _Server = HttpServer[NoopGrpcDispatch, ManualClock]
comptime PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"

# The loop `_Rig.step` drives.
comptime _ONE = 0
"""`serve_one_iteration`."""
comptime _CHAINED = 1
"""`serve_one_iteration_dispatch_chained`."""
comptime _DISPATCH = 2
"""`serve_one_iteration_dispatch`."""


struct _Echo(CtxRequestDispatcher):
    """Answers an HTTP/1.1 request with its path."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        return HttpResponse.ok(String(req.path))

    def dispatch_with_ctx[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut req: HttpRequest,
        ctx: RequestContext,
    ) raises -> HttpResponse:
        return HttpResponse.ok(String(req.path))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _text(b: List[UInt8]) -> String:
    var s = String()
    for i in range(len(b)):
        s += chr(Int(b[i]))
    return s^


def _frame(kind: UInt8, flags: UInt8, sid: Int, payload: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    encode_frame_header(UInt32(len(payload)), kind, flags, UInt32(sid), out)
    out.extend(Span(payload))
    return out^


def _get(sid: Int) -> List[UInt8]:
    """A HEADERS frame for `GET /` on stream `sid` that ends the stream."""
    var enc = HpackEncoder()
    var hs = List[HpackHeader]()
    hs.append(HpackHeader(String(":method"), String("GET")))
    hs.append(HpackHeader(String(":scheme"), String("http")))
    hs.append(HpackHeader(String(":path"), String("/")))
    hs.append(HpackHeader(String(":authority"), String("example.com")))
    return _frame(
        FRAME_HEADERS,
        FLAG_END_HEADERS | FLAG_END_STREAM,
        sid,
        enc.encode_block(hs^),
    )


def _opening() -> List[UInt8]:
    """The preface and an empty SETTINGS frame."""
    var b = _bytes(PREFACE)
    b.extend(Span(_frame(FRAME_SETTINGS, UInt8(0), 0, List[UInt8]())))
    return b^


def _ping() -> List[UInt8]:
    return _frame(FRAME_PING, UInt8(0), 0, List[UInt8](length=8, fill=UInt8(7)))


def _connect(port: UInt16, small: Bool = False) raises -> Int32:
    """A non-blocking loopback client, made with async_rt's socket helpers;
    `small` gives it a 4 KiB receive buffer, so an answer it does not read
    fills the path quickly."""
    var fd = socket_tcp_nonblocking()
    if small:
        set_so_rcvbuf(fd, Int32(4096))
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd, Span[UInt8](addr))
    if not (r.is_ready() or r.is_in_progress()):
        close_fd(fd)
        raise Error("connect() failed")
    return fd


@fieldwise_init
struct _Seen(Copyable, Movable):
    """What the client has read, frame by frame."""

    var settings: Int
    var status: String
    var data: Int
    var goaways: Int
    var goaway_code: UInt32
    var goaway_last: UInt32
    var ping_acks: Int


def _seen(got: List[UInt8]) raises -> _Seen:
    var s = _Seen(0, String("<none>"), 0, 0, UInt32(99), UInt32(99), 0)
    var dec = HpackDecoder()
    var cursor = 0
    while cursor < len(got):
        var res = decode_frame(Span(got)[cursor:], 1 << 24)
        if res.status != 0:
            break
        cursor += res.consumed
        ref f = res.frame
        var kind = f.header.kind
        if kind == FRAME_SETTINGS and (f.header.flags & FLAG_ACK) == 0:
            s.settings += 1
        elif kind == FRAME_HEADERS and f.header.stream_id == 1:
            var hs = dec.decode_block(Span(f.payload))
            for i in range(len(hs)):
                if String(hs[i].name) == ":status":
                    s.status = String(hs[i].value)
        elif kind == FRAME_DATA and f.header.stream_id == 1:
            s.data += len(f.payload)
        elif kind == FRAME_GOAWAY:
            s.goaways += 1
            s.goaway_code = f.goaway_error_code
            s.goaway_last = f.goaway_last_stream_id
        elif kind == FRAME_PING and (f.header.flags & FLAG_ACK) != 0:
            s.ping_acks += 1
    return s^


struct _Rig(Movable):
    """A server with `h2_prior_knowledge` (unless told otherwise) and one
    client connected to it."""

    var server: _Server
    var d: _Echo
    var chain: MiddlewareChain
    var mw: PassthroughMiddleware
    var loop: Int
    var fd: Int32
    var got: List[UInt8]
    var eof: Bool

    def __init__(
        out self,
        loop: Int,
        clock: ManualClock,
        limits: ConnectionLimits = ConnectionLimits.none(),
        h2: Bool = True,
        small: Bool = False,
    ) raises:
        var config = HttpServerConfig.default_ephemeral()
        config.h2_prior_knowledge = h2
        config.limits = limits
        var router = Router()
        router.add(HttpMethod.get(), "/", 1)
        self.server = _Server(
            config=config,
            router=router^,
            grpc=NoopGrpcDispatch(),
            clock=clock.copy(),
        )
        self.d = _Echo()
        self.chain = MiddlewareChain.default()
        self.mw = PassthroughMiddleware()
        self.loop = loop
        self.fd = _connect(self.server.local_port(), small)
        self.got = List[UInt8]()
        self.eof = False
        for _ in range(100):
            self.step()
            if self.server.live_conn_count() == 1:
                return
        raise Error("the server did not accept the connection")

    def __deinit__(deinit self):
        close_fd(self.fd)

    def step(mut self, n: Int = 1) raises:
        for _ in range(n):
            if self.loop == _CHAINED:
                _ = self.server.serve_one_iteration_dispatch_chained[
                    _Echo, PassthroughMiddleware, _Rt
                ](self.chain, self.mw, self.d, _POLL_US)
            elif self.loop == _DISPATCH:
                _ = self.server.serve_one_iteration_dispatch[_Echo, _Rt](
                    self.d, _POLL_US
                )
            else:
                _ = self.server.serve_one_iteration(_POLL_US)

    def send(mut self, b: List[UInt8]) raises:
        """Write all of `b`, stepping the server while the socket is full."""
        var off = 0
        for _ in range(10_000):
            if off == len(b):
                return
            var r = try_io_write(self.fd, Span(b)[off:])
            if r.is_ready():
                off += Int(r.value())
            elif r.is_would_block():
                self.step()
            else:
                raise Error("the client could not send")
        raise Error("the server did not take the client's bytes")

    def read(mut self):
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        while True:
            var r = try_io_read(self.fd, Span(buf))
            if r.is_would_block():
                return
            if not r.is_ready() or Int(r.value()) == 0:
                self.eof = True
                return
            for i in range(Int(r.value())):
                self.got.append(buf[i])

    def pending_out(mut self) -> Int:
        """The bytes the server holds for its one connection because the
        socket would not take them."""
        ref h2 = self.server._conns[0].h2_state_ref()
        if not h2:
            return 0
        return len(h2.value().pending_out)

    def queued_out(mut self) -> Int:
        """Every byte the server has made for its client: written to the
        socket, or held until the socket takes it."""
        return Int(self.server._bytes_sent) + self.pending_out()

    def answered(mut self) raises -> _Seen:
        """Serve and read until stream 1 is answered or the stream ends."""
        for _ in range(400):
            self.step()
            self.read()
            var s = _seen(self.got)
            if (s.status != "<none>" and s.data > 0) or self.eof:
                return s^
        return _seen(self.got)

    def until_closed(mut self) raises:
        for _ in range(400):
            self.step()
            self.read()
            if self.eof and self.server.live_conn_count() == 0:
                return
        raise Error("the server kept the connection")


def _assert_h2_answer(loop: Int) raises:
    var r = _Rig(loop, ManualClock())
    var b = _opening()
    b.extend(Span(_get(1)))
    r.send(b)
    var s = r.answered()
    assert_equal(s.settings, 1)
    assert_equal(s.status, String("200"))
    assert_true(s.data > 0, "no DATA on stream 1")
    assert_equal(r.server.live_conn_count(), 1)
    assert_false(r.eof)


# -----------------------------------------------------------------------------
# Telling the protocols apart.
# -----------------------------------------------------------------------------


def test_an_http2_preface_on_the_http11_port_is_served_as_http2() raises:
    _assert_h2_answer(_ONE)


def test_the_chained_loop_serves_an_http2_preface_as_http2() raises:
    _assert_h2_answer(_CHAINED)


def test_the_dispatch_loop_serves_an_http2_preface_as_http2() raises:
    _assert_h2_answer(_DISPATCH)


def test_an_http11_request_on_the_same_port_is_served_as_http11() raises:
    var r = _Rig(_CHAINED, ManualClock())
    r.send(_bytes("GET /plain HTTP/1.1\r\nHost: x\r\n\r\n"))
    for _ in range(200):
        r.step()
        r.read()
        if _text(r.got).find("/plain").or_else(-1) >= 0:
            break
    var t = _text(r.got)
    assert_true(t.startswith("HTTP/1.1 200 OK\r\n"), t)
    assert_true(t.endswith("/plain"), t)
    assert_equal(r.server.live_conn_count(), 1)


def test_a_preface_split_across_segments_is_still_http2() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_bytes("PRI * HTT"))
    r.step(3)
    assert_equal(r.server.live_conn_count(), 1)
    r.read()
    assert_equal(len(r.got), 0)
    var rest = _bytes("P/2.0\r\n\r\nSM\r\n\r\n")
    rest.extend(Span(_frame(FRAME_SETTINGS, UInt8(0), 0, List[UInt8]())))
    rest.extend(Span(_get(1)))
    r.send(rest)
    var s = r.answered()
    assert_equal(s.settings, 1)
    assert_equal(s.status, String("200"))


def test_without_the_setting_a_preface_is_refused_as_http11() raises:
    var r = _Rig(_ONE, ManualClock(), h2=False)
    r.send(_opening())
    r.until_closed()
    var t = _text(r.got)
    # Method `PRI`, version HTTP/2.0: an HTTP/1.1 refusal (501 or 505).
    assert_true(t.startswith("HTTP/1.1 50"), t)
    assert_equal(_seen(r.got).settings, 0)


def test_a_client_that_ends_before_its_first_byte_is_removed() raises:
    var r = _Rig(_ONE, ManualClock())
    close_fd(r.fd)  # nothing was sent or read: the close is a FIN
    r.fd = Int32(-1)
    for _ in range(200):
        r.step()
        if r.server.live_conn_count() == 0:
            break
    assert_equal(r.server.live_conn_count(), 0)


# -----------------------------------------------------------------------------
# Limits on an h2 connection.
# -----------------------------------------------------------------------------


def test_an_http2_connection_has_no_header_clock_but_the_read_limit_cuts_it() raises:
    var clock = ManualClock()
    var limits = ConnectionLimits.none()
    limits.header_timeout_ns = 2 * _S
    limits.read_timeout_ns = 10 * _S
    var r = _Rig(_ONE, clock, limits)
    var b = _opening()
    b.extend(Span(_get(1)))
    r.send(b)
    assert_equal(r.answered().status, String("200"))  # served as h2
    clock.advance_ns(10 * _S - 1)
    r.step(5)
    r.read()
    assert_equal(r.server.live_conn_count(), 1)
    assert_false(r.eof)
    clock.advance_ns(1)
    r.until_closed()


# -----------------------------------------------------------------------------
# The drain.
# -----------------------------------------------------------------------------


def test_a_drain_tells_an_http2_client_goaway_and_closes() raises:
    var r = _Rig(_CHAINED, ManualClock())
    var b = _opening()
    b.extend(Span(_get(1)))
    r.send(b)
    var s = r.answered()
    assert_equal(s.status, String("200"))
    r.server.begin_drain()
    r.until_closed()
    s = _seen(r.got)
    assert_equal(s.goaways, 1)
    assert_equal(s.goaway_code, H2_ERR_NO_ERROR)
    assert_equal(s.goaway_last, UInt32(1))
    assert_true(r.server.is_drained())


def test_a_drain_waits_for_a_goaway_the_socket_cannot_take_yet() raises:
    var r = _Rig(_ONE, ManualClock(), small=True)
    set_so_sndbuf(r.server._conns[0].fd(), Int32(4096))
    r.send(_opening())
    for _ in range(100):
        r.step()
        if r.server._conns[0]._state == CONN_STATE_H2_ACTIVE:
            break
    assert_equal(r.server._conns[0]._state, CONN_STATE_H2_ACTIVE)
    # The server's SETTINGS and its ACK of the client's are queued by now.
    var before = r.queued_out()
    # PINGs the client does not read: their ACKs fill the path back. The
    # drain begins only once the server has read every PING and queued
    # every ACK, and still holds ACKs the socket would not take: how many
    # PINGs a fixed number of rounds reads depends on when the kernel
    # moves loopback bytes, which is not the same on every OS.
    var pings = List[UInt8]()
    for _ in range(_PINGS):
        pings.extend(Span(_ping()))
    var acks = _PINGS * len(_ping())
    r.send(pings)
    for _ in range(400):
        if r.queued_out() - before == acks:
            break
        r.step()
    assert_equal(r.queued_out() - before, acks)
    assert_true(r.pending_out() > 0, "the socket took every PING ACK")
    r.server.begin_drain()
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    r.until_closed()
    var s = _seen(r.got)
    assert_equal(s.ping_acks, _PINGS)
    assert_equal(s.goaways, 1)
    assert_equal(s.goaway_code, H2_ERR_NO_ERROR)


# -----------------------------------------------------------------------------
# The end of an h2 connection.
# -----------------------------------------------------------------------------


def test_an_http2_client_that_closes_is_removed() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_opening())
    r.step(5)
    r.read()
    assert_equal(_seen(r.got).settings, 1)
    # Everything the server sent is read: the close is a FIN.
    shutdown_write(r.fd)
    r.until_closed()


def test_an_http2_client_that_resets_is_removed() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_opening())
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    # The client has not read the server's SETTINGS: closing a socket with
    # unread bytes sends a reset, not a FIN.
    close_fd(r.fd)
    r.fd = Int32(-1)
    for _ in range(200):
        r.step()
        if r.server.live_conn_count() == 0:
            break
    assert_equal(r.server.live_conn_count(), 0)


def test_an_http2_write_the_socket_refuses_closes_the_connection() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_opening())
    r.step(5)
    r.read()
    assert_equal(_seen(r.got).settings, 1)
    # The server's end can no longer write: the PING's ACK fails.
    shutdown_write(r.server._conns[0].fd())
    r.send(_ping())
    for _ in range(200):
        r.step()
        if r.server.live_conn_count() == 0:
            break
    assert_equal(r.server.live_conn_count(), 0)


# -----------------------------------------------------------------------------
# One sniff at a time.
# -----------------------------------------------------------------------------


def _arrived(fd: Int32) raises:
    """Wait, without a time limit, until `fd` has bytes to read. A loopback
    write is in the peer's receive queue when it returns on Linux, but macOS
    can queue it a moment later, so a sniff that must see the bytes waits
    for them first."""
    assert_true(wait_readable(fd, Int32(-1), -1))


def test_a_sniff_with_nothing_to_read_waits_then_tells_a_split_preface() raises:
    # The server has accepted the client and read nothing: the sniff is
    # driven by hand on its connection.
    var r = _Rig(_ONE, ManualClock())
    var io_buf = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
    assert_equal(_sniff_preface(r.server._conns[0], io_buf), _SNIFF_WAIT)
    assert_false(r.server._conns[0]._sniffed)
    assert_equal(r.server._conns[0].head_carry_len(), 0)
    var head = _bytes("PRI * HTTP/2")
    assert_true(try_io_write(r.fd, Span(head)).is_ready())
    _arrived(r.server._conns[0].fd())
    assert_equal(_sniff_preface(r.server._conns[0], io_buf), _SNIFF_WAIT)
    assert_equal(r.server._conns[0].head_carry_len(), len(head))
    assert_false(r.server._conns[0].is_h2())
    assert_equal(_sniff_preface(r.server._conns[0], io_buf), _SNIFF_WAIT)
    assert_equal(r.server._conns[0].head_carry_len(), len(head))
    var rest = _bytes(".0\r\n\r\nSM\r\n\r\n")
    assert_true(try_io_write(r.fd, Span(rest)).is_ready())
    _arrived(r.server._conns[0].fd())
    assert_equal(_sniff_preface(r.server._conns[0], io_buf), _SNIFF_H2)
    assert_true(r.server._conns[0].is_h2())
    assert_equal(r.server._conns[0]._state, CONN_STATE_H2_PREFACE_WAIT)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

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

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from clock import ManualClock

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import set_so_sndbuf
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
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
    CONN_STATE_H2_PREFACE_WAIT,
    ConnEntry,
    REQ_BUF_BYTES,
)
from http_server.dispatch import CtxRequestDispatcher
from http_server.h2_io import SNIFF_H2, SNIFF_WAIT, sniff_preface
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(2_000)
comptime _S: UInt64 = 1_000_000_000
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


def _sockopt(fd: Int32, linux_opt: Int32, macos_opt: Int32, a: Int32, b: Int32, n: Int) raises:
    var val = Array[Int32, 2](fill=Int32(0))
    val[0] = a
    val[1] = b
    var level = Int32(1)
    var opt = linux_opt
    comptime if CompilationTarget.is_macos():
        level = Int32(0xFFFF)
        opt = macos_opt
    # SAFETY: `val` is a stack local read synchronously; nothing retains it.
    var rc = external_call["setsockopt", Int32](
        fd, level, opt, val.unsafe_ptr().bitcast[UInt8](), UInt32(4 * n)
    )
    if rc < 0:
        raise Error("setsockopt failed")


def _connect(port: UInt16, small: Bool) raises -> Int32:
    var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
    if fd < 0:
        raise Error("socket() failed")
    if small:
        _sockopt(fd, Int32(8), Int32(0x1002), Int32(4096), Int32(0), 1)  # SO_RCVBUF
    var addr = Array[UInt8, 16](fill=UInt8(0))
    comptime if CompilationTarget.is_macos():
        addr[0] = UInt8(16)
        addr[1] = UInt8(2)
    else:
        addr[0] = UInt8(2)
    addr[2] = UInt8(Int(port >> 8) & 0xFF)
    addr[3] = UInt8(Int(port) & 0xFF)
    addr[4] = UInt8(127)
    addr[7] = UInt8(1)
    # SAFETY: `addr` is a stack local read synchronously by connect(2).
    if external_call["connect", Int32](fd, addr.unsafe_ptr(), UInt32(16)) < 0:
        _ = external_call["close", Int32](fd)
        raise Error("connect() failed")
    if external_call["komira_fcntl_set_nonblock", Int32](fd) < 0:
        raise Error("set_nonblock failed")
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
        _ = external_call["close", Int32](self.fd)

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
        if _text(r.got).find("/plain") >= 0:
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
    _ = external_call["shutdown", Int32](r.fd, Int32(1))
    r.until_closed()
    assert_equal(len(r.got), 0)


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
    # PINGs the client does not read: their ACKs fill the path back.
    var pings = List[UInt8]()
    for _ in range(4000):
        pings.extend(Span(_ping()))
    r.send(pings)
    r.step(5)
    r.server.begin_drain()
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    r.until_closed()
    var s = _seen(r.got)
    assert_equal(s.ping_acks, 4000)
    assert_equal(s.goaways, 1)
    assert_equal(s.goaway_code, H2_ERR_NO_ERROR)


# -----------------------------------------------------------------------------
# The end of an h2 connection.
# -----------------------------------------------------------------------------


def test_an_http2_client_that_closes_is_removed() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_opening())
    r.step(5)
    _ = external_call["shutdown", Int32](r.fd, Int32(1))
    r.until_closed()
    assert_equal(_seen(r.got).settings, 1)


def test_an_http2_client_that_resets_is_removed() raises:
    var r = _Rig(_ONE, ManualClock())
    r.send(_opening())
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    # SO_LINGER {on, 0}: the close sends a reset.
    _sockopt(r.fd, Int32(13), Int32(0x80), Int32(1), Int32(0), 2)
    _ = external_call["close", Int32](r.fd)
    r.fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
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
    _ = external_call["shutdown", Int32](r.server._conns[0].fd(), Int32(1))
    r.send(_ping())
    for _ in range(200):
        r.step()
        if r.server.live_conn_count() == 0:
            break
    assert_equal(r.server.live_conn_count(), 0)


# -----------------------------------------------------------------------------
# One sniff at a time.
# -----------------------------------------------------------------------------


def _socketpair() raises -> Array[Int32, 2]:
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a stack local that outlives the call; socketpair(2)
    # writes two ints into it and retains nothing.
    var rc = external_call["socketpair", Int32](
        Int32(1), Int32(1), Int32(0), pair.unsafe_ptr()
    )
    if rc < 0:
        raise Error("socketpair(AF_UNIX, SOCK_STREAM) failed")
    for i in range(2):
        if external_call["komira_fcntl_set_nonblock", Int32](pair[i]) < 0:
            raise Error("set_nonblock failed")
    return pair^


def test_a_sniff_with_nothing_to_read_waits_then_tells_a_split_preface() raises:
    var fds = _socketpair()
    var entry = ConnEntry(
        stream=TcpStream(fds[0]),
        reg=RegistrationHandle(_fd=fds[0]),
    )
    var io_buf = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
    assert_equal(sniff_preface(entry, io_buf), SNIFF_WAIT)
    assert_false(entry._sniffed)
    assert_equal(entry.head_carry_len(), 0)
    var head = _bytes("PRI * HTTP/2")
    assert_true(try_io_write(fds[1], Span(head)).is_ready())
    assert_equal(sniff_preface(entry, io_buf), SNIFF_WAIT)
    assert_equal(entry.head_carry_len(), len(head))
    assert_false(entry.is_h2())
    assert_equal(sniff_preface(entry, io_buf), SNIFF_WAIT)
    assert_equal(entry.head_carry_len(), len(head))
    var rest = _bytes(".0\r\n\r\nSM\r\n\r\n")
    assert_true(try_io_write(fds[1], Span(rest)).is_ready())
    assert_equal(sniff_preface(entry, io_buf), SNIFF_H2)
    assert_true(entry.is_h2())
    assert_equal(entry._state, CONN_STATE_H2_PREFACE_WAIT)
    _ = external_call["close", Int32](fds[1])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_conn_limits_paths.mojo: the answers a connection may have, on each
# serve loop, and the limits of a TLS connection
# =============================================================================
#
# `ConnectionLimits.max_requests`: the answer that reaches the cap says
# `Connection: close`, and the requests pipelined behind it are not answered.
# Each serve loop that writes an answer it builds counts it: the dispatch
# loop, the middleware-chained dispatch loop, `serve_one_iteration` with a
# middleware chain installed, the streamed loop, the canned loop and the
# suspendable loop; and a connection whose request a suspended handler holds
# is kept through the time limits and the drain. Then the TLS limits: the
# handshake limit, and the drain of a connection still in its handshake or
# in the HTTP/2 preface wait. Real servers on loopback ports the kernel
# picks, clients in this process, the TLS server holding http_core's fixture
# certificate; the time limits are crossed by moving a `ManualClock`, so no
# test sleeps or asserts how long anything took.
#
# The behaviour each test holds:
#   * with a cap of 2 answers, three pipelined requests get two answers,
#     the second (only) marked `Connection: close`, then the end of the
#     stream; on each of the four loops;
#   * a cap of 1 closes the connection after its first answer;
#   * the canned loop, whose answer is fixed bytes, closes after the last
#     answer without saying so; the suspendable loop, which delivers an
#     answer it borrows, marks it `Connection: close` and closes;
#   * a handler suspended on a request keeps its connection past the header
#     and read limits and through a drain, until the drain's time limit;
#   * a TLS handshake that does not finish is cut at the handshake limit;
#   * a drain closes a TLS connection still in its handshake, and an h2
#     connection still waiting for its preface.
# =============================================================================

from std.ffi import external_call
from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from clock import ManualClock

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.ops.waker_sink import WakerSink
from async_rt.runtime.suspendable_handler import (
    HandlerStepResult,
    SuspendableHandler,
    SuspendableHandlerDriver,
    SuspendedFrame,
)
from http_core.codec.types import HttpRequest, HttpResponse
from http_core.tls import (
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.conn_limits import ConnectionLimits
from http_server.dispatch import CtxRequestDispatcher, SuspendableDispatcher
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_one_iteration_streamed,
)
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(2_000)
comptime _S: UInt64 = 1_000_000_000
comptime CERT = "src/http_core/tests/fixtures/tls/leaf_cert.pem"
comptime KEY = "src/http_core/tests/fixtures/tls/leaf_key.pem"

# The loop `_Link.step` drives.
comptime _DISPATCH = 0
comptime _CHAINED = 1
comptime _ONE_CHAIN = 2
"""`serve_one_iteration` with a middleware chain installed."""
comptime _STREAMED = 3
comptime _CANNED = 4
"""`serve_one_iteration` with no middleware: the canned answer."""
comptime _SUSPENDABLE = 5
comptime _HOUR_NS = Int64(3_600_000_000_000)
"""A timer no test outlives: the handler that waits on it stays suspended."""


struct _Echo(CtxRequestDispatcher):
    """Answers each request with its path."""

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


struct _StreamedEcho(StreamedRequestDispatcher):
    """Answers each request with its path, reading no body."""

    def __init__(out self):
        pass

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        return HttpResponse.ok(String(req.path))


struct _SM(SuspendableHandler):
    """Answers `text`; when `wait`, first suspends on a timer an hour out."""

    comptime Resp = HttpResponse
    var text: String
    var wait: Bool

    def __init__(out self, var text: String, wait: Bool):
        self.text = text^
        self.wait = wait

    def step[
        S: WakerSink & Movable & Deinitable,
    ](mut self, mut reactor: Reactor[S]) raises -> HandlerStepResult[Self.Resp]:
        if self.wait:
            self.wait = False
            return HandlerStepResult[Self.Resp].parked(
                reactor.register_timer(_HOUR_NS)
            )
        return HandlerStepResult[Self.Resp].done(
            HttpResponse.ok(self.text.copy())
        )


struct _Susp(SuspendableDispatcher):
    """Answers each request with its path; `/wait` suspends first."""

    comptime Handler = _SM

    def __init__(out self):
        pass

    def make_frame[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        request_id: Int64,
    ) raises -> SuspendedFrame[Self.Handler]:
        var wait = req.path == "/wait"
        return SuspendedFrame[Self.Handler](
            _SM(String(req.path), wait), request_id
        )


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


def _connect(port: UInt16) raises -> Int32:
    var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
    if fd < 0:
        raise Error("socket() failed")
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


struct _Link(Movable):
    """A plaintext server with `max_requests` set, one client, and the loop
    that serves it."""

    var server: HttpServer[NoopGrpcDispatch]
    var d: _Echo
    var sd: _StreamedEcho
    var susp: _Susp
    var sdrv: SuspendableHandlerDriver[NoopSink, _SM]
    var chain: MiddlewareChain
    var mw: PassthroughMiddleware
    var loop: Int
    var fd: Int32
    var got: List[UInt8]
    var eof: Bool

    def __init__(out self, loop: Int, max_requests: Int) raises:
        var config = HttpServerConfig.default_ephemeral()
        config.limits.max_requests = max_requests
        self.server = HttpServer(config=config, router=Router())
        if loop == _ONE_CHAIN:
            self.server.install_middleware(MiddlewareChain.default())
        self.d = _Echo()
        self.sd = _StreamedEcho()
        self.susp = _Susp()
        self.sdrv = SuspendableHandlerDriver[NoopSink, _SM]()
        self.chain = MiddlewareChain.default()
        self.mw = PassthroughMiddleware()
        self.loop = loop
        self.fd = _connect(self.server.local_port())
        self.got = List[UInt8]()
        self.eof = False
        for _ in range(100):
            self.step()
            if self.server.live_conn_count() == 1:
                return
        raise Error("the server did not accept the connection")

    def __deinit__(deinit self):
        _ = external_call["close", Int32](self.fd)

    def step(mut self) raises:
        if self.loop == _CHAINED:
            _ = self.server.serve_one_iteration_dispatch_chained[
                _Echo, PassthroughMiddleware, _Rt
            ](self.chain, self.mw, self.d, _POLL_US)
        elif self.loop == _ONE_CHAIN or self.loop == _CANNED:
            _ = self.server.serve_one_iteration(_POLL_US)
        elif self.loop == _SUSPENDABLE:
            _ = self.server.serve_one_iteration_dispatch_suspendable[
                _Susp, _Rt
            ](self.susp, self.sdrv, _POLL_US)
        elif self.loop == _STREAMED:
            _ = serve_one_iteration_streamed[_StreamedEcho, _Rt](
                self.server, self.sd, _POLL_US, 1000
            )
        else:
            _ = self.server.serve_one_iteration_dispatch[_Echo, _Rt](
                self.d, _POLL_US
            )

    def send(mut self, s: String) raises:
        var b = _bytes(s)
        var r = try_io_write(self.fd, Span(b))
        if not r.is_ready() or Int(r.value()) != len(b):
            raise Error("the client could not send its bytes")

    def until_closed(mut self) raises:
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        for _ in range(400):
            self.step()
            while True:
                var r = try_io_read(self.fd, Span(buf))
                if r.is_would_block():
                    break
                if not r.is_ready() or Int(r.value()) == 0:
                    self.eof = True
                    break
                for i in range(Int(r.value())):
                    self.got.append(buf[i])
            if self.eof and self.server.live_conn_count() == 0:
                return
        raise Error("the server kept the connection")


def _answers(got: List[UInt8]) -> List[String]:
    """The answers in `got`, each from its status line to the next."""
    var t = _text(got)
    var out = List[String]()
    var at = t.find("HTTP/1.1 ")
    while at >= 0:
        var next = t.find("HTTP/1.1 ", at + 1)
        if next < 0:
            out.append(String(t[byte=at:]))
        else:
            out.append(String(t[byte=at:next]))
        at = next
    return out^


def _assert_last_of_two(loop: Int) raises:
    var l = _Link(loop, 2)
    l.send(
        "GET /a HTTP/1.1\r\nHost: x\r\n\r\n"
        + "GET /b HTTP/1.1\r\nHost: x\r\n\r\n"
        + "GET /c HTTP/1.1\r\nHost: x\r\n\r\n"
    )
    l.until_closed()
    var answers = _answers(l.got)
    assert_equal(len(answers), 2)
    assert_true(answers[0].startswith("HTTP/1.1 200 OK\r\n"), answers[0])
    assert_equal(answers[0].find("connection: close"), -1)
    assert_true(answers[1].startswith("HTTP/1.1 200 OK\r\n"), answers[1])
    assert_true(answers[1].find("connection: close") > 0, answers[1])
    assert_equal(_text(l.got).find("/c"), -1)


# -----------------------------------------------------------------------------
# The answers a connection may have.
# -----------------------------------------------------------------------------


def test_the_dispatch_loop_closes_after_the_last_answer() raises:
    _assert_last_of_two(_DISPATCH)


def test_the_chained_dispatch_loop_closes_after_the_last_answer() raises:
    _assert_last_of_two(_CHAINED)


def test_the_middleware_chain_loop_closes_after_the_last_answer() raises:
    _assert_last_of_two(_ONE_CHAIN)


def test_the_streamed_loop_closes_after_the_last_answer() raises:
    _assert_last_of_two(_STREAMED)


def test_a_cap_of_one_closes_after_the_first_answer() raises:
    var l = _Link(_DISPATCH, 1)
    l.send("GET /only HTTP/1.1\r\nHost: x\r\n\r\nGET /no HTTP/1.1\r\nHost: x\r\n\r\n")
    l.until_closed()
    var answers = _answers(l.got)
    assert_equal(len(answers), 1)
    assert_true(answers[0].find("connection: close") > 0, answers[0])
    assert_true(answers[0].endswith("/only"), answers[0])


def test_the_canned_loop_closes_after_the_last_answer() raises:
    var l = _Link(_CANNED, 2)
    l.send(
        "GET /a HTTP/1.1\r\nHost: x\r\n\r\n"
        + "GET /b HTTP/1.1\r\nHost: x\r\n\r\n"
        + "GET /c HTTP/1.1\r\nHost: x\r\n\r\n"
    )
    l.until_closed()
    var answers = _answers(l.got)
    assert_equal(len(answers), 2)
    for i in range(2):
        assert_true(answers[i].endswith("Hello, World!"), answers[i])


def test_the_suspendable_loop_marks_its_last_answer_and_closes() raises:
    var l = _Link(_SUSPENDABLE, 1)
    l.send("GET /a HTTP/1.1\r\nHost: x\r\n\r\n")
    l.until_closed()
    var answers = _answers(l.got)
    assert_equal(len(answers), 1)
    assert_true(answers[0].startswith("HTTP/1.1 200 OK\r\nconnection: close\r\n"), answers[0])
    assert_true(answers[0].endswith("/a"), answers[0])


def test_a_suspended_handler_keeps_its_connection_through_limits_and_drain() raises:
    var clock = ManualClock()
    var config = HttpServerConfig.default_ephemeral()
    config.limits.header_timeout_ns = 2 * _S
    config.limits.read_timeout_ns = 2 * _S
    config.limits.drain_timeout_ns = 10 * _S
    var server = HttpServer[NoopGrpcDispatch, ManualClock](
        config=config,
        router=Router(),
        grpc=NoopGrpcDispatch(),
        clock=clock.copy(),
    )
    var susp = _Susp()
    var drv = SuspendableHandlerDriver[NoopSink, _SM]()
    var fd = _connect(server.local_port())
    var b = _bytes("GET /wait HTTP/1.1\r\nHost: x\r\n\r\n")
    var held = False
    for _ in range(200):
        _ = server.serve_one_iteration_dispatch_suspendable[_Susp, _Rt](
            susp, drv, _POLL_US
        )
        if server.live_conn_count() == 1 and not held:
            held = True
            _ = try_io_write(fd, Span(b))
        if held and server._conns[0]._in_flight:
            break
    assert_true(server._conns[0]._in_flight, "the handler did not take the request")
    clock.advance_ns(5 * _S)
    for _ in range(5):
        _ = server.serve_one_iteration_dispatch_suspendable[_Susp, _Rt](
            susp, drv, _POLL_US
        )
    assert_equal(server.live_conn_count(), 1)
    server.begin_drain()
    clock.advance_ns(10 * _S - 1)
    for _ in range(5):
        _ = server.serve_one_iteration_dispatch_suspendable[_Susp, _Rt](
            susp, drv, _POLL_US
        )
    assert_equal(server.live_conn_count(), 1)
    clock.advance_ns(1)
    for _ in range(5):
        _ = server.serve_one_iteration_dispatch_suspendable[_Susp, _Rt](
            susp, drv, _POLL_US
        )
    assert_equal(server.live_conn_count(), 0)
    assert_true(server.is_drained())
    _ = external_call["close", Int32](fd)


# -----------------------------------------------------------------------------
# TLS.
# -----------------------------------------------------------------------------


struct _TlsRig(Movable):
    """A TLS server on a manual clock, offering h2 and http/1.1 by ALPN,
    and one plain TCP client that has not begun a handshake."""

    var server: HttpServer[NoopGrpcDispatch, ManualClock]
    var fd: Int32

    def __init__(out self, clock: ManualClock, limits: ConnectionLimits) raises:
        tls_init()
        var srv_cfg = TlsConfig()
        srv_cfg.load_cert(Path(CERT).read_text(), Path(KEY).read_text())
        var alpn: List[String] = ["h2", "http/1.1"]
        srv_cfg.set_alpn_protocols(alpn)
        var config = HttpServerConfig.default_ephemeral()
        config.limits = limits
        self.server = HttpServer[NoopGrpcDispatch, ManualClock](
            config=config,
            router=Router(),
            grpc=NoopGrpcDispatch(),
            clock=clock.copy(),
            tls_config=Optional[TlsConfig](srv_cfg^),
        )
        self.fd = _connect(self.server.local_port())
        for _ in range(100):
            self.step()
            if self.server.live_conn_count() == 1:
                return
        raise Error("the server did not accept the connection")

    def __deinit__(deinit self):
        _ = external_call["close", Int32](self.fd)

    def step(mut self, n: Int = 1) raises:
        for _ in range(n):
            _ = self.server.serve_one_iteration(_POLL_US)


def test_a_tls_handshake_that_does_not_finish_is_cut_at_its_limit() raises:
    var clock = ManualClock()
    var limits = ConnectionLimits.none()
    limits.handshake_timeout_ns = 10 * _S
    var r = _TlsRig(clock, limits)
    clock.advance_ns(10 * _S - 1)
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    clock.advance_ns(1)
    r.step(5)
    assert_equal(r.server.live_conn_count(), 0)


def test_a_drain_closes_a_tls_connection_still_in_its_handshake() raises:
    var r = _TlsRig(ManualClock(), ConnectionLimits.none())
    r.server.begin_drain()
    r.step(5)
    assert_equal(r.server.live_conn_count(), 0)
    assert_true(r.server.is_drained())


def test_a_drain_closes_an_h2_connection_still_waiting_for_its_preface() raises:
    var r = _TlsRig(ManualClock(), ConnectionLimits.none())
    var cli_cfg = TlsConfig()
    cli_cfg.wipe_trust()
    cli_cfg.disable_verify()
    var h2: List[String] = ["h2"]
    cli_cfg.set_alpn_protocols(h2)
    var client = TlsConnection.new_client(cli_cfg)
    client.bind_fd(r.fd)
    var done = False
    for _ in range(400):
        var o = client.handshake()
        if o == TLS_OUTCOME_ERROR:
            raise Error("client handshake failed")
        if o == TLS_OUTCOME_DONE:
            done = True
            break
        r.step()
    assert_true(done, "the handshake did not finish")
    # The server finishes its side on its next read event.
    r.step(5)
    assert_equal(r.server.live_conn_count(), 1)
    assert_true(r.server._conns[0].is_h2())
    r.server.begin_drain()
    r.step(5)
    assert_equal(r.server.live_conn_count(), 0)
    assert_true(r.server.is_drained())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

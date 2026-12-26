# =============================================================================
# test_cov_entry_and_grpc_server.mojo: the serverless entry's chained seam and
# bind failures, and the TLS server built with a gRPC service
# =============================================================================
#
# Groups (and the defect each would catch):
#   Q  `serve_one_iteration_chained_over` on a live server: a request not
#      passing through the chain (no CORS header on the answer) or not
#      reaching the dispatcher, or an idle cycle reporting events.
#   B  `GcpServerlessEntry.serve` and `serve_chained` when the port is taken
#      by a listener that does not share it: a bind failure swallowed (the
#      call serving on nothing) instead of raised.
#   G  the TLS constructor that takes a gRPC service: a server that is not
#      TLS-enabled, not listening, or holding connections or a chain at the
#      start.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec import HttpRequest, HttpResponse
from http_core.codec.types import HttpMethod
from http_core.tls import TlsConfig, tls_init
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch import CtxRequestDispatcher, RequestDispatcher
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from http_server.serving.serverless_entry import (
    GcpServerlessEntry,
    serve_one_iteration_chained_over,
)


struct _Hello(CtxRequestDispatcher, RequestDispatcher):
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("plain"))

    def dispatch_with_ctx[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut req: HttpRequest,
        ctx: RequestContext,
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("hello ") + req.path)


def _connect(port: UInt16) raises -> Int32:
    var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
    if fd < 0:
        raise Error("socket() failed")
    var addr = Array[UInt8, 16](fill=UInt8(0))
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


def _text(b: List[UInt8]) -> String:
    var s = String()
    for i in range(len(b)):
        s += chr(Int(b[i]))
    return s^


def test_the_chained_seam_runs_a_request_through_chain_and_dispatcher() raises:
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    var chain = MiddlewareChain.default()
    var mw = PassthroughMiddleware()
    var hello = _Hello()
    # Idle cycles report no events.
    var idle = serve_one_iteration_chained_over[
        _Hello, PassthroughMiddleware, GcpServerlessEntry.RT
    ](server, chain, mw, hello, Int32(1_000))
    assert_equal(idle, 0)

    var fd = _connect(server.local_port())
    var request = String(
        "GET /seam HTTP/1.1\r\nHost: example.com\r\nOrigin: https://a.test\r\n\r\n"
    )
    var raw = request.as_bytes()
    # SAFETY: `raw` is a view of `request`, alive across the synchronous send.
    var sent = external_call["send", Int64](
        fd, raw.unsafe_ptr(), UInt64(len(raw)), Int32(0)
    )
    assert_equal(Int(sent), len(raw))

    var got = List[UInt8]()
    var buf = List[UInt8](length=4096, fill=UInt8(0))
    var seen = False
    for _ in range(100):
        _ = serve_one_iteration_chained_over[
            _Hello, PassthroughMiddleware, GcpServerlessEntry.RT
        ](server, chain, mw, hello, Int32(20_000))
        var n = external_call["recv", Int64](
            fd, buf.unsafe_ptr(), UInt64(4096), Int32(0)
        )
        if n > 0:
            for i in range(Int(n)):
                got.append(buf[i])
        if _text(got).find(String("hello /seam")) >= 0:
            seen = True
            break
    _ = external_call["close", Int32](fd)
    var text = _text(got)
    assert_true(seen, text)
    assert_equal(hello.calls, 1)
    assert_true(text.startswith(String("HTTP/1.1 200")), text)
    assert_true(
        text.lower().find(String("access-control-allow-origin")) >= 0, text
    )


def _busy_fd() raises -> Int32:
    """A listener on 127.0.0.1, port chosen by the kernel, bound without port
    sharing: the 0.0.0.0 bind `serve` makes on the same port then fails."""
    var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
    if fd < 0:
        raise Error("socket() failed")
    var addr = Array[UInt8, 16](fill=UInt8(0))
    addr[0] = UInt8(2)
    addr[4] = UInt8(127)
    addr[7] = UInt8(1)
    # SAFETY: `addr` is a stack local read synchronously by bind(2).
    if external_call["bind", Int32](fd, addr.unsafe_ptr(), UInt32(16)) < 0:
        raise Error("bind() failed")
    if external_call["listen", Int32](fd, Int32(8)) < 0:
        raise Error("listen() failed")
    return fd


def _port_of(fd: Int32) raises -> UInt16:
    var addr = Array[UInt8, 16](fill=UInt8(0))
    var len = Array[UInt32, 1](fill=UInt32(16))
    # SAFETY: `addr` and `len` are stack locals written by getsockname(2) for
    # the duration of the call only.
    if external_call["getsockname", Int32](
        fd, addr.unsafe_ptr(), len.unsafe_ptr()
    ) < 0:
        raise Error("getsockname() failed")
    return UInt16((Int(addr[2]) << 8) | Int(addr[3]))


def test_serve_raises_when_the_port_is_taken() raises:
    var fd = _busy_fd()
    var port = _port_of(fd)
    var raised = False
    try:
        GcpServerlessEntry(port).serve(_Hello())
    except e:
        raised = True
        assert_equal(String(e), String("bind() failed"))
    _ = external_call["close", Int32](fd)
    assert_true(raised, "serve returned instead of raising")


def test_serve_chained_raises_when_the_port_is_taken() raises:
    var fd = _busy_fd()
    var port = _port_of(fd)
    var raised = False
    try:
        GcpServerlessEntry(port).serve_chained(
            MiddlewareChain.default(), PassthroughMiddleware(), _Hello()
        )
    except e:
        raised = True
        assert_equal(String(e), String("bind() failed"))
    _ = external_call["close", Int32](fd)
    assert_true(raised, "serve_chained returned instead of raising")


def test_a_tls_server_with_a_grpc_service_starts_listening_and_empty() raises:
    tls_init()
    var cfg = TlsConfig()
    var server = HttpServer[NoopGrpcDispatch](
        HttpServerConfig.default_ephemeral(),
        Router(),
        cfg^,
        NoopGrpcDispatch(),
    )
    assert_true(server.is_tls_enabled())
    assert_true(Int(server.local_port()) > 0)
    assert_true(Int(server.listen_fd()) >= 0)
    assert_equal(server.live_conn_count(), 0)
    assert_false(server.has_middleware())
    assert_equal(server.serve_one_iteration(Int32(1_000)), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

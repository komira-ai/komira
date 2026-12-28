# =============================================================================
# test_serverless_entry_serve_loops.mojo: `GcpServerlessEntry.serve` and
# `serve_chained` past the bind, answering a real request
# =============================================================================
#
# `serve` and `serve_chained` bind and then loop forever, so each runs here on
# a thread of its own (a `NamedThread` dropped without `join` is detached) and
# is still serving when the test process ends. Each is given a port the
# kernel has just handed out and freed; the test connects to it over
# 127.0.0.1, sends one request and reads the answer to its end.
#
#   S  `serve` answers through the dispatcher it was given: the status line
#      and the dispatcher's body, so a loop that never steps the server, or
#      steps it without the dispatcher, fails.
#   C  `serve_chained` answers through the chain and then the dispatcher: the
#      dispatcher's body (with the request path) and the chain's CORS header
#      for the request's Origin, so a loop that skips the chain fails.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_true

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec import HttpRequest, HttpResponse
from http_server.dispatch import CtxRequestDispatcher, RequestDispatcher
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.serving.serverless_entry import GcpServerlessEntry

# How many times the test tries to connect before it gives up on the serve
# thread binding its port: each try is a socket, a refused connect and a close.
comptime _CONNECT_TRIES = 2_000_000


struct _Hello(CtxRequestDispatcher, Movable, RequestDispatcher):
    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        return HttpResponse.ok(String("plain ") + req.path)

    def dispatch_with_ctx[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut req: HttpRequest,
        ctx: RequestContext,
    ) raises -> HttpResponse:
        return HttpResponse.ok(String("chained ") + req.path)


struct _Serve(ThreadBody):
    """Runs `GcpServerlessEntry(port).serve(_Hello())`, which does not return."""

    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def run(mut self) raises:
        GcpServerlessEntry(self.port).serve(_Hello())


struct _ServeChained(ThreadBody):
    """Runs `GcpServerlessEntry(port).serve_chained(...)` with the default chain
    and a passthrough middleware; it does not return."""

    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def run(mut self) raises:
        GcpServerlessEntry(self.port).serve_chained(
            MiddlewareChain.default(), PassthroughMiddleware(), _Hello()
        )


def _sockaddr_loopback(port: UInt16) -> Array[UInt8, 16]:
    var addr = Array[UInt8, 16](fill=UInt8(0))
    addr[0] = UInt8(2)
    addr[2] = UInt8(Int(port >> 8) & 0xFF)
    addr[3] = UInt8(Int(port) & 0xFF)
    addr[4] = UInt8(127)
    addr[7] = UInt8(1)
    return addr^


def _free_port() raises -> UInt16:
    """A port the kernel hands out for 127.0.0.1, read back and freed: no
    socket holds it when this returns."""
    var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
    if fd < 0:
        raise Error("socket() failed")
    var addr = _sockaddr_loopback(UInt16(0))
    # SAFETY: `addr` is a stack local read synchronously by bind(2).
    if external_call["bind", Int32](fd, addr.unsafe_ptr(), UInt32(16)) < 0:
        _ = external_call["close", Int32](fd)
        raise Error("bind() failed")
    var len = Array[UInt32, 1](fill=UInt32(16))
    # SAFETY: `addr` and `len` are stack locals written by getsockname(2) for
    # the duration of the call only.
    if external_call["getsockname", Int32](
        fd, addr.unsafe_ptr(), len.unsafe_ptr()
    ) < 0:
        _ = external_call["close", Int32](fd)
        raise Error("getsockname() failed")
    _ = external_call["close", Int32](fd)
    return UInt16((Int(addr[2]) << 8) | Int(addr[3]))


def _connect_when_listening(port: UInt16) raises -> Int32:
    """A blocking socket connected to 127.0.0.1:`port`, once the serve thread
    has bound it: a refused connect is tried again, at most `_CONNECT_TRIES`
    times."""
    var addr = _sockaddr_loopback(port)
    for _ in range(_CONNECT_TRIES):
        var fd = external_call["socket", Int32](Int32(2), Int32(1), Int32(0))
        if fd < 0:
            raise Error("socket() failed")
        # SAFETY: `addr` is a stack local read synchronously by connect(2).
        if external_call["connect", Int32](
            fd, addr.unsafe_ptr(), UInt32(16)
        ) == 0:
            return fd
        _ = external_call["close", Int32](fd)
        _ = external_call["sched_yield", Int32]()
    raise Error(
        "nothing listened on port " + String(Int(port)) + " after every try"
    )


def _exchange(port: UInt16, request: String) raises -> String:
    """Sends `request` and returns everything the server writes until it
    closes the connection."""
    var fd = _connect_when_listening(port)
    var raw = request.as_bytes()
    # SAFETY: `raw` is a view of `request`, alive across the synchronous send.
    var sent = external_call["send", Int64](
        fd, raw.unsafe_ptr(), UInt64(len(raw)), Int32(0)
    )
    if Int(sent) != len(raw):
        _ = external_call["close", Int32](fd)
        raise Error("send() wrote " + String(sent) + " bytes")
    var text = String()
    var buf = List[UInt8](length=4096, fill=UInt8(0))
    while True:
        # SAFETY: `buf` owns 4096 bytes, written by recv(2) during the call.
        var n = external_call["recv", Int64](
            fd, buf.unsafe_ptr(), UInt64(4096), Int32(0)
        )
        if n <= 0:
            break
        for i in range(Int(n)):
            text += chr(Int(buf[i]))
    _ = external_call["close", Int32](fd)
    return text^


def test_serve_answers_a_request_through_its_dispatcher() raises:
    var port = _free_port()
    var thread = NamedThread("serve_loop", _Serve(port))
    _ = thread^  # detached: the loop serves until the process ends
    var text = _exchange(
        port,
        String(
            "GET /loop HTTP/1.1\r\nHost: example.com\r\nConnection:"
            " close\r\n\r\n"
        ),
    )
    assert_true(text.startswith(String("HTTP/1.1 200")), text)
    assert_true(text.endswith(String("\r\n\r\nplain /loop")), text)


def test_serve_chained_answers_through_the_chain_and_its_dispatcher() raises:
    var port = _free_port()
    var thread = NamedThread("serve_chained", _ServeChained(port))
    _ = thread^  # detached: the loop serves until the process ends
    var text = _exchange(
        port,
        String(
            "GET /chained HTTP/1.1\r\nHost: example.com\r\nOrigin:"
            " https://a.test\r\nConnection: close\r\n\r\n"
        ),
    )
    assert_true(text.startswith(String("HTTP/1.1 200")), text)
    assert_true(text.endswith(String("\r\n\r\nchained /chained")), text)
    assert_true(
        text.lower().find(String("access-control-allow-origin")) >= 0, text
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

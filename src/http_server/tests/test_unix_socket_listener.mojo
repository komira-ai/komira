# =============================================================================
# test_unix_socket_listener.mojo: an HTTP server on a Unix socket path, and
# the streamed serve loop
# =============================================================================
#
# `UnixSocketHttpServer` (unix_listener.mojo) listens on an AF_UNIX socket
# path and serves it with the same `HttpServer` loops as a TCP port.
# `serve_one_iteration_streamed` (dispatch_streamed.mojo) is the serve loop
# whose handler pulls each request body in pieces. These tests run both
# through the server's real reactor: a client connects to the socket path
# (or to a loopback TCP port the kernel picks), and the test steps the server
# one poll at a time. The serve loop's poll timeout bounds each step; no test
# asserts how long anything takes.
#
# The behaviour each test holds:
#   * a buffered request over the Unix socket is answered;
#   * over the Unix socket, a body larger than `max_body_bytes` reaches the
#     handler in pieces, and the handler sees the head before the body: it
#     runs when only the head was sent, then sends the body itself;
#   * the same streamed loop serves a TCP server;
#   * a request that says `Connection: close` is answered, then the
#     connection is removed;
#   * an answer the socket cannot take parks, drains as the client reads,
#     and the request pipelined behind it is answered after it;
#   * a client that closes while its answer is parked is removed;
#   * an event for a descriptor that is not a connection is skipped;
#   * binding a path that exists is refused, and the file is left as it
#     was; the server reports its path.
#
# The cases bind short relative names in the test's scratch directory
# (`test_tmpdir()`), entered for the case, because an AF_UNIX address holds
# at most 107 path bytes on Linux and 103 on macOS; each removes its socket
# file and goes back. On a macOS host whose sandbox refuses to bind a Unix
# socket path (EPERM), those cases say so and return.
# =============================================================================

from std.ffi import ErrNo, external_call
from std.os import chdir, remove
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import errno_text
from runtime_paths import test_tmpdir

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import INTEREST_READ
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.unix_stream import UnixStream
from http_core.codec.types import (
    HttpRequest,
    HttpResponse,
    serialize_response,
)
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch import RequestDispatcher
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_one_iteration_streamed,
)
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from http_server.unix_listener import UnixSocketHttpServer


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(20_000)
comptime _IDLE_MS = 1000
"""The body's idle wait; every body here is sent by the handler before it
pulls, so no case waits it out."""


# -----------------------------------------------------------------------------
# Handlers.
# -----------------------------------------------------------------------------


struct _Whole(RequestDispatcher):
    """A buffered handler: answers with the request path."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        return HttpResponse.ok(String(req.path))


struct _Counter(StreamedRequestDispatcher):
    """Pulls each body with a 2,048-byte buffer and answers with the bytes
    it read; answers `/big` with `answer_bytes` bytes. Before each pull it
    sends what the socket takes of `feed` through the client, so a body
    larger than any platform's socket buffers reaches the server while the
    handler pulls it."""

    var client: Int32
    var feed: List[UInt8]
    var answer_bytes: Int
    var pieces: Int
    var body: List[UInt8]
    var calls: Int

    def __init__(out self):
        self.client = Int32(-1)
        self.feed = List[UInt8]()
        self.answer_bytes = 0
        self.pieces = 0
        self.body = List[UInt8]()
        self.calls = 0

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        self.calls += 1
        var start = len(self.body)
        var buf = List[UInt8](length=2048, fill=UInt8(0))
        while True:
            _send_some(self.client, self.feed)
            var n = body.read(Span(buf))
            if n == 0:
                break
            self.pieces += 1
            for i in range(n):
                self.body.append(buf[i])
        if self.answer_bytes > 0 and req.path == "/big":
            var big = HttpResponse(status=Int32(200))
            for _ in range(self.answer_bytes):
                big.body.append(UInt8(ord("z")))
            big.headers[String("content-length")] = String(self.answer_bytes)
            return big^
        return HttpResponse.ok(String(len(self.body) - start))


# -----------------------------------------------------------------------------
# Bytes, sockets and the scratch directory.
# -----------------------------------------------------------------------------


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


def _pattern(n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(ord("a") + (i * 11) % 26))
    return out^


def _send_bytes(fd: Int32, b: List[UInt8]) raises:
    """Write all of `b`; the socket must take it in one go."""
    var r = try_io_write(fd, Span(b))
    if not r.is_ready() or Int(r.value()) != len(b):
        raise Error("the client could not send its bytes")


def _send_some(fd: Int32, mut pending: List[UInt8]) raises:
    """Send as much of `pending` as the socket takes, and drop what was
    sent."""
    if len(pending) == 0:
        return
    var r = try_io_write(fd, Span(pending))
    if r.is_would_block():
        return
    if not r.is_ready():
        raise Error("the client could not send its bytes")
    var rest = List[UInt8]()
    for i in range(Int(r.value()), len(pending)):
        rest.append(pending[i])
    pending = rest^


def _ok_text(body: String) -> String:
    var b = List[UInt8]()
    serialize_response(HttpResponse.ok(body), b)
    return _text(b)


def _head(length: Int) -> String:
    return (
        "PUT /upload HTTP/1.1\r\nHost: x\r\nContent-Length: "
        + String(length)
        + "\r\n\r\n"
    )


struct _Scratch(Movable):
    """The test's scratch directory, entered; `leave` removes the named
    socket file and goes back to where the case started."""

    var home: String

    def __init__(out self) raises:
        self.home = String(cwd())
        chdir(test_tmpdir())

    def leave(self, name: String) raises:
        if exists(name):
            remove(name)
        chdir(self.home)


def _bind_is_refused_here(test_name: String) raises -> Bool:
    """True, after saying so, on a macOS host whose sandbox refuses to bind a
    Unix socket path with EPERM; False everywhere else, so the case runs and
    names any other failure itself."""
    comptime if CompilationTarget.is_macos():
        var failure = String()
        try:
            var probe = UnixSocketHttpServer.bind(
                "k19_probe.sock", HttpServerConfig.default_ephemeral(), Router()
            )
            _ = probe^
        except e:
            failure = String(e)
        if exists("k19_probe.sock"):
            remove("k19_probe.sock")
        if failure != "unix_listen('k19_probe.sock'): " + errno_text(
            Int(ErrNo.EPERM.value)
        ):
            return False
        print(
            test_name
            + ": skipped on this macOS host, whose sandbox refuses to bind a"
            " Unix socket path (bind(2) fails with EPERM)"
        )
        return True
    else:
        return False


struct _Reader(Movable):
    """What a client has read, and whether the server ended the stream."""

    var got: List[UInt8]
    var eof: Bool

    def __init__(out self):
        self.got = List[UInt8]()
        self.eof = False

    def drain(mut self, fd: Int32) raises:
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        while True:
            var r = try_io_read(fd, Span(buf))
            if r.is_would_block():
                return
            if not r.is_ready():
                self.eof = True
                return
            var n = Int(r.value())
            if n == 0:
                self.eof = True
                return
            for i in range(n):
                self.got.append(buf[i])


def _connect_tcp(port: UInt16) raises -> Int32:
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


def _step_streamed(
    mut server: HttpServer[NoopGrpcDispatch], mut handler: _Counter
) raises:
    _ = serve_one_iteration_streamed[_Counter, _Rt](
        server, handler, _POLL_US, _IDLE_MS
    )


def _accept_streamed(
    mut server: HttpServer[NoopGrpcDispatch], mut handler: _Counter
) raises:
    for _ in range(50):
        _step_streamed(server, handler)
        if server.live_conn_count() == 1:
            return
    raise Error("the server did not accept the connection")


def _until_streamed(
    mut server: HttpServer[NoopGrpcDispatch],
    mut handler: _Counter,
    fd: Int32,
    mut reader: _Reader,
    want: String,
) raises:
    """Step until the client has read exactly `want`."""
    for _ in range(400):
        _step_streamed(server, handler)
        reader.drain(fd)
        if len(reader.got) >= len(want.as_bytes()):
            assert_equal(_text(reader.got), want)
            return
    raise Error("the client read only: " + _text(reader.got))


# -----------------------------------------------------------------------------
# Cases.
# -----------------------------------------------------------------------------


def test_a_unix_socket_server_answers_a_buffered_request() raises:
    """`serve_one_iteration_dispatch` on the server over a socket path
    accepts the client and answers its request."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_unix_socket_server_answers_a_buffered_request"):
        scratch.leave("k19_buffered.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_buffered.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("k19_buffered.sock")
    var handler = _Whole()
    for _ in range(50):
        _ = unix.server().serve_one_iteration_dispatch[_Whole, _Rt](
            handler, _POLL_US
        )
        if unix.server().live_conn_count() == 1:
            break
    assert_equal(unix.server().live_conn_count(), 1)
    _send_bytes(client.fd(), _bytes("GET /over/unix HTTP/1.1\r\nHost: x\r\n\r\n"))
    var reader = _Reader()
    var want = _ok_text("/over/unix")
    for _ in range(400):
        _ = unix.server().serve_one_iteration_dispatch[_Whole, _Rt](
            handler, _POLL_US
        )
        reader.drain(client.fd())
        if len(reader.got) >= len(want.as_bytes()):
            break
    assert_equal(_text(reader.got), want)
    _ = client^
    _ = unix^
    scratch.leave("k19_buffered.sock")


def test_a_body_larger_than_max_body_bytes_reaches_the_handler_in_pieces_over_a_unix_socket() raises:
    """`max_body_bytes` is 1,000 and the body is 50,000 bytes: the streamed
    loop hands it to the handler in pieces of at most its 2,048-byte buffer,
    every byte in order."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_body_larger_than_max_body_bytes_reaches_the_handler_in_pieces_over_a_unix_socket"):
        scratch.leave("k19_pieces.sock")
        return
    var config = HttpServerConfig.default_ephemeral()
    config.max_body_bytes = 1000
    var unix = UnixSocketHttpServer.bind("k19_pieces.sock", config, Router())
    var client = UnixStream.connect("k19_pieces.sock")
    var handler = _Counter()
    _accept_streamed(unix.server(), handler)
    var body = _pattern(50_000)
    handler.client = client.fd()
    handler.feed = body.copy()
    _send_bytes(client.fd(), _bytes(_head(len(body))))
    var reader = _Reader()
    _until_streamed(
        unix.server(), handler, client.fd(), reader, _ok_text("50000")
    )
    assert_equal(handler.calls, 1)
    assert_true(handler.body == body)
    assert_true(handler.pieces >= 25)
    _ = client^
    _ = unix^
    scratch.leave("k19_pieces.sock")


def test_the_handler_sees_the_headers_before_the_body_over_a_unix_socket() raises:
    """The client sends only the head; the handler runs, sends the 6,000-byte
    body itself through the client, and pulls all of it."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_the_handler_sees_the_headers_before_the_body_over_a_unix_socket"):
        scratch.leave("k19_head.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_head.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("k19_head.sock")
    var handler = _Counter()
    _accept_streamed(unix.server(), handler)
    var body = _pattern(6000)
    handler.client = client.fd()
    handler.feed = body.copy()
    _send_bytes(client.fd(), _bytes(_head(len(body))))
    var reader = _Reader()
    _until_streamed(
        unix.server(), handler, client.fd(), reader, _ok_text("6000")
    )
    assert_true(handler.body == body)
    _ = client^
    _ = unix^
    scratch.leave("k19_head.sock")


def test_the_streamed_loop_serves_a_tcp_server() raises:
    """The same loop on a loopback TCP server: a 30,000-byte body over a
    1,000-byte `max_body_bytes` arrives whole, in pieces."""
    var config = HttpServerConfig.default_ephemeral()
    config.max_body_bytes = 1000
    var server = HttpServer(config=config, router=Router())
    var fd = _connect_tcp(server.local_port())
    var handler = _Counter()
    _accept_streamed(server, handler)
    var body = _pattern(30_000)
    handler.client = fd
    handler.feed = body.copy()
    _send_bytes(fd, _bytes(_head(len(body))))
    var reader = _Reader()
    _until_streamed(server, handler, fd, reader, _ok_text("30000"))
    assert_true(handler.body == body)
    assert_true(handler.pieces >= 15)
    _ = external_call["close", Int32](fd)


def test_a_connection_close_request_is_answered_and_the_connection_removed() raises:
    """A request that says `Connection: close` is answered, and the loop then
    removes the connection: the client reads the answer and the end of the
    stream."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_connection_close_request_is_answered_and_the_connection_removed"):
        scratch.leave("k19_close.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_close.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("k19_close.sock")
    var handler = _Counter()
    _accept_streamed(unix.server(), handler)
    _send_bytes(
        client.fd(),
        _bytes("GET /once HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"),
    )
    var reader = _Reader()
    for _ in range(50):
        _step_streamed(unix.server(), handler)
        reader.drain(client.fd())
        if reader.eof:
            break
    assert_true(reader.eof)
    assert_equal(_text(reader.got), _ok_text("0"))
    assert_equal(unix.server().live_conn_count(), 0)
    _ = client^
    _ = unix^
    scratch.leave("k19_close.sock")


def test_a_parked_answer_drains_and_the_request_behind_it_is_answered() raises:
    """The first answer (4 MiB) is larger than the socket takes: it parks,
    drains while the client reads, and the GET pipelined behind its request
    is answered after it on the same connection."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_parked_answer_drains_and_the_request_behind_it_is_answered"):
        scratch.leave("k19_park.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_park.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("k19_park.sock")
    var handler = _Counter()
    _accept_streamed(unix.server(), handler)
    handler.answer_bytes = 4 << 20
    _send_bytes(
        client.fd(),
        _bytes(
            "GET /big HTTP/1.1\r\nHost: x\r\n\r\n"
            + "GET /small HTTP/1.1\r\nHost: x\r\n\r\n"
        ),
    )
    var reader = _Reader()
    var big = HttpResponse(status=Int32(200))
    for _ in range(4 << 20):
        big.body.append(UInt8(ord("z")))
    big.headers[String("content-length")] = String(4 << 20)
    var want = List[UInt8]()
    serialize_response(big, want)
    for _ in range(4000):
        _step_streamed(unix.server(), handler)
        reader.drain(client.fd())
        if len(reader.got) >= len(want):
            break
    assert_equal(handler.calls, 2)
    assert_true(len(reader.got) >= len(want))
    var tail = List[UInt8]()
    for i in range(len(want), len(reader.got)):
        tail.append(reader.got[i])
    var rest = _Reader()
    rest.got = tail^
    _until_streamed(unix.server(), handler, client.fd(), rest, _ok_text("0"))
    _ = client^
    _ = unix^
    scratch.leave("k19_park.sock")


def test_a_client_that_closes_while_its_answer_is_parked_is_removed() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_client_that_closes_while_its_answer_is_parked_is_removed"):
        scratch.leave("k19_gone.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_gone.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("k19_gone.sock")
    var handler = _Counter()
    _accept_streamed(unix.server(), handler)
    handler.answer_bytes = 4 << 20
    _send_bytes(client.fd(), _bytes("GET /big HTTP/1.1\r\nHost: x\r\n\r\n"))
    for _ in range(50):
        _step_streamed(unix.server(), handler)
        if handler.calls == 1:
            break
    assert_equal(handler.calls, 1)
    assert_equal(unix.server().live_conn_count(), 1)
    _ = client^
    for _ in range(50):
        _step_streamed(unix.server(), handler)
        if unix.server().live_conn_count() == 0:
            break
    assert_equal(unix.server().live_conn_count(), 0)
    _ = unix^
    scratch.leave("k19_gone.sock")


def test_an_event_for_a_descriptor_that_is_not_a_connection_is_skipped() raises:
    """A readable socket on the server's reactor that is neither its listener
    nor one of its connections: the poll reports it, and the loop serves
    nothing for it."""
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    var pair = UnixStream.pair()
    var mine = pair.take_first()
    var other = pair.take_second()
    _ = server._reactor.register_long_lived(mine.fd(), INTEREST_READ)
    _send_bytes(other.fd(), _bytes("x"))
    var handler = _Counter()
    assert_equal(
        serve_one_iteration_streamed[_Counter, _Rt](
            server, handler, _POLL_US, _IDLE_MS
        ),
        1,
    )
    assert_equal(server.live_conn_count(), 0)
    assert_equal(handler.calls, 0)
    _ = mine^
    _ = other^


def test_binding_a_path_that_exists_is_refused() raises:
    """A second server on a path the first one holds is refused with the
    socket call's EADDRINUSE; the first keeps the file."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_binding_a_path_that_exists_is_refused"):
        scratch.leave("k19_taken.sock")
        return
    var first = UnixSocketHttpServer.bind(
        "k19_taken.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var failure = String()
    try:
        var second = UnixSocketHttpServer.bind(
            "k19_taken.sock", HttpServerConfig.default_ephemeral(), Router()
        )
        _ = second^
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "unix_listen('k19_taken.sock'): "
        + errno_text(Int(ErrNo.EADDRINUSE.value)),
    )
    assert_true(exists("k19_taken.sock"))
    _ = first^
    scratch.leave("k19_taken.sock")


def test_the_server_reports_its_path() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here("test_the_server_reports_its_path"):
        scratch.leave("k19_path.sock")
        return
    var unix = UnixSocketHttpServer.bind(
        "k19_path.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    assert_equal(unix.path(), "k19_path.sock")
    assert_false(unix.server().is_tls_enabled())
    _ = unix^
    scratch.leave("k19_path.sock")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

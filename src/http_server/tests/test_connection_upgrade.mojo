# =============================================================================
# test_connection_upgrade.mojo: a connection handed to the handler after 101
# =============================================================================
#
# A streamed handler (`StreamedRequestDispatcher`, dispatch_streamed.mojo)
# that answers `101 Switching Protocols` to a request offering an upgrade is
# handed the connection (`UpgradedConnection`, upgrade.mojo) through its
# `upgraded` method, after the round sent the 101. From then on the server
# neither reads nor writes it.
#
# The first case and the reset case run the server's real loop on a
# loopback TCP port the kernel picks, and step it one poll at a time; the
# others drive the round against the server end of an AF_UNIX socketpair in
# this process (no network, no clock): a byte the peer writes is readable
# when the write returns. On loopback TCP it need not be: macOS delivers it
# after the send returns, so a read of the loopback client or of the
# upgraded connection waits, without a limit, for its bytes to arrive. No
# case asserts on a clock: every other read finds its bytes queued or is
# asked to wait 0 ms. The reset is made by closing the loopback client with
# SO_LINGER {1, 0}, a reset on Linux and macOS alike (an AF_UNIX peer that
# closes with bytes unread is a reset on Linux only). The closed-client case
# relies on a send to a closed AF_UNIX peer failing (EPIPE).
#
# The behaviour each test holds:
#   * on loopback, after the upgrade the handler reads the client's first
#     frame, the server reads none of it and no longer counts the
#     connection, and what the handler writes reaches the client;
#   * the 101 goes out as the handler made it, with no framing header added;
#   * bytes the client sent behind the request head, or behind a body the
#     handler read, are the connection's first read;
#   * a 101 to a request that offers no upgrade (no `Upgrade` header, an
#     empty one, or HTTP/1.0) is answered 500 and the connection serves on; a 101 before
#     the body was read to its end is answered 500 and closes it; neither
#     calls `upgraded`;
#   * a 101 to a client that closed, or behind a parked 100 Continue,
#     closes the connection without calling `upgraded`;
#   * a handler with no `upgraded`, a raise from `upgraded`, and dropping
#     the connection each close it;
#   * `read`: an empty buffer is refused, a wait with nothing to read
#     raises, the client's end reads 0, a reset raises; `write`: an empty
#     buffer sends nothing, a full socket takes 0 bytes, a closed client
#     raises.
# =============================================================================

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_raises,
    assert_true,
)

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import set_nonblocking
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from libc.owned_fd import OwnedFd
from libc.unix_socket import unix_socketpair
from http_core.codec.h1.limits import ParseLimits
from http_core.codec.types import HttpRequest, HttpResponse
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.connection import ConnEntry, REQ_BUF_BYTES
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_one_iteration_streamed,
    serve_read_round_streamed,
)
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from http_server.upgrade import UpgradedConnection


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(20_000)
comptime _IDLE_MS = 1000
"""The body's idle wait; every body here is queued before it is read."""

comptime _OFFER = (
    "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n"
    + "Connection: Upgrade\r\n\r\n"
)
"""A request that offers an upgrade."""

comptime _SWITCH = (
    "HTTP/1.1 101 Switching Protocols\r\nupgrade: websocket\r\n"
    + "connection: Upgrade\r\nsec-websocket-protocol: demo.v1\r\n\r\n"
)
"""The 101 `_Upgrader` makes, as the wire carries it."""


# -----------------------------------------------------------------------------
# Handlers.
# -----------------------------------------------------------------------------


def _switching() -> HttpResponse:
    var response = HttpResponse(status=Int32(101))
    response.headers[String("upgrade")] = String("websocket")
    response.headers[String("connection")] = String("Upgrade")
    response.headers[String("sec-websocket-protocol")] = String("demo.v1")
    return response^


struct _Upgrader(StreamedRequestDispatcher):
    """Answers `/ws` with 101 and keeps the connection it is handed; answers
    any other path 200 with its path. Reads the body first when
    `read_body`."""

    var conn: Optional[UpgradedConnection]
    var read_body: Bool
    var fail_upgraded: Bool
    var calls: Int
    var upgraded_calls: Int
    var body: List[UInt8]

    def __init__(out self):
        self.conn = None
        self.read_body = False
        self.fail_upgraded = False
        self.calls = 0
        self.upgraded_calls = 0
        self.body = List[UInt8]()

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        self.calls += 1
        if self.read_body:
            var buf = List[UInt8](length=64, fill=UInt8(0))
            while True:
                var n = body.read(Span(buf))
                if n == 0:
                    break
                for i in range(n):
                    self.body.append(buf[i])
        if req.path == "/ws":
            return _switching()
        return HttpResponse.ok(String(req.path))

    def upgraded(mut self, var conn: UpgradedConnection) raises:
        self.upgraded_calls += 1
        if self.fail_upgraded:
            raise Error("the handler could not start the new protocol")
        self.conn = conn^


struct _NoUpgrade(StreamedRequestDispatcher):
    """Answers 101 and keeps the trait's default `upgraded`."""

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
        return _switching()


# -----------------------------------------------------------------------------
# Sockets and bytes.
# -----------------------------------------------------------------------------


def _released(mut end: OwnedFd) -> Int32:
    """Take the descriptor out of `end`, which then closes nothing, and
    return it: the caller owns it now. libc's `OwnedFd` has no release of
    its own; this sets the number it holds to -1, as `TcpStream.release_fd`
    does for a stream."""
    var fd = end.raw()
    end._fd[] = Int32(-1)
    return fd


def _client_end(mut end: OwnedFd) -> OwnedFd:
    """Move `end` out of a `SocketPair`, leaving an empty `OwnedFd`."""
    var out = OwnedFd(Int32(-1))
    swap(out, end)
    return out^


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


def _send_bytes(fd: Int32, b: List[UInt8]) raises:
    """Write all of `b`; the socket must take it in one go."""
    var r = try_io_write(fd, Span(b))
    if not r.is_ready() or Int(r.value()) != len(b):
        raise Error("the peer could not send its bytes")


def _send(fd: Int32, s: String) raises:
    _send_bytes(fd, _bytes(s))


struct _Got(Movable):
    var data: List[UInt8]
    var eof: Bool

    def __init__(out self):
        self.data = List[UInt8]()
        self.eof = False


def _read_all(fd: Int32) raises -> _Got:
    """Read everything queued on `fd`, and whether the other end has closed."""
    var got = _Got()
    var buf = List[UInt8](length=8192, fill=UInt8(0))
    while True:
        var r = try_io_read(fd, Span(buf))
        if r.is_would_block():
            return got^
        if not r.is_ready():
            got.eof = True
            return got^
        var n = Int(r.value())
        if n == 0:
            got.eof = True
            return got^
        for i in range(n):
            got.data.append(buf[i])


def _wait_readable(fd: Int32) raises:
    """Wait, without a time limit, until `fd` has bytes, its end, or an error
    to read."""
    var pfd = Array[Int32, 2](fill=Int32(0))
    pfd[0] = fd
    pfd[1] = Int32(1)  # events = POLLIN, revents = 0
    # SAFETY: `pfd` is a stack local holding one struct pollfd {int; short;
    # short} that outlives the call; poll(2) writes only its revents.
    if external_call["poll", Int32](
        pfd.unsafe_ptr(), UInt64(1), Int32(-1)
    ) < Int32(0):
        raise Error("poll() failed")


def _read_until(fd: Int32, want: Int) raises -> List[UInt8]:
    """Read `fd` until it has given `want` bytes or ended; at most 100
    tries, each waiting for bytes to arrive and taking what is queued."""
    var out = List[UInt8]()
    for _ in range(100):
        _wait_readable(fd)
        var got = _read_all(fd)
        for i in range(len(got.data)):
            out.append(got.data[i])
        if len(out) >= want or got.eof:
            break
    return out^


def _fill_until_full(fd: Int32) raises:
    """Write to `fd` until the socket takes no more."""
    var junk = List[UInt8](length=65536, fill=UInt8(ord("j")))
    while True:
        var r = try_io_write(fd, Span(junk))
        if r.is_would_block():
            return
        if not r.is_ready():
            raise Error("filling the socket failed")


def _frame() -> List[UInt8]:
    """A client's WebSocket frame: FIN, text, masked, the payload "hello"
    (RFC 6455 §5.7's example)."""
    var out = List[UInt8]()
    out.append(UInt8(0x81))
    out.append(UInt8(0x85))
    var mask = List[UInt8]()
    mask.append(UInt8(0x37))
    mask.append(UInt8(0xFA))
    mask.append(UInt8(0x21))
    mask.append(UInt8(0x3D))
    for i in range(4):
        out.append(mask[i])
    var payload = _bytes("hello")
    for i in range(len(payload)):
        out.append(payload[i] ^ mask[i % 4])
    return out^


def _read_conn(mut conn: UpgradedConnection, want: Int) raises -> List[UInt8]:
    """Read from `conn` until `want` bytes, each read waiting 0 ms: every
    byte must be queued already."""
    var out = List[UInt8]()
    var buf = List[UInt8](length=want, fill=UInt8(0))
    while len(out) < want:
        var n = conn.read(Span(buf)[0 : want - len(out)], 0)
        if n == 0:
            raise Error("the client ended the stream early")
        for i in range(n):
            out.append(buf[i])
    return out^


# -----------------------------------------------------------------------------
# The rig: one server ConnEntry and its peer.
# -----------------------------------------------------------------------------


struct _Rig(Movable):
    var entry: ConnEntry
    var peer: Int32
    var peer_end: OwnedFd
    var io: Array[UInt8, REQ_BUF_BYTES]
    var reactor: Reactor[NoopSink]
    var reqs: Int64
    var sent: Int64

    def __init__(out self) raises:
        var sockets = unix_socketpair()
        set_nonblocking(sockets.first.raw())
        set_nonblocking(sockets.second.raw())
        var server = _released(sockets.first)
        self.entry = ConnEntry(
            stream=TcpStream(server),
            reg=RegistrationHandle(_fd=server),
        )
        self.peer = sockets.second.raw()
        self.peer_end = _client_end(sockets.second)
        self.io = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
        self.reactor = Reactor[NoopSink](
            NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
        )
        self.reqs = Int64(0)
        self.sent = Int64(0)

    def close_peer(mut self):
        """The client closes its end."""
        self.peer_end = OwnedFd(Int32(-1))

    def step[SD: StreamedRequestDispatcher](mut self, mut handler: SD) -> Bool:
        """One streamed round; True while the server keeps the connection."""
        return serve_read_round_streamed[SD, _Rt](
            self.entry,
            self.reactor,
            self.io,
            ParseLimits.defaults(),
            True,
            _IDLE_MS,
            handler,
            self.reqs,
            self.sent,
            String(),
        )


def _upgraded_rig(mut handler: _Upgrader, early: List[UInt8]) raises -> _Rig:
    """A rig whose connection the round handed to `handler`, the client
    having sent `_OFFER` and then `early` in one write. The 101 is left
    unread on the client."""
    var rig = _Rig()
    var wire = _bytes(_OFFER)
    wire.extend(early.copy())
    _send_bytes(rig.peer, wire)
    assert_false(rig.step(handler))
    assert_equal(handler.upgraded_calls, 1)
    assert_true(Bool(handler.conn))
    return rig^


# -----------------------------------------------------------------------------
# On loopback: the handler reads the client's first frame.
# -----------------------------------------------------------------------------


def _connect_tcp(port: UInt16) raises -> TcpStream:
    """A non-blocking client connected to the loopback port `port`."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var dialed = TcpStream.connect_loopback[NoopSink](reactor, port)
    # Unregistered, so it outlives the runtime it was dialled with.
    var client = TcpStream(dialed.release_fd())
    _ = rt^
    return client^


def _step(
    mut server: HttpServer[NoopGrpcDispatch], mut handler: _Upgrader
) raises:
    _ = serve_one_iteration_streamed[_Upgrader, _Rt](
        server, handler, _POLL_US, _IDLE_MS
    )


def test_after_an_upgrade_on_loopback_the_handler_reads_the_clients_first_frame() raises:
    """A client on loopback TCP offers an upgrade and reads the 101. The
    server no longer counts the connection; the frame the client then sends
    is left on the socket by the server's next polls, and the handler reads
    it whole. What the handler writes back reaches the client."""
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    var tcp = _connect_tcp(server.local_port())
    var client = tcp.fd()
    var handler = _Upgrader()
    _send(client, _OFFER)
    for _ in range(100):
        _step(server, handler)
        if handler.conn:
            break
    assert_equal(handler.upgraded_calls, 1)
    assert_equal(server.live_conn_count(), 0)
    var answered = _read_until(client, len(_SWITCH.as_bytes()))
    assert_equal(_text(answered), _SWITCH)
    var frame = _frame()
    _send_bytes(client, frame)
    for _ in range(3):
        _step(server, handler)  # the server must leave the frame alone
    var conn = handler.conn.take()
    var buf = List[UInt8](length=64, fill=UInt8(0))
    var n = conn.read(Span(buf), -1)  # waits for the frame, however long
    assert_equal(n, len(frame))
    for i in range(n):
        assert_equal(buf[i], frame[i])
    var reply = List[UInt8]()
    reply.append(UInt8(0x81))  # FIN, text
    reply.append(UInt8(0x02))  # unmasked, 2 bytes
    reply.extend(_bytes("ok"))
    assert_equal(conn.write(Span(reply)), len(reply))
    assert_true(_read_until(client, len(reply)) == reply)
    _ = conn^
    _ = tcp^  # the client closes


# -----------------------------------------------------------------------------
# The hand-over.
# -----------------------------------------------------------------------------


def test_the_101_goes_out_as_the_handler_made_it_and_hands_over_the_socket() raises:
    """The client reads exactly the handler's 101 (no Content-Length or
    Transfer-Encoding added). The server's entry gave its descriptor up, and
    the handler's connection holds that descriptor."""
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    var server_fd = rig.entry._fd
    var got = _read_all(rig.peer)
    assert_equal(_text(got.data), _SWITCH)
    assert_false(got.eof)
    assert_equal(rig.entry._stream.fd(), Int32(-1))
    assert_equal(handler.conn.value().fd(), server_fd)
    assert_equal(rig.reqs, Int64(1))
    _ = rig^  # the client end lives to here


def test_bytes_sent_behind_the_head_are_the_first_read() raises:
    """The client's frame arrived with the request head: it is the
    connection's first read, and a frame sent after the 101 comes next from
    the socket."""
    var handler = _Upgrader()
    var first = _frame()
    var rig = _upgraded_rig(handler, first)
    var conn = handler.conn.take()
    assert_true(_read_conn(conn, len(first)) == first)
    var second = _bytes("second frame")
    _send_bytes(rig.peer, second)
    assert_true(_read_conn(conn, len(second)) == second)
    _ = rig^  # the client end lives to here


def test_a_body_read_before_the_101_is_not_part_of_the_new_protocol() raises:
    """The handler reads the request's body, then answers 101: the bytes
    behind the body, and only those, are the connection's first read."""
    var handler = _Upgrader()
    handler.read_body = True
    var rig = _Rig()
    _send(
        rig.peer,
        "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n"
        + "Connection: Upgrade\r\nContent-Length: 4\r\n\r\nbodyFRAME",
    )
    assert_false(rig.step(handler))
    assert_equal(_text(handler.body), "body")
    var conn = handler.conn.take()
    assert_equal(_text(_read_conn(conn, 5)), "FRAME")
    _ = rig^  # the client end lives to here


# -----------------------------------------------------------------------------
# A 101 the server refuses.
# -----------------------------------------------------------------------------


def _assert_500(answer: String) raises:
    assert_true(
        answer.startswith("HTTP/1.1 500 Internal Server Error\r\n"), answer
    )


def test_a_101_to_a_request_without_an_upgrade_header_is_answered_500() raises:
    """No `Upgrade` header: the 101 is a handler fault, answered 500, and
    `upgraded` is not called. The connection serves the request behind it."""
    var handler = _Upgrader()
    var rig = _Rig()
    _send(
        rig.peer,
        "GET /ws HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(handler.upgraded_calls, 0)
    assert_equal(handler.calls, 2)
    var answer = _text(_read_all(rig.peer).data)
    _assert_500(answer)
    assert_true(answer.endswith("\r\n\r\n/next"), answer)
    _ = rig^  # the client end lives to here


def test_a_101_to_a_request_with_an_empty_upgrade_header_is_answered_500() raises:
    """An `Upgrade` header with no protocol in it offers nothing: 500, and
    `upgraded` is not called."""
    var handler = _Upgrader()
    var rig = _Rig()
    _send(
        rig.peer,
        "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: \r\n"
        + "Connection: Upgrade\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(handler.upgraded_calls, 0)
    _assert_500(_text(_read_all(rig.peer).data))
    _ = rig^  # the client end lives to here


def test_a_101_to_an_http_1_0_request_is_answered_500() raises:
    """An `Upgrade` header on HTTP/1.0 offers nothing (RFC 9110 §7.8): 500,
    and `upgraded` is not called."""
    var handler = _Upgrader()
    var rig = _Rig()
    _send(
        rig.peer,
        "GET /ws HTTP/1.0\r\nHost: x\r\nUpgrade: websocket\r\n"
        + "Connection: Upgrade\r\n\r\n",
    )
    _ = rig.step(handler)
    assert_equal(handler.upgraded_calls, 0)
    _assert_500(_text(_read_all(rig.peer).data))
    _ = rig^  # the client end lives to here


def test_a_101_before_the_body_is_read_is_answered_500_and_closes() raises:
    """The handler answers 101 with the body unread: 500 with
    `connection: close`, the connection closes, and no body byte is taken
    for the new protocol."""
    var handler = _Upgrader()
    var rig = _Rig()
    _send(
        rig.peer,
        "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n"
        + "Connection: Upgrade\r\nContent-Length: 4\r\n\r\nbody",
    )
    assert_false(rig.step(handler))
    assert_equal(handler.upgraded_calls, 0)
    var answer = _text(_read_all(rig.peer).data)
    _assert_500(answer)
    assert_true(answer.find("connection: close\r\n") >= 0, answer)
    _ = rig^  # the client end lives to here


def test_a_101_to_a_client_that_closed_closes_without_upgraded() raises:
    """The client sent its offer and closed: the 101 cannot be written, the
    round drops the connection, and `upgraded` is not called."""
    var handler = _Upgrader()
    var rig = _Rig()
    _send(rig.peer, _OFFER)
    rig.close_peer()
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(handler.upgraded_calls, 0)
    _ = rig^  # the client end lives to here


def test_a_101_behind_a_parked_100_continue_closes_without_upgraded() raises:
    """The client does not read, so the 100 Continue parks: the 101 cannot
    follow it at once, the connection closes, and `upgraded` is not
    called."""
    var handler = _Upgrader()
    var rig = _Rig()
    _fill_until_full(rig.entry._fd)
    _send(
        rig.peer,
        "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n"
        + "Connection: Upgrade\r\nExpect: 100-continue\r\n\r\n",
    )
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(handler.upgraded_calls, 0)
    _ = rig^  # the client end lives to here


# -----------------------------------------------------------------------------
# Closing.
# -----------------------------------------------------------------------------


def _assert_closed_after_101(peer: Int32) raises:
    var got = _read_all(peer)
    assert_equal(_text(got.data), _SWITCH)
    assert_true(got.eof)


def test_a_handler_without_upgraded_closes_the_connection_after_the_101() raises:
    """The trait's default `upgraded` drops the connection: the client reads
    the 101, then the end of the stream."""
    var handler = _NoUpgrade()
    var rig = _Rig()
    _send(rig.peer, _OFFER)
    assert_false(rig.step(handler))
    _assert_closed_after_101(rig.peer)
    _ = rig^  # the client end lives to here


def test_a_raise_from_upgraded_closes_the_connection() raises:
    """`upgraded` raises: the connection it was given is closed."""
    var handler = _Upgrader()
    handler.fail_upgraded = True
    var rig = _Rig()
    _send(rig.peer, _OFFER)
    assert_false(rig.step(handler))
    assert_equal(handler.upgraded_calls, 1)
    assert_false(Bool(handler.conn))
    _assert_closed_after_101(rig.peer)
    _ = rig^  # the client end lives to here


def test_dropping_the_upgraded_connection_closes_it() raises:
    """The handler drops the connection it kept: the client reads the end of
    the stream."""
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    handler.conn = None
    _assert_closed_after_101(rig.peer)
    _ = rig^  # the client end lives to here


# -----------------------------------------------------------------------------
# read and write.
# -----------------------------------------------------------------------------


def test_read_refuses_an_empty_buffer_and_reads_nothing() raises:
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, _bytes("ab"))
    var conn = handler.conn.take()
    var empty = List[UInt8]()
    with assert_raises(contains="the buffer is empty"):
        _ = conn.read(Span(empty), 0)
    assert_equal(_text(_read_conn(conn, 2)), "ab")
    _ = rig^


def test_read_with_nothing_within_the_wait_raises() raises:
    """Nothing queued and a 0 ms wait: the read raises, naming the wait."""
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    var conn = handler.conn.take()
    var buf = List[UInt8](length=8, fill=UInt8(0))
    with assert_raises(contains="no bytes arrived within 0 ms"):
        _ = conn.read(Span(buf), 0)
    _ = rig^


def test_read_returns_0_when_the_client_ends_its_side() raises:
    """The client reads the 101, then closes: the read finds the end of the
    stream."""
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    var conn = handler.conn.take()
    assert_equal(_text(_read_all(rig.peer).data), _SWITCH)
    rig.close_peer()
    var buf = List[UInt8](length=8, fill=UInt8(0))
    assert_equal(conn.read(Span(buf), 0), 0)
    _ = rig^  # the client end lives to here


def _set_linger_zero(fd: Int32) raises:
    """SO_LINGER {on, 0 seconds}: closing `fd` then resets the connection."""
    comptime assert (
        CompilationTarget.is_linux() or CompilationTarget.is_macos()
    ), "SOL_SOCKET and SO_LINGER are known for Linux and macOS only"
    var level = Int32(1)
    var opt = Int32(13)
    comptime if CompilationTarget.is_macos():
        level = Int32(0xFFFF)
        opt = Int32(0x80)
    var linger = Array[Int32, 2](fill=Int32(0))
    linger[0] = Int32(1)
    # SAFETY: `linger` is a stack local read synchronously by setsockopt(2);
    # nothing retains the pointer.
    var rc = external_call["setsockopt", Int32](
        fd, level, opt, linger.unsafe_ptr().bitcast[UInt8](), UInt32(8)
    )
    if rc < 0:
        raise Error("setsockopt(SO_LINGER) failed")


def test_read_raises_when_the_connection_is_reset() raises:
    """The client on loopback TCP closes with SO_LINGER {1, 0} and the 101
    unread: the kernel resets the connection, the server's read fails, and
    `read` raises."""
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    var tcp = _connect_tcp(server.local_port())
    var handler = _Upgrader()
    _send(tcp.fd(), _OFFER)
    for _ in range(100):
        _step(server, handler)
        if handler.conn:
            break
    assert_equal(handler.upgraded_calls, 1)
    var conn = handler.conn.take()
    _set_linger_zero(tcp.fd())
    _ = tcp^  # the drop closes the descriptor, which resets
    var buf = List[UInt8](length=8, fill=UInt8(0))
    with assert_raises(contains="the read failed"):
        _ = conn.read(Span(buf), -1)  # waits for the reset, however long
    _ = server^


def test_write_sends_nothing_for_an_empty_buffer_and_0_when_full() raises:
    """An empty buffer sends nothing; once the socket is full, a write takes
    0 bytes and does not raise."""
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    var conn = handler.conn.take()
    var empty = List[UInt8]()
    assert_equal(conn.write(Span(empty)), 0)
    var junk = List[UInt8](length=65536, fill=UInt8(ord("j")))
    var sent = 1
    for _ in range(10_000):
        sent = conn.write(Span(junk))
        if sent == 0:
            break
    assert_equal(sent, 0)
    _ = rig^


def test_write_raises_when_the_client_has_closed() raises:
    var handler = _Upgrader()
    var rig = _upgraded_rig(handler, List[UInt8]())
    var conn = handler.conn.take()
    rig.close_peer()
    var data = _bytes("late")
    with assert_raises(contains="the send failed"):
        _ = conn.write(Span(data))
    _ = rig^  # the client end lives to here


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_conn_limits.mojo: what one client may hold open on an `HttpServer`
# =============================================================================
#
# `HttpServerConfig.limits` (`ConnectionLimits`, conn_limits.mojo): a cap on
# connections that stops the accepting, a header, a read and a write time
# limit, and the drain of HTTP/1.1 connections. A real server on a loopback
# port the kernel picks, driven one poll at a time through
# `serve_one_iteration_dispatch`, with clients in this process. The server
# reads the time from a `ManualClock` the test moves, so every limit is
# crossed by moving the clock, never by waiting: no test sleeps or asserts
# how long anything took. A cut connection is seen as the client's end of
# stream with nothing read, and as its removal from the server's table.
#
# The behaviour each test holds:
#   * at a cap of 256 the 257th connection waits in the kernel's queue
#     unanswered, and is accepted and answered once a connection ends;
#   * a request head that arrives too slowly is cut at its limit, not a
#     nanosecond before, even though its bytes keep coming;
#   * a connection that sends nothing is cut at the header limit;
#   * the header clock starts again at the end of each answer, so an idle
#     keep-alive connection is cut a header limit after its last answer;
#   * a connection that makes no progress is cut at the read limit, and
#     each arrival of bytes starts that limit again;
#   * a client that never reads its answer is cut at the write limit, and
#     the header clock does not run while the answer is parked; a client
#     that reads a little starts the write limit again;
#   * a clock behind a connection's stamp is not a limit run out;
#   * with no limit set nothing is cut, however far the clock moves;
#   * a client that sends its request and shuts its sending side still
#     gets the answer, with every limit set, and is then closed;
#   * a drain accepts nothing new, closes an idle connection at once,
#     answers a connection that is mid-head with `Connection: close`, lets a
#     parked answer drain and then closes it without serving what was
#     pipelined behind it, and cuts what is left at its time limit.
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
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse, serialize_response
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.conn_limits import ConnectionLimits, _over
from http_server.connection import CONN_STATE_WAITING_FOR_WRITABLE
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(2_000)
comptime _S: UInt64 = 1_000_000_000
"""One second of the manual clock."""
comptime _BIG = 256 * 1024
"""The answer to `/big`: far more than a 4 KiB send buffer takes."""
comptime _Server = HttpServer[NoopGrpcDispatch, ManualClock]


struct _Echo(RequestDispatcher):
    """Answers each request with its path; `/big` with `_BIG` bytes."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        if req.path == "/big":
            var r = HttpResponse(status=Int32(200))
            r.body = List[UInt8](length=_BIG, fill=UInt8(97))
            return r^
        return HttpResponse.ok(String(req.path))


# -----------------------------------------------------------------------------
# Clients.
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


def _ok_text(body: String) -> String:
    var b = List[UInt8]()
    serialize_response(HttpResponse.ok(body), b)
    return _text(b)


def _last_ok_text(body: String) -> String:
    """The answer `_ok_text(body)` marked as the connection's last."""
    var r = HttpResponse.ok(body)
    r.headers[String("connection")] = String("close")
    var b = List[UInt8]()
    serialize_response(r, b)
    return _text(b)


def _send(fd: Int32, s: String) raises:
    """Write all of `s`; the socket must take it in one go."""
    var b = _bytes(s)
    var r = try_io_write(fd, Span(b))
    if not r.is_ready() or Int(r.value()) != len(b):
        raise Error("the client could not send its bytes")


def _close(fd: Int32):
    close_fd(fd)


struct _Reader(Movable):
    """What a client has read, and whether the server ended the stream."""

    var got: List[UInt8]
    var eof: Bool

    def __init__(out self):
        self.got = List[UInt8]()
        self.eof = False

    def drain(mut self, fd: Int32):
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        while True:
            var r = try_io_read(fd, Span(buf))
            if r.is_would_block():
                return
            if not r.is_ready() or Int(r.value()) == 0:
                self.eof = True
                return
            for i in range(Int(r.value())):
                self.got.append(buf[i])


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


# -----------------------------------------------------------------------------
# The server.
# -----------------------------------------------------------------------------


def _server(limits: ConnectionLimits, clock: ManualClock) raises -> _Server:
    var config = HttpServerConfig.default_ephemeral()
    config.limits = limits
    return _Server(
        config=config,
        router=Router(),
        grpc=NoopGrpcDispatch(),
        clock=clock.copy(),
    )


def _step(mut server: _Server, mut d: _Echo, n: Int = 1) raises:
    for _ in range(n):
        _ = server.serve_one_iteration_dispatch[_Echo, _Rt](d, _POLL_US)


def _accept(mut server: _Server, mut d: _Echo, want: Int) raises:
    for _ in range(200):
        _step(server, d)
        if server.live_conn_count() == want:
            return
    raise Error(
        "the server holds "
        + String(server.live_conn_count())
        + " connections, not "
        + String(want)
    )


def _read_until(
    mut server: _Server, mut d: _Echo, fd: Int32, mut r: _Reader, want: String
) raises:
    """Serve until the client has read `len(want)` bytes or its stream
    ended, then hold it to exactly `want`."""
    for _ in range(400):
        _step(server, d)
        r.drain(fd)
        if len(r.got) >= len(want.as_bytes()) or r.eof:
            break
    assert_equal(_text(r.got), want)


def _assert_cut(mut server: _Server, mut d: _Echo, fd: Int32, remaining: Int) raises:
    """The connection of `fd` is closed with nothing more written: the
    server holds `remaining` connections and the client reads only its end
    of stream."""
    var r = _Reader()
    for _ in range(50):
        _step(server, d)
        r.drain(fd)
        if r.eof:
            break
    assert_true(r.eof, "the connection was not closed")
    assert_equal(_text(r.got), String(""))
    assert_equal(server.live_conn_count(), remaining)


def _assert_kept(mut server: _Server, mut d: _Echo, fd: Int32, live: Int) raises:
    """The connection of `fd` is still open after several iterations."""
    var r = _Reader()
    _step(server, d, 5)
    r.drain(fd)
    assert_false(r.eof, "the connection was closed")
    assert_equal(server.live_conn_count(), live)


def _settle(mut server: _Server, mut d: _Echo) raises:
    """Serve, with the clock held, until the parked answer of connection 0
    has stopped moving for 25 iterations in a row. A kernel may go on moving
    bytes, and raising writable events, for a while after a write first
    meets a full buffer (the client's receive and acknowledgement path is
    asynchronous to the writer). The server counts each such event as
    progress and restarts the write limit, so a test that then moves the
    clock must first let the answer come to rest. No time is asserted: the
    wait is a count of iterations that moved no byte."""
    var last = server._conns[0]._pending_off
    var calm = 0
    for _ in range(1000):
        _step(server, d)
        var off = server._conns[0]._pending_off
        if off == last:
            calm += 1
            if calm >= 25:
                return
        else:
            last = off
            calm = 0
    raise Error("the parked answer never came to rest")


def _park(mut server: _Server, mut d: _Echo) raises:
    """Serve until connection 0 holds a parked answer, then let it settle."""
    for _ in range(50):
        _step(server, d)
        if server._conns[0]._state == CONN_STATE_WAITING_FOR_WRITABLE:
            break
    assert_equal(server._conns[0]._state, CONN_STATE_WAITING_FOR_WRITABLE)
    _settle(server, d)


def _limits() -> ConnectionLimits:
    return ConnectionLimits.none()


# -----------------------------------------------------------------------------
# The connection cap.
# -----------------------------------------------------------------------------


def test_the_257th_connection_waits_at_a_cap_of_256() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.max_connections = 256
    var server = _server(limits, clock)
    var d = _Echo()
    var clients = List[Int32]()
    # The server takes the clients in batches, so the kernel's listen queue
    # never holds more than one batch: macOS clamps the backlog to
    # kern.ipc.somaxconn (128 by default) where Linux gives the 4096 asked
    # for, and a client past the queue's size would be dropped, not queued.
    for _ in range(257):
        clients.append(_connect(server.local_port()))
        if len(clients) % 64 == 0 and len(clients) <= 256:
            _accept(server, d, len(clients))
    # The 257th was connected with 256 already held: it is the one client
    # in the kernel's queue, not in the server's table.
    _accept(server, d, 256)
    # The 257th is in the kernel's queue, not the server's table: its request
    # is not read, and stepping on accepts nothing more.
    _send(clients[256], "GET /late HTTP/1.1\r\nHost: x\r\n\r\n")
    var late = _Reader()
    for _ in range(20):
        _step(server, d)
        late.drain(clients[256])
    assert_equal(len(late.got), 0)
    assert_false(late.eof)
    assert_equal(server.live_conn_count(), 256)
    # One connection ends: the queued one takes its place and is answered.
    _close(clients[0])
    _read_until(server, d, clients[256], late, _ok_text("/late"))
    assert_equal(server.live_conn_count(), 256)
    for i in range(1, 257):
        _close(clients[i])


# -----------------------------------------------------------------------------
# The header limit.
# -----------------------------------------------------------------------------


def test_a_slow_header_is_cut_at_its_limit_on_the_manual_clock() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.header_timeout_ns = 10 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    _send(fd, "GET /slow HTTP/1.1\r\nHo")
    _step(server, d, 3)
    clock.advance_ns(10 * _S - 1)
    _assert_kept(server, d, fd, 1)
    # More of the head arrives: it is progress, but the head is still late.
    _send(fd, "st: x")
    _step(server, d, 3)
    _assert_kept(server, d, fd, 1)
    clock.advance_ns(1)
    _assert_cut(server, d, fd, 0)
    _close(fd)


def test_a_connection_that_sends_nothing_is_cut_at_the_header_limit() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.header_timeout_ns = 10 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    clock.advance_ns(10 * _S - 1)
    _assert_kept(server, d, fd, 1)
    clock.advance_ns(1)
    _assert_cut(server, d, fd, 0)
    _close(fd)


def test_the_header_clock_starts_again_after_each_answer() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.header_timeout_ns = 10 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    clock.advance_ns(6 * _S)
    _send(fd, "GET /first HTTP/1.1\r\nHost: x\r\n\r\n")
    var r = _Reader()
    _read_until(server, d, fd, r, _ok_text("/first"))
    # 16 s since the accept, 10 s since the answer: idle for its whole limit.
    clock.advance_ns(10 * _S - 1)
    _assert_kept(server, d, fd, 1)
    clock.advance_ns(1)
    _assert_cut(server, d, fd, 0)
    _close(fd)


# -----------------------------------------------------------------------------
# The read and write limits.
# -----------------------------------------------------------------------------


def test_a_stalled_connection_is_cut_at_the_read_limit_and_progress_restarts_it() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.read_timeout_ns = 10 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    _send(fd, "GET /trickle HTTP/1.1\r\n")
    _step(server, d, 3)
    clock.advance_ns(9 * _S)
    _send(fd, "Host: x\r\n")
    _step(server, d, 3)
    # 18 s since the accept, 9 s since the last bytes.
    clock.advance_ns(9 * _S)
    _assert_kept(server, d, fd, 1)
    clock.advance_ns(_S - 1)
    _assert_kept(server, d, fd, 1)
    clock.advance_ns(1)
    _assert_cut(server, d, fd, 0)
    _close(fd)


def test_a_client_that_never_reads_is_cut_at_the_write_limit() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.write_timeout_ns = 5 * _S
    limits.header_timeout_ns = 2 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port(), small=True)
    _accept(server, d, 1)
    set_so_sndbuf(server._conns[0].fd(), Int32(4096))
    _send(fd, "GET /big HTTP/1.1\r\nHost: x\r\n\r\n")
    _park(server, d)
    # Past the header limit since the accept: a parked answer is not
    # waiting for a head, so only the write limit counts.
    clock.advance_ns(5 * _S - 1)
    _step(server, d, 5)
    assert_equal(server.live_conn_count(), 1)
    clock.advance_ns(1)
    _step(server, d, 5)
    assert_equal(server.live_conn_count(), 0)
    _close(fd)


def test_a_slow_reader_that_makes_progress_restarts_the_write_limit() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.write_timeout_ns = 5 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port(), small=True)
    _accept(server, d, 1)
    set_so_sndbuf(server._conns[0].fd(), Int32(4096))
    _send(fd, "GET /big HTTP/1.1\r\nHost: x\r\n\r\n")
    _park(server, d)
    clock.advance_ns(4 * _S)
    var r = _Reader()
    r.drain(fd)  # the client reads some: the server can write again
    assert_true(len(r.got) > 0, "the client read nothing")
    _settle(server, d)
    assert_equal(server.live_conn_count(), 1)
    assert_equal(server._conns[0]._state, CONN_STATE_WAITING_FOR_WRITABLE)
    # 8 s since the answer parked, 4 s since the client last read.
    clock.advance_ns(4 * _S)
    _step(server, d, 5)
    assert_equal(server.live_conn_count(), 1)
    clock.advance_ns(_S)
    _step(server, d, 5)
    assert_equal(server.live_conn_count(), 0)
    _close(fd)


def test_a_clock_behind_a_connections_stamp_cuts_nothing() raises:
    # A limit runs out only once the clock has passed the stamp by the
    # limit; a clock behind the stamp (now < since) is not a wrapped,
    # enormous wait.
    assert_false(_over(UInt64(5), UInt64(9), UInt64(1)))
    assert_false(_over(UInt64(9), UInt64(5), UInt64(5)))
    assert_true(_over(UInt64(10), UInt64(5), UInt64(5)))
    assert_false(_over(UInt64.MAX, UInt64(0), UInt64(0)))  # 0: no limit


def test_with_no_limit_nothing_is_cut() raises:
    var clock = ManualClock()
    var server = _server(_limits(), clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    _send(fd, "GET /never HTTP/1.1\r\n")
    _step(server, d, 3)
    clock.advance_ns(UInt64.MAX)
    _assert_kept(server, d, fd, 1)
    _close(fd)


def test_a_client_that_shuts_its_sending_side_still_gets_the_answer() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.header_timeout_ns = 10 * _S
    limits.read_timeout_ns = 10 * _S
    limits.write_timeout_ns = 10 * _S
    limits.max_requests = 10
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    _send(fd, "GET /half HTTP/1.1\r\nHost: x\r\n\r\n")
    shutdown_write(fd)
    var r = _Reader()
    _read_until(server, d, fd, r, _ok_text("/half"))
    for _ in range(50):
        _step(server, d)
        r.drain(fd)
        if r.eof:
            break
    assert_true(r.eof, "the connection was not closed after the answer")
    assert_equal(server.live_conn_count(), 0)
    _close(fd)


# -----------------------------------------------------------------------------
# The drain.
# -----------------------------------------------------------------------------


def test_a_drain_closes_the_idle_and_answers_the_busy_with_connection_close() raises:
    var clock = ManualClock()
    var server = _server(_limits(), clock)
    var d = _Echo()
    var idle = _connect(server.local_port())
    var busy = _connect(server.local_port())
    _accept(server, d, 2)
    _send(idle, "GET /done HTTP/1.1\r\nHost: x\r\n\r\n")
    var r_idle = _Reader()
    _read_until(server, d, idle, r_idle, _ok_text("/done"))
    _send(busy, "GET /mid HTTP/1.1\r\nHo")
    _step(server, d, 3)
    server.begin_drain()
    server.begin_drain()
    _assert_cut(server, d, idle, 1)
    assert_false(server.is_drained())
    # A new client is not accepted while the server drains.
    var late = _connect(server.local_port())
    _step(server, d, 5)
    assert_equal(server.live_conn_count(), 1)
    _send(busy, "st: x\r\n\r\n")
    var r_busy = _Reader()
    _read_until(server, d, busy, r_busy, _last_ok_text("/mid"))
    for _ in range(50):
        _step(server, d)
        r_busy.drain(busy)
        if r_busy.eof:
            break
    assert_true(r_busy.eof, "the busy connection was not closed")
    assert_true(server.is_drained())
    _close(idle)
    _close(busy)
    _close(late)


def test_a_drain_lets_a_parked_answer_finish_and_serves_nothing_behind_it() raises:
    var clock = ManualClock()
    var server = _server(_limits(), clock)
    var d = _Echo()
    var fd = _connect(server.local_port(), small=True)
    _accept(server, d, 1)
    set_so_sndbuf(server._conns[0].fd(), Int32(4096))
    _send(fd, "GET /big HTTP/1.1\r\nHost: x\r\n\r\nGET /behind HTTP/1.1\r\nHost: x\r\n\r\n")
    for _ in range(50):
        _step(server, d)
        if server._conns[0]._state == CONN_STATE_WAITING_FOR_WRITABLE:
            break
    assert_equal(server._conns[0]._state, CONN_STATE_WAITING_FOR_WRITABLE)
    server.begin_drain()
    _step(server, d)
    assert_equal(server.live_conn_count(), 1)
    var r = _Reader()
    for _ in range(2000):
        _step(server, d)
        r.drain(fd)
        if r.eof:
            break
    assert_true(r.eof, "the connection was not closed after its answer")
    var t = _text(r.got)
    assert_true(t.startswith("HTTP/1.1 200 OK\r\n"), "no answer")
    assert_equal(t.find("/behind").or_else(-1), -1)
    assert_true(len(r.got) > _BIG, "the parked answer was cut short")
    assert_true(server.is_drained())
    _close(fd)


def test_a_drain_cuts_what_is_left_at_its_time_limit() raises:
    var clock = ManualClock()
    var limits = _limits()
    limits.drain_timeout_ns = 5 * _S
    var server = _server(limits, clock)
    var d = _Echo()
    var fd = _connect(server.local_port())
    _accept(server, d, 1)
    _send(fd, "GET /stuck HTTP/1.1\r\n")
    _step(server, d, 3)
    clock.advance_ns(_S)
    server.begin_drain()
    clock.advance_ns(5 * _S - 1)
    _assert_kept(server, d, fd, 1)
    assert_false(server.is_drained())
    clock.advance_ns(1)
    _assert_cut(server, d, fd, 0)
    assert_true(server.is_drained())
    _close(fd)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

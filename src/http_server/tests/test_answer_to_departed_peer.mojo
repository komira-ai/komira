# =============================================================================
# test_answer_to_departed_peer.mojo
# =============================================================================
#
# A client sends its request and closes before the server writes the answer.
# Writing the answer fails, the round drops the connection, and the process
# lives, on Linux and on macOS, over a Unix stream socket and over a TCP
# connection, through the buffered round and the streamed one.
#
# A TCP case runs each round when the server's end is readable, as the serve
# loop does: macOS delivers loopback TCP bytes after the send that queued
# them returns, so a round run at once may find nothing to read yet. Unix
# stream sockets deliver within the send on both systems.
#
# Each connection's server end comes from a plain `socketpair` or `accept`
# call and is handed to `TcpStream`, as a test rig or a caller with its own
# descriptor does: nothing but the wrap sets SO_NOSIGPIPE on it, which macOS
# needs (it has no MSG_NOSIGNAL). SIGPIPE is set back to its default (end
# the process) before each case, so a case passes only when no write raises
# it.
# =============================================================================

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from http_core.codec.h1.limits import ParseLimits
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.connection import ConnEntry, REQ_BUF_BYTES
from http_server.dispatch import RequestDispatcher, serve_read_round_dispatch
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_read_round_streamed,
)
from http_server.request_body import RequestBodyReader


comptime _Rt = BlockingRuntime[NoopSink]
comptime _AF_UNIX: Int32 = Int32(1)
comptime _AF_INET: Int32 = Int32(2)
comptime _SOCK_STREAM: Int32 = Int32(1)
comptime _SIGPIPE: Int32 = Int32(13)
comptime _SIG_DFL: Int64 = Int64(0)
comptime _PIPELINED = 32
"""Requests the TCP client sends before it closes: the first answer may
still be taken by the socket (the client's reset is not in yet), a later
one meets the closed peer."""


struct _Count(RequestDispatcher, StreamedRequestDispatcher):
    """Answers 200 to every request and counts the calls."""

    var calls: Int

    def __init__(out self):
        self.calls = 0

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("answered"))

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("answered"))


def _default_sigpipe():
    """SIGPIPE back to its default disposition, which ends the process."""
    # FFI-BOUNDARY: signal(2) takes an int and SIG_DFL, the integer 0 in the
    # handler slot. No pointer crosses.
    _ = external_call["signal", Int64](_SIGPIPE, _SIG_DFL)


def _close(fd: Int32):
    if fd >= Int32(0):
        _ = external_call["close", Int32](fd)


def _nonblocking(fd: Int32) raises:
    if external_call["komira_fcntl_set_nonblock", Int32](fd) < Int32(0):
        raise Error("set_nonblock failed")


def _wait_readable(fd: Int32) raises:
    """Wait, without a time limit, until `fd` has bytes, its end, or an error
    to read: what the serve loop waits for before it runs a round. The
    client of every TCP case has closed, so its end always arrives."""
    var pfd = Array[Int32, 2](fill=Int32(0))
    pfd[0] = fd
    pfd[1] = Int32(1)  # events = POLLIN, revents = 0
    # SAFETY: `pfd` is a stack local holding one struct pollfd {int; short;
    # short} that outlives the call; poll(2) writes only its revents.
    if external_call["poll", Int32](
        pfd.unsafe_ptr(), UInt64(1), Int32(-1)
    ) < Int32(0):
        raise Error("poll() failed")


def _send(fd: Int32, s: String) raises:
    var b = List[UInt8](s.as_bytes())
    var r = try_io_write(fd, Span(b))
    if not r.is_ready() or Int(r.value()) != len(b):
        raise Error("the client could not send its request")


def _unix_pair() raises -> Array[Int32, 2]:
    """A Unix stream socketpair, both ends non-blocking: the server's end
    first."""
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a stack local that outlives the call; socketpair(2)
    # writes two ints into it and keeps nothing.
    if external_call["socketpair", Int32](
        _AF_UNIX, _SOCK_STREAM, Int32(0), pair.unsafe_ptr()
    ) < Int32(0):
        raise Error("socketpair(AF_UNIX, SOCK_STREAM) failed")
    _nonblocking(pair[0])
    _nonblocking(pair[1])
    return pair^


def _loopback_addr(port: UInt16) -> Array[UInt8, 16]:
    """A sockaddr_in for 127.0.0.1:`port`. macOS opens it with a length
    byte and a one-byte family; Linux with a two-byte family."""
    var a = Array[UInt8, 16](fill=UInt8(0))
    comptime if CompilationTarget.is_macos():
        a[0] = UInt8(16)
        a[1] = UInt8(_AF_INET)
    else:
        a[0] = UInt8(_AF_INET)
    a[2] = UInt8((Int(port) >> 8) & 0xFF)
    a[3] = UInt8(Int(port) & 0xFF)
    a[4] = UInt8(127)
    a[7] = UInt8(1)
    return a^


def _tcp_pair() raises -> Array[Int32, 2]:
    """A loopback TCP connection made with plain system calls, both ends
    non-blocking: the accepted (server's) end first."""
    var listener = external_call["socket", Int32](
        _AF_INET, _SOCK_STREAM, Int32(0)
    )
    if listener < Int32(0):
        raise Error("socket() failed")
    var addr = _loopback_addr(UInt16(0))
    # SAFETY: `addr`, `bound`, `to` and `size` are stack locals that outlive
    # each call; the kernel reads or writes at most 16 bytes of an address and
    # one length, and keeps no pointer.
    if external_call["bind", Int32](
        listener, addr.unsafe_ptr(), UInt32(16)
    ) < Int32(0) or external_call["listen", Int32](
        listener, Int32(1)
    ) < Int32(0):
        _close(listener)
        raise Error("bind() or listen() on loopback failed")
    var bound = Array[UInt8, 16](fill=UInt8(0))
    var size = Array[UInt32, 1](fill=UInt32(16))
    if external_call["getsockname", Int32](
        listener, bound.unsafe_ptr(), size.unsafe_ptr()
    ) < Int32(0):
        _close(listener)
        raise Error("getsockname() failed")
    var port = UInt16((Int(bound[2]) << 8) | Int(bound[3]))
    var client = external_call["socket", Int32](
        _AF_INET, _SOCK_STREAM, Int32(0)
    )
    var to = _loopback_addr(port)
    if client < Int32(0) or external_call["connect", Int32](
        client, to.unsafe_ptr(), UInt32(16)
    ) < Int32(0):
        _close(client)
        _close(listener)
        raise Error("connect() to the loopback listener failed")
    # A blocking accept: the connection is already queued.
    size[0] = UInt32(16)
    var server = external_call["accept", Int32](
        listener, bound.unsafe_ptr(), size.unsafe_ptr()
    )
    _close(listener)
    if server < Int32(0):
        _close(client)
        raise Error("accept() failed")
    _nonblocking(server)
    _nonblocking(client)
    var pair = Array[Int32, 2](fill=Int32(-1))
    pair[0] = server
    pair[1] = client
    return pair^


struct _Conn(Movable):
    """The server's end of a connection, wrapped as a serve loop holds it,
    and the round's state."""

    var entry: ConnEntry
    var io: Array[UInt8, REQ_BUF_BYTES]
    var reactor: Reactor[NoopSink]
    var reqs: Int64
    var sent: Int64

    def __init__(out self, fd: Int32) raises:
        self.entry = ConnEntry(
            stream=TcpStream(fd), reg=RegistrationHandle(_fd=fd)
        )
        self.io = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
        self.reactor = Reactor[NoopSink](
            NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
        )
        self.reqs = Int64(0)
        self.sent = Int64(0)

    def buffered(mut self, mut handler: _Count) -> Bool:
        """One buffered round; True while the connection stays open."""
        return serve_read_round_dispatch[_Count, _Rt](
            self.entry,
            self.reactor,
            self.io,
            ParseLimits.defaults(),
            True,
            handler,
            self.reqs,
            self.sent,
            String(),
        )

    def streamed(mut self, mut handler: _Count) -> Bool:
        """One streamed round; True while the connection stays open."""
        return serve_read_round_streamed[_Count, _Rt](
            self.entry,
            self.reactor,
            self.io,
            ParseLimits.defaults(),
            True,
            1000,
            handler,
            self.reqs,
            self.sent,
            String(),
        )


comptime _GET = "GET /gone HTTP/1.1\r\nHost: x\r\n\r\n"


def _pipelined() -> String:
    var wire = String()
    for _ in range(_PIPELINED):
        wire += _GET
    return wire^


# -----------------------------------------------------------------------------
# A Unix stream socket: the first write meets the closed peer.
# -----------------------------------------------------------------------------


def test_a_buffered_answer_to_a_departed_unix_peer_drops_the_connection() raises:
    _default_sigpipe()
    var pair = _unix_pair()
    var conn = _Conn(pair[0])
    var handler = _Count()
    _send(pair[1], _GET)
    _close(pair[1])
    assert_false(conn.buffered(handler))
    assert_equal(handler.calls, 1)
    assert_equal(conn.reqs, Int64(0))


def test_a_streamed_answer_to_a_departed_unix_peer_drops_the_connection() raises:
    _default_sigpipe()
    var pair = _unix_pair()
    var conn = _Conn(pair[0])
    var handler = _Count()
    _send(pair[1], _GET)
    _close(pair[1])
    assert_false(conn.streamed(handler))
    assert_equal(handler.calls, 1)
    assert_equal(conn.reqs, Int64(0))


def test_a_100_continue_to_a_departed_unix_peer_drops_the_connection() raises:
    """The interim answer is the first write; it fails, and the handler never
    runs."""
    _default_sigpipe()
    var pair = _unix_pair()
    var conn = _Conn(pair[0])
    var handler = _Count()
    _send(
        pair[1],
        "PUT /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 3\r\n\r\n",
    )
    _close(pair[1])
    assert_false(conn.streamed(handler))
    assert_equal(handler.calls, 0)


# -----------------------------------------------------------------------------
# TCP: the client closes with pipelined requests unanswered. Each round runs
# when the server's end is readable. The requests arrive together, so the
# round answers them back to back with no read between the writes: an early
# answer may be taken before the client's reset arrives, a later one meets
# the closed peer. (A reset or end that only arrived after every answer ends
# the connection at the next round's read instead: on macOS every answer may
# be taken first. The write to a departed TCP peer as such is held by
# async_rt's test_wrapped_socket_departed_peer, which writes until EPIPE.)
# -----------------------------------------------------------------------------


def test_buffered_answers_to_a_departed_tcp_peer_drop_the_connection() raises:
    _default_sigpipe()
    var pair = _tcp_pair()
    var conn = _Conn(pair[0])
    var handler = _Count()
    _send(pair[1], _pipelined())
    _close(pair[1])
    var open = True
    for _ in range(_PIPELINED):
        _wait_readable(pair[0])
        open = conn.buffered(handler)
        if not open:
            break
    assert_false(open, "the connection outlived every answer")
    assert_true(handler.calls >= 1)


def test_streamed_answers_to_a_departed_tcp_peer_drop_the_connection() raises:
    _default_sigpipe()
    var pair = _tcp_pair()
    var conn = _Conn(pair[0])
    var handler = _Count()
    _send(pair[1], _pipelined())
    _close(pair[1])
    var open = True
    for _ in range(_PIPELINED):
        _wait_readable(pair[0])
        open = conn.streamed(handler)
        if not open:
            break
    assert_false(open, "the connection outlived every answer")
    assert_true(handler.calls >= 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

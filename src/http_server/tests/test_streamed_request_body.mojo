# =============================================================================
# test_streamed_request_body.mojo: a request body the handler pulls in pieces
# =============================================================================
#
# `serve_read_round_streamed` (dispatch_streamed.mojo) calls a
# `StreamedRequestDispatcher` as soon as a request's head is parsed. The
# handler gets the head in `req` and pulls the body itself through a
# `RequestBodyReader` (request_body.mojo), one buffer at a time; the round
# reads the socket only when the handler asks, so a slow handler holds the
# client back. `max_body_bytes` does not apply: the body is never held whole.
#
# Each test drives the round against the server end of an AF_UNIX socketpair
# in this process (no network, no clock): a byte the peer writes is readable
# when the write returns. A handler that holds the peer's descriptor sends
# bytes from inside the handler, so a test can tell what had been sent when
# the handler ran. The one wait is the stalled-body case, whose idle wait is
# 1 ms and whose client never sends the rest.
#
# The behaviour each test holds:
#   * a body larger than `max_body_bytes`, with a Content-Length or chunked,
#     reaches the handler in pieces no larger than its buffer, every byte in
#     order; the buffered round refuses the same request with 413;
#   * the handler runs when only the head has arrived, and the body it then
#     sends through the client end reaches it;
#   * `Expect: 100-continue` is answered before the handler runs, or refused
#     with 417 when the server does not send it;
#   * a request with no body reads its end at once;
#   * a pipelined request after a streamed body, of either framing, is
#     answered on the same connection;
#   * a body the handler leaves unread closes the connection after the
#     answer, which says `connection: close`, and no body byte is read as a
#     request;
#   * a body cut short (an end of stream or a reset), or stalled past the
#     idle wait, drops the connection unanswered, whatever the handler
#     answers;
#   * malformed chunk framing is answered 400, whatever the handler answers;
#   * a handler that raises is answered 500;
#   * an empty buffer is refused and reads nothing; a failed read raises the
#     same failure on every later read;
#   * a head split across reads is answered once whole, and a chunk-size
#     line split across reads is joined; a malformed head is answered 400,
#     and a head that fills the receive buffer 431;
#   * an answer the socket cannot take parks and keeps the request read
#     behind it, or closes after it when it was the last;
#   * an answer, or the 100 Continue, to a client that closed drops the
#     connection.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from http_core.codec.h1.limits import ParseLimits
from http_core.codec.h1.parser import build_error_response_bytes
from http_core.codec.types import (
    HttpRequest,
    HttpResponse,
    serialize_response,
)
from http_server.connection import (
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
    REQ_BUF_BYTES,
)
from http_server.dispatch import RequestDispatcher, serve_read_round_dispatch
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_read_round_streamed,
)
from http_server.request_body import RequestBodyReader


comptime _Rt = BlockingRuntime[NoopSink]
comptime _CAP = 1000
"""The `max_body_bytes` every test sets: smaller than each streamed body."""
comptime _IDLE_MS = 1
"""The idle wait of the stalled-body case; other tests never wait."""


# -----------------------------------------------------------------------------
# The handler: pulls the body with a buffer of `piece_cap` bytes and answers
# 200 with the count it read.
# -----------------------------------------------------------------------------


struct _Puller(StreamedRequestDispatcher):
    var piece_cap: Int
    var peer: Int32
    """The client's descriptor, for `feed`."""
    var feed: List[UInt8]
    """Bytes the handler sends through the client before each pull, as much
    as the socket takes each time, so a body larger than the socket buffers
    of any platform reaches the server while the handler pulls it."""
    var pull: Bool
    var fail: Bool
    var keep_answering: Bool
    """Catch a failed read and answer 200 anyway."""
    var calls: Int
    var paths: List[String]
    var probe_header: String
    var interim_at_call: String
    """What the client end held when the handler ran (a 100 Continue)."""
    var pieces: List[Int]
    var body: List[UInt8]
    var errors: List[String]
    var answer_bytes: Int
    """When positive, the answer's body is this many bytes."""

    def __init__(out self, piece_cap: Int):
        self.piece_cap = piece_cap
        self.peer = Int32(-1)
        self.feed = List[UInt8]()
        self.pull = True
        self.fail = False
        self.keep_answering = False
        self.calls = 0
        self.paths = List[String]()
        self.probe_header = String()
        self.interim_at_call = String()
        self.pieces = List[Int]()
        self.body = List[UInt8]()
        self.errors = List[String]()
        self.answer_bytes = 0

    def dispatch_streamed[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        self.calls += 1
        self.paths.append(String(req.path))
        assert_equal(len(req.body), 0)
        var probe = req.headers.find(String("x-probe"))
        if probe:
            self.probe_header = probe.value()
        if self.peer >= Int32(0):
            self.interim_at_call = _text(_read_all(self.peer).data)
        if self.fail:
            raise Error("the handler failed")
        if not self.pull:
            return HttpResponse(status=Int32(403))
        var buf = List[UInt8](length=self.piece_cap, fill=UInt8(0))
        while True:
            _send_some(self.peer, self.feed)
            var n: Int
            try:
                n = body.read(Span(buf))
            except e:
                if not self.keep_answering:
                    raise e^
                self.errors.append(String(e))
                return HttpResponse.ok(String("answered anyway"))
            if n == 0:
                break
            self.pieces.append(n)
            for i in range(n):
                self.body.append(buf[i])
        if self.answer_bytes > 0:
            var big = HttpResponse(status=Int32(200))
            for _ in range(self.answer_bytes):
                big.body.append(UInt8(ord("z")))
            big.headers[String("content-length")] = String(self.answer_bytes)
            return big^
        return HttpResponse.ok(String(len(self.body)))


struct _Whole(RequestDispatcher):
    """A buffered handler, for the round `max_body_bytes` holds."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        return HttpResponse.ok(String(len(req.body)))


# -----------------------------------------------------------------------------
# Sockets and bytes.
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


def _send_some(fd: Int32, mut pending: List[UInt8]) raises:
    """Send as much of `pending` as the socket takes, and drop what was
    sent."""
    if len(pending) == 0:
        return
    var r = try_io_write(fd, Span(pending))
    if r.is_would_block():
        return
    if not r.is_ready():
        raise Error("the peer could not send its bytes")
    var rest = List[UInt8]()
    for i in range(Int(r.value()), len(pending)):
        rest.append(pending[i])
    pending = rest^


def _send(fd: Int32, s: String) raises:
    _send_bytes(fd, _bytes(s))


def _shut_write(fd: Int32) raises:
    """The client ends its side of the stream; it can still read."""
    if external_call["shutdown", Int32](fd, Int32(1)) != 0:
        raise Error("shutdown(SHUT_WR) failed")


def _close(fd: Int32):
    _ = external_call["close", Int32](fd)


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
            raise Error("the peer's read failed")
        var n = Int(r.value())
        if n == 0:
            got.eof = True
            return got^
        for i in range(n):
            got.data.append(buf[i])


def _pattern(n: Int) -> List[UInt8]:
    """`n` bytes that differ from their neighbours, so a lost, doubled or
    reordered piece shows."""
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(ord("a") + (i * 7) % 26))
    return out^


def _hex(n: Int) -> String:
    """`n` (positive) in lower-case hexadecimal, as a chunk-size line has it."""
    var out = String()
    var v = n
    while v > 0:
        var d = v % 16
        var c = ord("0") + d
        if d >= 10:
            c = ord("a") + d - 10
        out = chr(c) + out.copy()
        v = v // 16
    return out^


def _chunked(body: List[UInt8], chunk: Int) -> List[UInt8]:
    """`body` framed in chunks of `chunk` bytes, ended by the last chunk."""
    var out = List[UInt8]()
    var off = 0
    while off < len(body):
        var n = min(chunk, len(body) - off)
        out.extend(_bytes(_hex(n) + "\r\n"))
        for i in range(n):
            out.append(body[off + i])
        out.extend(_bytes("\r\n"))
        off += n
    out.extend(_bytes("0\r\n\r\n"))
    return out^


def _ok_text(body: String) -> String:
    var b = List[UInt8]()
    serialize_response(HttpResponse.ok(body), b)
    return _text(b)


def _error_text(status: Int) -> String:
    var b = List[UInt8]()
    build_error_response_bytes(UInt16(status), b)
    return _text(b)


def _limits() -> ParseLimits:
    var limits = ParseLimits.defaults()
    limits.max_body_bytes = _CAP
    return limits


# -----------------------------------------------------------------------------
# The rig: one server ConnEntry and its peer.
# -----------------------------------------------------------------------------


struct _Rig(Movable):
    var entry: ConnEntry
    var peer: Int32
    var io: Array[UInt8, REQ_BUF_BYTES]
    var reactor: Reactor[NoopSink]
    var reqs: Int64
    var sent: Int64
    var expect_continue: Bool

    def __init__(out self) raises:
        var fds = _socketpair()
        self.entry = ConnEntry(
            stream=TcpStream(fds[0]),
            reg=RegistrationHandle(_fd=fds[0]),
        )
        self.peer = fds[1]
        self.io = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
        self.reactor = Reactor[NoopSink](
            NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
        )
        self.reqs = Int64(0)
        self.sent = Int64(0)
        self.expect_continue = True

    def step(mut self, mut handler: _Puller) -> Bool:
        """One streamed round; True while the connection stays open."""
        return serve_read_round_streamed[_Puller, _Rt](
            self.entry,
            self.reactor,
            self.io,
            _limits(),
            self.expect_continue,
            _IDLE_MS,
            handler,
            self.reqs,
            self.sent,
            String(),
        )

    def whole_round(mut self) -> Bool:
        var handler = _Whole()
        return serve_read_round_dispatch[_Whole, _Rt](
            self.entry,
            self.reactor,
            self.io,
            _limits(),
            self.expect_continue,
            handler,
            self.reqs,
            self.sent,
            String(),
        )


def _head(length: Int) -> String:
    return (
        "PUT /upload HTTP/1.1\r\nHost: x\r\nX-Probe: seen\r\nContent-Length: "
        + String(length)
        + "\r\n\r\n"
    )


comptime _CHUNKED_HEAD = (
    "PUT /chunks HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"
)


# -----------------------------------------------------------------------------
# A body larger than max_body_bytes reaches the handler in pieces.
# -----------------------------------------------------------------------------


def test_a_body_larger_than_max_body_bytes_reaches_the_handler_in_pieces() raises:
    """A 20,000-byte Content-Length body, twenty times `max_body_bytes`, is
    pulled with a 1,500-byte buffer: every piece fits the buffer, there are
    as many as the body needs, and they join to the body sent. The buffered
    round refuses the same request with 413 before reading its body. The
    handler sends the body through the client as it pulls, so the test holds
    whatever the platform's socket buffers."""
    var body = _pattern(20_000)
    var rig = _Rig()
    var handler = _Puller(1500)
    handler.peer = rig.peer
    handler.feed = body.copy()
    _send(rig.peer, _head(len(body)))
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(handler.probe_header, "seen")
    assert_equal(len(handler.body), len(body))
    assert_true(handler.body == body)
    assert_true(len(handler.pieces) >= 14)
    for i in range(len(handler.pieces)):
        assert_true(handler.pieces[i] > 0)
        assert_true(handler.pieces[i] <= 1500)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("20000"))
    assert_equal(rig.reqs, Int64(1))

    var whole = _Rig()
    _send(whole.peer, _head(len(body)))
    assert_false(whole.whole_round())
    assert_equal(_text(_read_all(whole.peer).data), _error_text(413))


def test_a_chunked_body_larger_than_max_body_bytes_reaches_the_handler_in_pieces() raises:
    """A 12,000-byte body sent in 700-byte chunks, pulled with a 512-byte
    buffer, arrives whole and in order, in pieces that fit the buffer; the
    chunk framing never reaches the handler."""
    var body = _pattern(12_000)
    var rig = _Rig()
    var handler = _Puller(512)
    handler.peer = rig.peer
    handler.feed = _chunked(body, 700)
    _send(rig.peer, _CHUNKED_HEAD)
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_true(handler.body == body)
    assert_true(len(handler.pieces) >= 24)
    for i in range(len(handler.pieces)):
        assert_true(handler.pieces[i] <= 512)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("12000"))


# -----------------------------------------------------------------------------
# The handler sees the headers before the body.
# -----------------------------------------------------------------------------


def test_the_handler_sees_the_headers_before_the_body() raises:
    """The client sends only the head of a 9,000-byte request. The round
    calls the handler with that head, and the client end holds nothing else:
    the handler then sends the body itself through the client end as it
    pulls, and gets all of it. A round that waited for the body before it
    called the handler would wait out its idle wait and drop the connection,
    and the handler would never run."""
    var body = _pattern(9000)
    var rig = _Rig()
    var handler = _Puller(4096)
    handler.peer = rig.peer
    handler.feed = body.copy()
    _send(rig.peer, _head(len(body)))
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(handler.paths[0], "/upload")
    assert_equal(handler.probe_header, "seen")
    assert_true(handler.body == body)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("9000"))


def test_expect_100_continue_is_answered_before_the_handler_runs() raises:
    """With `Expect: 100-continue` the client holds its body until the
    interim answer. The 100 Continue is on the client's socket when the
    handler runs, and the body sent after it reaches the handler."""
    var body = _pattern(3000)
    var rig = _Rig()
    var handler = _Puller(1024)
    handler.peer = rig.peer
    handler.feed = body.copy()
    _send(
        rig.peer,
        "PUT /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 3000\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(handler.interim_at_call, "HTTP/1.1 100 Continue\r\n\r\n")
    assert_true(handler.body == body)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("3000"))


def test_expect_100_continue_is_refused_417_when_the_server_does_not_send_it() raises:
    var rig = _Rig()
    rig.expect_continue = False
    var handler = _Puller(1024)
    _send(
        rig.peer,
        "PUT /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 3000\r\n\r\n",
    )
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 0)
    assert_equal(_text(_read_all(rig.peer).data), _error_text(417))


# -----------------------------------------------------------------------------
# Bodies of no length, and pipelining after a streamed body.
# -----------------------------------------------------------------------------


def test_a_request_without_a_body_reads_its_end_at_once() raises:
    """A GET with no framing and a PUT with `Content-Length: 0`, pipelined in
    one send: each handler call reads the end of its body at once, and both
    are answered in order on the open connection."""
    var rig = _Rig()
    var handler = _Puller(64)
    _send(
        rig.peer,
        "GET /a HTTP/1.1\r\nHost: x\r\n\r\n"
        + "PUT /b HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 2)
    assert_equal(handler.paths[0], "/a")
    assert_equal(handler.paths[1], "/b")
    assert_equal(len(handler.pieces), 0)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("0") + _ok_text("0"))


def test_a_pipelined_request_after_a_streamed_body_is_answered() raises:
    """A Content-Length body, a chunked body and a GET, pipelined in one
    send: the bytes after each body are the next request, and all three are
    answered on the same connection, each handler call seeing only its own
    body."""
    var first = _pattern(300)
    var second = _pattern(450)
    var rig = _Rig()
    var handler = _Puller(128)
    var wire = _bytes(_head(len(first)))
    wire.extend(first.copy())
    wire.extend(_bytes(_CHUNKED_HEAD))
    wire.extend(_chunked(second, 100))
    wire.extend(_bytes("GET /last HTTP/1.1\r\nHost: x\r\n\r\n"))
    _send_bytes(rig.peer, wire)
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 3)
    assert_equal(handler.paths[0], "/upload")
    assert_equal(handler.paths[1], "/chunks")
    assert_equal(handler.paths[2], "/last")
    var both = first.copy()
    both.extend(second.copy())
    assert_true(handler.body == both)
    assert_equal(
        _text(_read_all(rig.peer).data),
        _ok_text("300") + _ok_text("750") + _ok_text("750"),
    )


def test_a_request_after_a_chunked_body_read_from_the_socket_is_answered() raises:
    """A chunked body longer than one read of the socket, with a GET behind
    it on the wire: the GET read with the body's end is answered after it.
    The handler reads what the client holds when it runs, so its second call
    finds the first answer, already sent."""
    var body = _pattern(10_000)
    var rig = _Rig()
    var handler = _Puller(4096)
    handler.peer = rig.peer
    handler.feed = _chunked(body, 3000)
    handler.feed.extend(_bytes("GET /next HTTP/1.1\r\nHost: x\r\n\r\n"))
    _send(rig.peer, _CHUNKED_HEAD)
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 2)
    assert_equal(handler.paths[1], "/next")
    assert_equal(handler.interim_at_call, _ok_text("10000"))
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("10000"))


# -----------------------------------------------------------------------------
# A body left unread, cut short, stalled or malformed.
# -----------------------------------------------------------------------------


def test_a_body_the_handler_leaves_unread_closes_the_connection_after_the_answer() raises:
    """The handler answers 403 from the head alone. The answer says
    `connection: close` and the connection closes after it: the unread body
    (which here spells a request) is never parsed as the next request."""
    var rig = _Rig()
    var handler = _Puller(64)
    handler.pull = False
    var smuggled = "GET /smuggled HTTP/1.1\r\nHost: x\r\n\r\n"
    _send(rig.peer, _head(smuggled.byte_length()) + smuggled)
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    var expected = HttpResponse(status=Int32(403))
    expected.headers[String("connection")] = String("close")
    var b = List[UInt8]()
    serialize_response(expected, b)
    assert_equal(_text(_read_all(rig.peer).data), _text(b))


def test_a_body_cut_short_drops_the_connection_unanswered() raises:
    """The client ends its stream 100 bytes into a 5,000-byte body. The
    handler's read raises; even a handler that catches that and answers 200
    gets no answer sent: the connection is dropped."""
    var rig = _Rig()
    var handler = _Puller(4096)
    handler.keep_answering = True
    var wire = _bytes(_head(5000))
    wire.extend(_pattern(100))
    _send_bytes(rig.peer, wire)
    _shut_write(rig.peer)
    assert_false(rig.step(handler))
    assert_equal(len(handler.errors), 1)
    assert_equal(
        handler.errors[0],
        "RequestBodyReader.read: the client ended the connection before the"
        + " body ended",
    )
    var got = _read_all(rig.peer)
    assert_equal(len(got.data), 0)
    assert_equal(rig.reqs, Int64(0))


def test_a_body_that_stalls_past_the_idle_wait_drops_the_connection() raises:
    """The client sends half of a 2,000-byte body and nothing more. After the
    idle wait the read raises and the connection is dropped unanswered."""
    var rig = _Rig()
    var handler = _Puller(4096)
    var wire = _bytes(_head(2000))
    wire.extend(_pattern(1000))
    _send_bytes(rig.peer, wire)
    assert_false(rig.step(handler))
    assert_equal(len(handler.body), 1000)
    assert_equal(len(_read_all(rig.peer).data), 0)
    assert_equal(rig.reqs, Int64(0))


def test_malformed_chunk_framing_is_answered_400() raises:
    """A chunk-size line that is not hex: the read raises, and the round
    answers 400 and closes even though the handler caught the failure and
    answered 200."""
    var rig = _Rig()
    var handler = _Puller(64)
    handler.keep_answering = True
    _send(rig.peer, _CHUNKED_HEAD + "zz\r\nabc\r\n0\r\n\r\n")
    assert_false(rig.step(handler))
    assert_equal(
        handler.errors[0],
        "RequestBodyReader.read: the body's chunked framing is malformed",
    )
    assert_equal(_text(_read_all(rig.peer).data), _error_text(400))


def _failure_of(mut reader: RequestBodyReader) -> String:
    var buf = List[UInt8](length=16, fill=UInt8(0))
    try:
        _ = reader.read(Span(buf))
    except e:
        return String(e)
    return String("no failure")


def test_a_failed_read_raises_the_same_failure_again() raises:
    """Once a body is cut short, stalls or turns out malformed, every later
    read raises that failure again and reads nothing."""
    var cut = _socketpair()
    _send(cut[1], "abc")
    _shut_write(cut[1])
    var short = RequestBodyReader._with_length(
        cut[0], List[UInt8](), 10, _IDLE_MS
    )
    var buf = List[UInt8](length=16, fill=UInt8(0))
    assert_equal(short.read(Span(buf)), 3)
    var cut_text = (
        "RequestBodyReader.read: the client ended the connection before the"
        + " body ended"
    )
    assert_equal(_failure_of(short), cut_text)
    assert_equal(_failure_of(short), cut_text)

    var quiet = _socketpair()
    var stalled = RequestBodyReader._with_length(
        quiet[0], List[UInt8](), 10, _IDLE_MS
    )
    var stall_text = "RequestBodyReader.read: no body bytes arrived within 1 ms"
    assert_equal(_failure_of(stalled), stall_text)
    _send(quiet[1], "late")
    assert_equal(_failure_of(stalled), stall_text)

    var bad = RequestBodyReader._chunked(
        Int32(-1), _bytes("zz\r\n"), _limits(), _IDLE_MS
    )
    var bad_text = "RequestBodyReader.read: the body's chunked framing is malformed"
    assert_equal(_failure_of(bad), bad_text)
    assert_equal(_failure_of(bad), bad_text)
    _close(cut[0])
    _close(cut[1])
    _close(quiet[0])
    _close(quiet[1])


def test_a_connection_reset_mid_body_drops_the_connection_unanswered() raises:
    """The client closes with bytes of ours unread, so the server's next read
    after the body's first bytes fails with a reset: the handler's read
    raises and the connection is dropped unanswered."""
    var rig = _Rig()
    var handler = _Puller(4096)
    _send(rig.entry._fd, "unread by the client")
    var wire = _bytes(_head(5000))
    wire.extend(_pattern(10))
    _send_bytes(rig.peer, wire)
    _close(rig.peer)
    assert_false(rig.step(handler))
    assert_equal(len(handler.body), 10)
    assert_equal(rig.reqs, Int64(0))


def test_a_chunk_size_line_split_across_reads_is_joined() raises:
    """The bytes read with the head end inside a chunk-size line: the reader
    keeps them, reads the rest of the line from the socket, and hands out
    the chunk's data."""
    var fds = _socketpair()
    _send(fds[1], "\r\n0123456789\r\n0\r\n\r\n")
    var reader = RequestBodyReader._chunked(
        fds[0], _bytes("a"), _limits(), _IDLE_MS
    )
    var buf = List[UInt8](length=64, fill=UInt8(0))
    assert_equal(reader.read(Span(buf)), 10)
    assert_true(_text(buf).startswith("0123456789"))
    assert_equal(reader.read(Span(buf)), 0)
    _close(fds[0])
    _close(fds[1])


def test_an_empty_buffer_is_refused() raises:
    """A read into an empty buffer raises, and the body's bytes stay to be
    read."""
    var seed = _bytes("hello")
    var reader = RequestBodyReader._with_length(Int32(-1), seed^, 5, _IDLE_MS)
    var empty = List[UInt8]()
    var failure = String()
    try:
        _ = reader.read(Span(empty))
    except e:
        failure = String(e)
    assert_equal(failure, "RequestBodyReader.read: the buffer is empty")
    var buf = List[UInt8](length=8, fill=UInt8(0))
    assert_equal(reader.read(Span(buf)), 5)
    assert_equal(reader.read(Span(buf)), 0)


def test_a_handler_that_raises_is_answered_500() raises:
    var rig = _Rig()
    var handler = _Puller(64)
    handler.fail = True
    _send(rig.peer, "GET /boom HTTP/1.1\r\nHost: x\r\n\r\n")
    assert_true(rig.step(handler))
    var answer = _text(_read_all(rig.peer).data)
    assert_true(answer.startswith("HTTP/1.1 500 Internal Server Error\r\n"))


# -----------------------------------------------------------------------------
# Heads.
# -----------------------------------------------------------------------------


def test_a_head_split_across_reads_is_answered_once_whole() raises:
    var rig = _Rig()
    var handler = _Puller(64)
    _send(rig.peer, "GET /split HT")
    assert_true(rig.step(handler))
    assert_equal(handler.calls, 0)
    _send(rig.peer, "TP/1.1\r\nHost: x\r\n\r\n")
    assert_true(rig.step(handler))
    assert_equal(handler.paths[0], "/split")
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("0"))


def test_a_head_that_fills_the_receive_buffer_is_answered_431() raises:
    """A head with no end that fills the receive buffer can never complete:
    it is answered 431 and the connection closes, before any handler call."""
    var rig = _Rig()
    var handler = _Puller(64)
    var head = String("GET /")
    for _ in range(REQ_BUF_BYTES - 5):
        head += "a"
    _send(rig.peer, head)
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 0)
    assert_equal(_text(_read_all(rig.peer).data), _error_text(431))


def test_a_malformed_head_is_answered_400() raises:
    var rig = _Rig()
    var handler = _Puller(64)
    _send(rig.peer, "NOT A REQUEST\r\n\r\n")
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 0)
    assert_equal(_text(_read_all(rig.peer).data), _error_text(400))


def test_a_client_that_ends_before_a_request_closes_the_connection() raises:
    var rig = _Rig()
    var handler = _Puller(64)
    _shut_write(rig.peer)
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 0)


# -----------------------------------------------------------------------------
# Answers the socket cannot take.
# -----------------------------------------------------------------------------


def _fill_until_full(fd: Int32) raises:
    """Write to `fd` until the socket takes no more."""
    var junk = List[UInt8](length=65536, fill=UInt8(ord("j")))
    while True:
        var r = try_io_write(fd, Span(junk))
        if r.is_would_block():
            return
        if not r.is_ready():
            raise Error("filling the socket failed")


def test_a_parked_answer_keeps_the_request_read_behind_it() raises:
    """The answer is larger than the socket takes, so it parks. The GET read
    behind the request waits on the connection for the round after the
    resume, and is answered by it."""
    var rig = _Rig()
    var handler = _Puller(64)
    handler.answer_bytes = 4 << 20
    _send(
        rig.peer,
        _head(3) + "abc" + "GET /behind HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(rig.entry._state, CONN_STATE_WAITING_FOR_WRITABLE)
    assert_equal(
        _text(rig.entry._carry), "GET /behind HTTP/1.1\r\nHost: x\r\n\r\n"
    )
    assert_true(rig.entry._keep_alive)
    assert_equal(handler.calls, 1)


def test_a_parked_last_answer_closes_after_it_drains() raises:
    """A parked answer to a request that said `Connection: close` leaves no
    request behind it: the resume closes the connection once it drains."""
    var rig = _Rig()
    var handler = _Puller(64)
    handler.answer_bytes = 4 << 20
    _send(
        rig.peer,
        "PUT /upload HTTP/1.1\r\nHost: x\r\nConnection: close\r\n"
        + "Content-Length: 3\r\n\r\nabc",
    )
    assert_true(rig.step(handler))
    assert_equal(rig.entry._state, CONN_STATE_WAITING_FOR_WRITABLE)
    assert_false(rig.entry._keep_alive)
    assert_equal(len(rig.entry._carry), 0)


def test_a_connection_close_request_is_answered_then_closed() raises:
    var rig = _Rig()
    var handler = _Puller(64)
    _send(
        rig.peer,
        "GET /once HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        + "GET /never HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(_text(_read_all(rig.peer).data), _ok_text("0"))


def test_an_answer_to_a_client_that_closed_drops_the_connection() raises:
    """The client sends a request and closes both ends: writing the answer
    fails, and the round drops the connection."""
    var rig = _Rig()
    var handler = _Puller(64)
    _send(rig.peer, "GET /gone HTTP/1.1\r\nHost: x\r\n\r\n")
    _close(rig.peer)
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    assert_equal(rig.reqs, Int64(0))


def test_a_100_continue_to_a_client_that_closed_drops_the_connection() raises:
    """Writing the interim answer to a client that closed fails, and the
    round drops the connection before the handler runs."""
    var rig = _Rig()
    var handler = _Puller(64)
    _send(
        rig.peer,
        "PUT /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 3\r\n\r\n",
    )
    _close(rig.peer)
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 0)


def test_a_parked_100_continue_queues_the_answer_behind_it() raises:
    """The client fills the server's socket and does not read, so the 100
    Continue parks; the body (sent with the head) is still pulled, and the
    answer queues behind the interim one."""
    var rig = _Rig()
    _fill_until_full(rig.entry._fd)
    var handler = _Puller(64)
    _send(
        rig.peer,
        "PUT /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 3\r\n\r\nabc",
    )
    assert_true(rig.step(handler))
    assert_equal(_text(handler.body), "abc")
    assert_equal(rig.entry._state, CONN_STATE_WAITING_FOR_WRITABLE)
    var queued = _text(rig.entry._pending_buf)
    assert_true(queued.startswith("HTTP/1.1 100 Continue\r\n\r\n"))
    assert_true(queued.endswith(_ok_text("3")))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

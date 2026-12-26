# =============================================================================
# test_ranged_file_answer.mojo: a whole or ranged answer read from a file
# =============================================================================
#
# `FileBody` (file_body.mojo) is an open file and the bytes of it an answer
# sends. `answer` makes the head from the request's `Range` and `If-Range`:
# 200 with the whole file, 206 with the bytes asked for, or 416. A streamed
# handler hands the body to the round from `take_file_body`
# (dispatch_streamed.mojo), and the round sends it a piece at a time as the
# socket takes it.
#
# The loopback cases run the server's real loop on a TCP port the kernel
# picks, with small socket buffers on both ends so the file parks (each
# checks that it did), and step it one poll at a time while the client
# reads; the others
# drive the round against the server end of an AF_UNIX socketpair in this
# process (no network, no clock), and send a parked body on with the
# round's own resume. Files are written in the test's `test_tmpdir()`.
#
# The behaviour each test holds:
#   * on loopback, a `Range` request gets 206 with exactly the asked bytes,
#     through parks of the socket, and the request behind it is answered; a
#     range past the end gets 416 with no body;
#   * `answer`: no `Range` is 200 with the whole file; each range form is
#     206 with its `Content-Range` and length, a last byte past the end
#     taken as the end; a range starting at or past the end, a suffix of no
#     bytes and any range of an empty file are 416; a `Range` that is not
#     understood is 200 with the whole file; an `If-Range` that is not the
#     tag is 200, and the tag's own is 206; an empty tag is sent as none;
#   * a missing file is refused by `open`;
#   * the round sends a file larger than a piece whole and in order through
#     parks; sends no body for HEAD, and none for 416, and serves the
#     request behind both; drops the connection when the file ends early,
#     or when the client has closed; closes after the file when the request
#     said `Connection: close`; queues the answer behind a parked 100
#     Continue; never sends a body taken with a raise;
#   * the loop removes a connection whose client closes while its file body
#     is parked, and one whose file body drained as its last answer.
# =============================================================================

from std.pathlib import Path
from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_raises,
    assert_true,
)

from runtime_paths import test_tmpdir

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    set_nonblocking,
    set_so_rcvbuf,
    set_so_sndbuf,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from libc.owned_fd import OwnedFd
from libc.unix_socket import unix_socketpair
from http_core.codec.h1.limits import ParseLimits
from http_core.codec.types import (
    HttpMethod,
    HttpRequest,
    HttpResponse,
    serialize_response,
)
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.connection import (
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
    REQ_BUF_BYTES,
)
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    _send_file_body,
    serve_one_iteration_streamed,
    serve_read_round_streamed,
)
from http_server.file_body import FILE_BODY_CHUNK_BYTES, FileBody
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


comptime _Rt = BlockingRuntime[NoopSink]
comptime _POLL_US = Int32(20_000)
comptime _IDLE_MS = 1000
"""The body's idle wait; no request here has a body."""
comptime _TAG = '"0123abcd"'
comptime _TYPE = "application/octet-stream"


# -----------------------------------------------------------------------------
# Files and bytes.
# -----------------------------------------------------------------------------


def _pattern(n: Int) -> List[UInt8]:
    """`n` bytes that differ from their neighbours, so a lost, doubled or
    reordered piece shows."""
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(ord("a") + (i * 7) % 26))
    return out^


def _slice(b: List[UInt8], first: Int, last: Int) -> List[UInt8]:
    """`b[first..=last]`."""
    var out = List[UInt8]()
    for i in range(first, last + 1):
        out.append(b[i])
    return out^


def _file(name: String, data: List[UInt8]) raises -> String:
    """Write `data` to `name` in the scratch directory; its path."""
    var path = test_tmpdir() + "/" + name
    Path(path).write_bytes(Span(data))
    return path^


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


def _get(range: String) -> HttpRequest:
    """A GET of `/file`, with `range` as its `Range` unless empty."""
    var req = HttpRequest(HttpMethod.get(), "/file")
    if range.byte_length() > 0:
        req.headers[String("range")] = range
    return req^


def _ok_bytes(body: String) -> List[UInt8]:
    """`HttpResponse.ok(body)` as the wire carries it."""
    var out = List[UInt8]()
    serialize_response(HttpResponse.ok(body), out)
    return out^


def _ends_with(data: List[UInt8], tail: List[UInt8]) -> Bool:
    if len(data) < len(tail):
        return False
    var off = len(data) - len(tail)
    for i in range(len(tail)):
        if data[off + i] != tail[i]:
            return False
    return True


def _header(response: HttpResponse, name: String) -> String:
    var found = response.headers.find(name)
    if not found:
        return String("<none>")
    return found.value()


# -----------------------------------------------------------------------------
# The handler: answers `/file` from its file, anything else 200 with its path.
# -----------------------------------------------------------------------------


struct _Files(StreamedRequestDispatcher):
    var path: String
    var kept: Optional[FileBody]
    var shrink_to: Int
    """When not negative, the file is rewritten to this many bytes after the
    head is made: it then ends before the bytes the head promised."""
    var fail: Bool
    """Keep the body, then raise."""
    var calls: Int

    def __init__(out self, path: String):
        self.path = path
        self.kept = None
        self.shrink_to = -1
        self.fail = False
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
        if req.path != "/file":
            return HttpResponse.ok(String(req.path))
        var file = FileBody.open(self.path)
        var head = file.answer(req, _TAG, _TYPE)
        if self.shrink_to >= 0:
            var data = _pattern(self.shrink_to)
            Path(self.path).write_bytes(Span(data))
        self.kept = file^
        if self.fail:
            raise Error("the handler failed after opening its file")
        return head^

    def take_file_body(mut self) -> Optional[FileBody]:
        var out = Optional[FileBody]()
        swap(out, self.kept)
        return out^


# -----------------------------------------------------------------------------
# Sockets.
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


def _send(fd: Int32, s: String) raises:
    var b = _bytes(s)
    var r = try_io_write(fd, Span(b))
    if not r.is_ready() or Int(r.value()) != len(b):
        raise Error("the peer could not send its bytes")


struct _Got(Movable):
    var data: List[UInt8]
    var eof: Bool

    def __init__(out self):
        self.data = List[UInt8]()
        self.eof = False

    def drain(mut self, fd: Int32) raises:
        """Take everything queued on `fd`; note the end of the stream."""
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        while True:
            var r = try_io_read(fd, Span(buf))
            if r.is_would_block():
                return
            if not r.is_ready() or Int(r.value()) == 0:
                self.eof = True
                return
            for i in range(Int(r.value())):
                self.data.append(buf[i])


def _fill_until_full(fd: Int32) raises:
    """Write to `fd` until the socket takes no more."""
    var junk = List[UInt8](length=65536, fill=UInt8(ord("j")))
    while True:
        var r = try_io_write(fd, Span(junk))
        if r.is_would_block():
            return
        if not r.is_ready():
            raise Error("filling the socket failed")


struct _Answer(Movable):
    """One answer read off the wire: its head (without the blank line) and
    the bytes after it."""

    var head: String
    var body: List[UInt8]

    def __init__(out self, data: List[UInt8]) raises:
        var end = -1
        for i in range(len(data) - 3):
            if (
                data[i] == 13
                and data[i + 1] == 10
                and data[i + 2] == 13
                and data[i + 3] == 10
            ):
                end = i
                break
        if end < 0:
            raise Error("no end of head in: " + _text(data))
        var head = List[UInt8]()
        for i in range(end):
            head.append(data[i])
        self.head = _text(head)
        self.body = List[UInt8]()
        for i in range(end + 4, len(data)):
            self.body.append(data[i])

    def has(self, line: String) -> Bool:
        return self.head.find("\r\n" + line).or_else(-1) >= 0

    def status(self) -> String:
        return String(self.head.split("\r\n")[0])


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

    def step(mut self, mut handler: _Files) -> Bool:
        """One streamed round; True while the connection stays open."""
        return serve_read_round_streamed[_Files, _Rt](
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

    def read_out(mut self, mut got: _Got) raises -> Int:
        """Read what the client has, and send a parked file body on as the
        socket drains, until the entry has nothing left to send: 0 when
        everything went out, -1 when the send failed."""
        for _ in range(100_000):
            got.drain(self.peer)
            if self.entry._state != CONN_STATE_WAITING_FOR_WRITABLE:
                return 0
            var sent = _send_file_body(self.entry, self.sent)
            if sent < 0:
                return -1
        raise Error("the file body did not drain")


def _rig_answer(path: String, request: String) raises -> _Answer:
    """The answer the round sends to `request` for the file at `path`."""
    var rig = _Rig()
    var handler = _Files(path)
    _send(rig.peer, request)
    assert_true(rig.step(handler))
    var got = _Got()
    assert_equal(rig.read_out(got), 0)
    return _Answer(got.data)


# -----------------------------------------------------------------------------
# On loopback: 206 with the asked bytes, 416 past the end.
# -----------------------------------------------------------------------------


def _connect_tcp(port: UInt16) raises -> TcpStream:
    """A non-blocking client connected to the loopback port `port`."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var dialed = TcpStream.connect_loopback[NoopSink](reactor, port)
    # Unregistered, so it outlives the runtime it was dialled with.
    var client = TcpStream(dialed.release_fd())
    _ = rt^
    # A small window, so the file answers the client does not read park.
    set_so_rcvbuf(client.fd(), Int32(_SMALL_BUF))
    return client^


comptime _SMALL_BUF = 8192
"""The buffer size the loopback cases ask for on both ends: far below the
files they send, so the server's writes park."""


def _small_server() raises -> HttpServer[NoopGrpcDispatch]:
    """A loopback server whose accepted sockets get a small send buffer."""
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    set_so_sndbuf(server.listen_fd(), Int32(_SMALL_BUF))
    return server^


def _serve_first_park(
    mut server: HttpServer[NoopGrpcDispatch], mut handler: _Files
) raises:
    """Step the server until it has answered one request, then check that
    the answer's file body parked: the connection waits for writable with
    its file still open."""
    for _ in range(200):
        _ = serve_one_iteration_streamed[_Files, _Rt](
            server, handler, _POLL_US, _IDLE_MS
        )
        if handler.calls >= 1:
            break
    assert_equal(handler.calls, 1)
    assert_equal(server.live_conn_count(), 1)
    assert_equal(server._conns[0]._state, CONN_STATE_WAITING_FOR_WRITABLE)
    assert_true(Bool(server._conns[0]._file))


def _serve_until(
    mut server: HttpServer[NoopGrpcDispatch],
    mut handler: _Files,
    fd: Int32,
    mut got: _Got,
    want: Int,
) raises:
    """Step the server while the client reads, until the client holds
    `want` bytes or the stream ended."""
    for _ in range(2_000):
        _ = serve_one_iteration_streamed[_Files, _Rt](
            server, handler, _POLL_US, _IDLE_MS
        )
        got.drain(fd)
        if len(got.data) >= want or got.eof:
            return
    raise Error("the client read only " + String(len(got.data)) + " bytes")


def test_a_range_request_on_loopback_gets_206_with_the_asked_bytes() raises:
    """A 3 MiB file, larger than the sockets take at once: the range from
    byte 1,000 to 500 bytes before the end comes back 206, exactly those
    bytes, through parks of the socket; the GET pipelined behind it is then
    answered on the same connection."""
    var size = 3 << 20
    var data = _pattern(size)
    var path = _file("ranged_loopback_206.bin", data)
    var server = _small_server()
    var tcp = _connect_tcp(server.local_port())
    var client = tcp.fd()
    var handler = _Files(path)
    var last = size - 501
    _send(
        client,
        "GET /file HTTP/1.1\r\nHost: x\r\nRange: bytes=1000-"
        + String(last)
        + "\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    _serve_first_park(server, handler)
    var got = _Got()
    var length = last - 1000 + 1
    var tail = _ok_bytes("/next")
    for _ in range(20_000):
        _serve_until(server, handler, client, got, len(got.data) + 1)
        if len(got.data) > length + len(tail) and _ends_with(got.data, tail):
            break
    var answer = _Answer(got.data)
    assert_equal(answer.status(), "HTTP/1.1 206 Partial Content")
    assert_true(
        answer.has(
            "content-range: bytes 1000-" + String(last) + "/" + String(size)
        )
    )
    assert_true(answer.has("content-length: " + String(length)))
    assert_equal(len(answer.body), length + len(tail))
    for i in range(length):
        if answer.body[i] != data[1000 + i]:
            raise Error("byte " + String(i) + " of the range differs")
    assert_true(_ends_with(answer.body, tail))
    assert_equal(handler.calls, 2)
    _ = tcp^  # the client closes


def test_a_range_past_the_end_on_loopback_gets_416() raises:
    """A range that starts at the file's size: 416, `Content-Range: bytes
    */<size>`, no body; the connection serves the next request."""
    var data = _pattern(1000)
    var path = _file("ranged_loopback_416.bin", data)
    var server = _small_server()
    var tcp = _connect_tcp(server.local_port())
    var client = tcp.fd()
    var handler = _Files(path)
    _send(
        client,
        "GET /file HTTP/1.1\r\nHost: x\r\nRange: bytes=1000-\r\n\r\n"
        + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    var got = _Got()
    var next_text = _ok_bytes("/next")
    var want = String(
        "HTTP/1.1 416 Range Not Satisfiable\r\ncontent-range: bytes */1000\r\n"
        + "content-length: 0\r\n\r\n"
    ) + _text(next_text)
    _serve_until(server, handler, client, got, len(want.as_bytes()))
    assert_equal(_text(got.data), want)
    _ = tcp^  # the client closes


# -----------------------------------------------------------------------------
# FileBody.answer: the head and what it promises.
# -----------------------------------------------------------------------------


def test_no_range_answers_the_whole_file_200() raises:
    var path = _file("ranged_whole.bin", _pattern(100))
    var file = FileBody.open(path)
    assert_equal(file.size(), 100)
    assert_equal(file.remaining(), 100)
    var head = file.answer(_get(""), _TAG, _TYPE)
    assert_equal(Int(head.status), 200)
    assert_equal(_header(head, "accept-ranges"), "bytes")
    assert_equal(_header(head, "etag"), _TAG)
    assert_equal(_header(head, "content-type"), _TYPE)
    assert_equal(_header(head, "content-length"), "100")
    assert_equal(_header(head, "content-range"), "<none>")
    assert_equal(file.remaining(), 100)


def _assert_part(
    path: String, range: String, first: Int, last: Int, size: Int
) raises:
    var file = FileBody.open(path)
    var head = file.answer(_get(range), _TAG, _TYPE)
    assert_equal(Int(head.status), 206, range)
    assert_equal(
        _header(head, "content-range"),
        "bytes " + String(first) + "-" + String(last) + "/" + String(size),
        range,
    )
    assert_equal(_header(head, "content-length"), String(last - first + 1))
    assert_equal(_header(head, "accept-ranges"), "bytes")
    assert_equal(_header(head, "etag"), _TAG)
    assert_equal(file.remaining(), last - first + 1, range)


def test_each_range_form_answers_206_with_its_range() raises:
    """`<first>-<last>`, `<first>-`, `-<count>`, a last byte past the end
    (taken as the end), a suffix longer than the file (the whole file), and
    a one-byte range."""
    var path = _file("ranged_forms.bin", _pattern(10))
    _assert_part(path, "bytes=2-5", 2, 5, 10)
    _assert_part(path, "bytes=7-", 7, 9, 10)
    _assert_part(path, "bytes=-3", 7, 9, 10)
    _assert_part(path, "bytes=4-999", 4, 9, 10)
    _assert_part(path, "bytes=-50", 0, 9, 10)
    _assert_part(path, "bytes=9-9", 9, 9, 10)
    _assert_part(path, "bytes=0-0", 0, 0, 10)


def _assert_unsatisfiable(path: String, range: String, size: Int) raises:
    var file = FileBody.open(path)
    var head = file.answer(_get(range), _TAG, _TYPE)
    assert_equal(Int(head.status), 416, range)
    assert_equal(
        _header(head, "content-range"), "bytes */" + String(size), range
    )
    assert_equal(_header(head, "content-length"), "0")
    assert_equal(_header(head, "etag"), "<none>")
    assert_equal(file.remaining(), 0, range)


def test_a_range_past_the_end_is_416() raises:
    """A start at or past the end, a suffix of no bytes, and any range of an
    empty file."""
    var path = _file("ranged_416.bin", _pattern(10))
    _assert_unsatisfiable(path, "bytes=10-", 10)
    _assert_unsatisfiable(path, "bytes=10-20", 10)
    _assert_unsatisfiable(path, "bytes=99-", 10)
    _assert_unsatisfiable(path, "bytes=-0", 10)
    var empty = _file("ranged_416_empty.bin", List[UInt8]())
    _assert_unsatisfiable(empty, "bytes=0-", 0)
    _assert_unsatisfiable(empty, "bytes=-5", 0)


def test_a_range_not_understood_answers_the_whole_file() raises:
    """Several ranges (two `Range` lines arrive joined by ", "), another
    unit, a first past the last, text that is not a range, a space, a
    missing dash or number, and a number too large: each is ignored."""
    var path = _file("ranged_ignored.bin", _pattern(10))
    var ignored = List[String]()
    ignored.append("bytes=0-1, 3-4")
    ignored.append("bytes=0-1, bytes=3-4")
    ignored.append("items=0-1")
    ignored.append("Bytes=0-1")
    ignored.append("bytes=5-2")
    ignored.append("bytes=a-b")
    ignored.append("bytes=1x-")
    ignored.append("bytes=-1x")
    ignored.append("bytes=1")
    ignored.append("bytes=-")
    ignored.append("bytes= 1-2")
    ignored.append("bytes=")
    ignored.append("bytes")
    ignored.append("")
    ignored.append("bytes=99999999999999999999-")
    ignored.append("bytes=-99999999999999999999")
    for i in range(len(ignored)):
        var file = FileBody.open(path)
        var req = HttpRequest(HttpMethod.get(), "/file")
        req.headers[String("range")] = ignored[i]
        var head = file.answer(req, _TAG, _TYPE)
        assert_equal(Int(head.status), 200, ignored[i])
        assert_equal(_header(head, "content-length"), "10", ignored[i])
        assert_equal(file.remaining(), 10, ignored[i])


def test_if_range_decides_between_the_range_and_the_whole_file() raises:
    """An `If-Range` that is the tag keeps the range (206); another tag, or
    any `If-Range` with no tag of ours, gets the whole file (200). An empty
    tag is sent as no `ETag`."""
    var path = _file("ranged_if_range.bin", _pattern(10))
    var matching = _get("bytes=2-3")
    matching.headers[String("if-range")] = _TAG
    var file = FileBody.open(path)
    assert_equal(Int(file.answer(matching, _TAG, _TYPE).status), 206)
    var other = _get("bytes=2-3")
    other.headers[String("if-range")] = '"another"'
    file = FileBody.open(path)
    var whole = file.answer(other, _TAG, _TYPE)
    assert_equal(Int(whole.status), 200)
    assert_equal(file.remaining(), 10)
    var untagged = _get("bytes=2-3")
    untagged.headers[String("if-range")] = String()
    file = FileBody.open(path)
    var no_tag = file.answer(untagged, String(), _TYPE)
    assert_equal(Int(no_tag.status), 200)
    assert_equal(_header(no_tag, "etag"), "<none>")
    file = FileBody.open(path)
    var ranged_no_tag = file.answer(_get("bytes=2-3"), String(), _TYPE)
    assert_equal(Int(ranged_no_tag.status), 206)
    assert_equal(_header(ranged_no_tag, "etag"), "<none>")


def test_opening_a_missing_file_raises() raises:
    with assert_raises():
        _ = FileBody.open(test_tmpdir() + "/ranged_not_there.bin")


# -----------------------------------------------------------------------------
# The round sends the file.
# -----------------------------------------------------------------------------


def test_a_ranged_answer_sends_exactly_the_asked_bytes() raises:
    var data = _pattern(1000)
    var path = _file("ranged_rig_206.bin", data)
    var answer = _rig_answer(
        path, "GET /file HTTP/1.1\r\nHost: x\r\nRange: bytes=100-199\r\n\r\n"
    )
    assert_equal(answer.status(), "HTTP/1.1 206 Partial Content")
    assert_true(answer.has("content-range: bytes 100-199/1000"))
    assert_true(answer.body == _slice(data, 100, 199))


def test_a_file_larger_than_a_piece_is_sent_whole_and_in_order() raises:
    """Five and a half pieces: every byte, once, in order, through the parks
    of a socket smaller than the file."""
    var size = FILE_BODY_CHUNK_BYTES * 5 + FILE_BODY_CHUNK_BYTES // 2
    var data = _pattern(size)
    var path = _file("ranged_rig_whole.bin", data)
    var answer = _rig_answer(path, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n")
    assert_equal(answer.status(), "HTTP/1.1 200 OK")
    assert_true(answer.has("content-length: " + String(size)))
    assert_equal(len(answer.body), size)
    assert_true(answer.body == data)


def test_a_head_request_gets_the_head_and_no_body() raises:
    """HEAD: the 206 head says what a GET would get, no byte of the file
    follows, and the request behind it is answered right after the head."""
    var path = _file("ranged_rig_head.bin", _pattern(1000))
    var answer = _rig_answer(
        path,
        "HEAD /file HTTP/1.1\r\nHost: x\r\nRange: bytes=100-199\r\n\r\n"
        + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_equal(answer.status(), "HTTP/1.1 206 Partial Content")
    assert_true(answer.has("content-length: 100"))
    assert_true(_text(answer.body).startswith("HTTP/1.1 200 OK\r\n"))
    assert_true(_text(answer.body).endswith("\r\n\r\n/next"))


def test_a_416_answer_has_no_body_and_keeps_the_connection() raises:
    var path = _file("ranged_rig_416.bin", _pattern(10))
    var answer = _rig_answer(
        path,
        "GET /file HTTP/1.1\r\nHost: x\r\nRange: bytes=10-\r\n\r\n"
        + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_equal(answer.status(), "HTTP/1.1 416 Range Not Satisfiable")
    assert_true(_text(answer.body).startswith("HTTP/1.1 200 OK\r\n"))
    assert_true(_text(answer.body).endswith("\r\n\r\n/next"))


def test_a_file_that_ends_early_drops_the_connection() raises:
    """The file shrinks to 50 bytes after the head promised 1,000: the
    client gets the head and the 50 bytes, then the end of the stream."""
    var path = _file("ranged_rig_short.bin", _pattern(1000))
    var rig = _Rig()
    var handler = _Files(path)
    handler.shrink_to = 50
    _send(rig.peer, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n")
    assert_false(rig.step(handler))
    var got = _Got()
    got.drain(rig.peer)
    var answer = _Answer(got.data)
    assert_true(answer.has("content-length: 1000"))
    assert_true(answer.body == _pattern(50))
    _ = rig^  # the client end lives to here


def test_a_file_answer_to_a_client_that_closed_drops_the_connection() raises:
    var path = _file("ranged_rig_closed.bin", _pattern(1000))
    var rig = _Rig()
    var handler = _Files(path)
    _send(rig.peer, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n")
    rig.close_peer()
    assert_false(rig.step(handler))
    assert_equal(handler.calls, 1)
    _ = rig^  # the client end lives to here


def test_a_file_answer_to_a_connection_close_request_closes_after_it() raises:
    var data = _pattern(1000)
    var path = _file("ranged_rig_last.bin", data)
    var rig = _Rig()
    var handler = _Files(path)
    _send(
        rig.peer,
        "GET /file HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        + "GET /never HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_false(rig.step(handler))
    var got = _Got()
    got.drain(rig.peer)
    assert_true(_Answer(got.data).body == data)
    assert_equal(handler.calls, 1)
    _ = rig^  # the client end lives to here


def test_a_file_answer_behind_a_parked_100_continue_queues_behind_it() raises:
    """The client does not read, so the 100 Continue parks: the head queues
    behind it, and the file follows once the socket drains."""
    var data = _pattern(300)
    var path = _file("ranged_rig_continue.bin", data)
    var rig = _Rig()
    _fill_until_full(rig.entry._fd)
    var handler = _Files(path)
    _send(
        rig.peer,
        "GET /file HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n"
        + "Content-Length: 0\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_equal(rig.entry._state, CONN_STATE_WAITING_FOR_WRITABLE)
    assert_true(Bool(rig.entry._file))
    var got = _Got()
    assert_equal(rig.read_out(got), 0)
    var text = _text(got.data)
    var at = text.find("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n").or_else(-1)
    assert_true(at >= 0)
    var tail = List[UInt8]()
    var after = at + String("HTTP/1.1 100 Continue\r\n\r\n").byte_length()
    for i in range(after, len(got.data)):
        tail.append(got.data[i])
    assert_true(_Answer(tail).body == data)
    _ = rig^  # the client end lives to here


def test_a_file_body_kept_with_a_raise_is_never_sent() raises:
    """The handler keeps a body and raises: 500 with no file byte, and the
    next answer, to a request with no file, carries none either."""
    var path = _file("ranged_rig_raise.bin", _pattern(500))
    var rig = _Rig()
    var handler = _Files(path)
    handler.fail = True
    _send(
        rig.peer,
        "GET /file HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_true(rig.step(handler))
    assert_false(Bool(handler.kept))
    var got = _Got()
    got.drain(rig.peer)
    var text = _text(got.data)
    assert_true(text.startswith("HTTP/1.1 500 Internal Server Error\r\n"))
    assert_true(text.endswith(_text(_ok_bytes("/next"))), text)
    assert_true(text.find(_text(_slice(_pattern(500), 0, 9))).or_else(-1) < 0, text)
    _ = rig^  # the client end lives to here


# -----------------------------------------------------------------------------
# The loop removes connections whose file body failed or was the last.
# -----------------------------------------------------------------------------


def test_the_loop_removes_a_client_that_closes_while_its_file_body_is_parked() raises:
    var path = _file("ranged_loop_gone.bin", _pattern(4 << 20))
    var server = _small_server()
    var tcp = _connect_tcp(server.local_port())
    var client = tcp.fd()
    var handler = _Files(path)
    _send(client, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n")
    _serve_first_park(server, handler)
    _ = tcp^  # the client closes
    for _ in range(200):
        _ = serve_one_iteration_streamed[_Files, _Rt](
            server, handler, _POLL_US, _IDLE_MS
        )
        if server.live_conn_count() == 0:
            break
    assert_equal(server.live_conn_count(), 0)


def test_the_loop_closes_after_a_parked_file_body_that_was_the_last() raises:
    """`Connection: close` and a file larger than the sockets take: the
    client reads the whole file, then the end of the stream."""
    var size = 3 << 20
    var data = _pattern(size)
    var path = _file("ranged_loop_last.bin", data)
    var server = _small_server()
    var tcp = _connect_tcp(server.local_port())
    var client = tcp.fd()
    var handler = _Files(path)
    _send(client, "GET /file HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
    _serve_first_park(server, handler)
    var got = _Got()
    _serve_until(server, handler, client, got, Int.MAX)
    assert_true(got.eof)
    assert_true(_Answer(got.data).body == data)
    assert_equal(server.live_conn_count(), 0)
    _ = tcp^  # the client closes


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

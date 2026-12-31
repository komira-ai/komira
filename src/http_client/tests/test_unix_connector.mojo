# =============================================================================
# test_unix_connector.mojo — HTTP over a Unix-domain socket
# =============================================================================
#
# `UnixConnector` and `UnixIoStream` (unix_connector.mojo) carry
# `HttpClient`'s requests over a socket path.
#
# The cases:
#   * a GET over the socket: a server on an I/O lane thread accepts on the
#     path, reads the request and answers; the client gets the answer, and
#     the server got the request line and the URL's host in `Host`; that
#     host has no address, so the request succeeding shows the client looked
#     nothing up (the connector reads no address);
#   * a path nobody listens on is refused as `unix_connect` refuses it,
#     naming the path;
#   * the stream on a connected pair: a read with nothing to read waits
#     (pending, the read direction in its token), a read of what the peer
#     sent is ready; a write is ready, a write into a full socket waits
#     (pending, the write direction in its token); after the peer closed, a
#     read is the end of the stream and a write is the errno (EPIPE);
#   * the connector's answers: its path, plaintext, the kernel transport
#     kind, no lookup, and a pushed host changes nothing.
#
# The socket file is made in the test's scratch directory, entered so the
# path stays short (an AF_UNIX address holds at most 107 path bytes on Linux
# and 103 on macOS); each case removes its socket file and goes back.
# =============================================================================

from std.ffi import ErrNo
from std.os import chdir, remove
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import (
    BACKEND_EPOLL,
    BACKEND_KQUEUE,
    BACKEND_MOCK,
    Reactor,
)
from async_rt.runtime.io_lane import IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.unix_stream import UnixListener, UnixStream
from http_client.client import HttpClient, build_get_request
from http_client.header_map import HeaderMap
from http_client.unix_connector import UnixConnector, UnixIoStream
from http_client.url import Url
from http_core.transport.io_stream import (
    NEGOTIATED_HTTP_1_1,
    TRANSPORT_KIND_KERNEL_TCP,
)
from runtime_paths import test_tmpdir


comptime _RT = PerCoreAsyncRuntime[NoopSink]


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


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


struct _Provider(IoWork):
    """Accepts one connection on `listener`, reads one request head, and
    answers `200 ok`."""

    var listener: UnixListener
    var request: String

    def __init__(out self, var listener: UnixListener):
        self.listener = listener^
        self.request = String()

    def run(mut self) raises:
        var reactor = _reactor()
        var conn = self.listener.accept(reactor)
        var buf = List[UInt8](length=4096, fill=0)
        while self.request.find("\r\n\r\n").or_else(-1) < 0:
            var frame = conn.recv(reactor, Span(buf))
            if frame.byte_count == 0:
                raise Error("provider: the client closed before its request")
            self.request += String(
                unsafe_from_utf8=Span(buf)[0 : frame.byte_count]
            )
        var text = String(
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
        )
        var answer = text.as_bytes()
        var sent = 0
        while sent < len(answer):
            sent += conn.send(reactor, answer[sent:])
        _ = conn^


def test_a_get_travels_over_the_socket() raises:
    var scratch = _Scratch()
    var lane = _lane()
    var listener = UnixListener.bind("k31_provider.sock")
    var sub = submit_blocking(lane.dispatcher(), _Provider(listener^))
    var ticket = sub.take_ticket()

    var client = HttpClient[UnixConnector].with_defaults(
        UnixConnector("k31_provider.sock")
    )
    var reactor = _reactor()
    var req = build_get_request(
        Url.parse("http://provider.invalid/v1/mounts"), HeaderMap()
    )
    var resp = client.send_buffered[_RT](req^, reactor)
    assert_equal(Int(resp.status), 200)
    assert_equal(
        String(unsafe_from_utf8=Span(resp.body.bytes_ref())), "ok"
    )
    assert_equal(client.dial_resolve_steps_total(), 1)

    var provider = ticket^.wait()
    lane.shutdown()
    scratch.leave("k31_provider.sock")
    var head = provider.request.lower()
    assert_true(head.startswith("get /v1/mounts http/1.1\r\n"), head)
    assert_true(head.find("\r\nhost: provider.invalid\r\n").or_else(-1) >= 0, head)


def test_a_path_nobody_listens_on_is_refused_by_name() raises:
    var scratch = _Scratch()
    var client = HttpClient[UnixConnector].with_defaults(
        UnixConnector("k31_nobody.sock")
    )
    var reactor = _reactor()
    var req = build_get_request(
        Url.parse("http://localhost/v1/mounts"), HeaderMap()
    )
    var message = String()
    try:
        var resp = client.send_buffered[_RT](req^, reactor)
        _ = resp^
    except e:
        message = String(e)
    scratch.leave("k31_nobody.sock")
    assert_true(message.find("unix_connect('k31_nobody.sock'): ").or_else(-1) >= 0, message)


def test_the_stream_reads_and_writes_as_the_client_expects() raises:
    var reactor = _reactor()
    var hello_text = String("hi")
    var hello = hello_text.as_bytes()
    var pair = UnixStream.pair()
    var mine = UnixIoStream(pair.take_first())
    var peer = pair.take_second()
    var fd = mine.fd()
    assert_equal(mine.negotiated_protocol(), NEGOTIATED_HTTP_1_1)

    var buf = List[UInt8](length=16, fill=0)
    var empty = mine.try_read[_RT](reactor, Span(buf))
    assert_true(empty.is_pending())
    assert_equal(empty.pending_token(), Int64(fd) << 1)

    _ = peer.send(reactor, hello)
    var got = mine.try_read[_RT](reactor, Span(buf))
    assert_true(got.is_ready())
    assert_equal(got.n_bytes(), Int64(2))

    var wrote = mine.try_write[_RT](reactor, hello)
    assert_true(wrote.is_ready())
    assert_equal(wrote.n_bytes(), Int64(2))

    # Fill the socket until a write waits.
    var chunk = List[UInt8](length=4096, fill=0)
    var full = mine.try_write[_RT](reactor, Span(chunk))
    while full.is_ready():
        full = mine.try_write[_RT](reactor, Span(chunk))
    assert_true(full.is_pending())
    assert_equal(full.pending_token(), (Int64(fd) << 1) | Int64(1))
    _ = peer^
    mine^.close()


def test_the_stream_after_the_peer_closed() raises:
    var reactor = _reactor()
    var hello_text = String("hi")
    var pair = UnixStream.pair()
    var mine = UnixIoStream(pair.take_first())
    var peer = pair.take_second()
    # The peer leaves with nothing unread, so the stream ends cleanly.
    _ = peer^
    var buf = List[UInt8](length=16, fill=0)
    var ended = mine.try_read[_RT](reactor, Span(buf))
    assert_true(ended.is_eof())
    var broken = mine.try_write[_RT](reactor, hello_text.as_bytes())
    assert_true(broken.is_error())
    assert_equal(broken.errno(), Int64(Int(ErrNo.EPIPE.value)))
    mine^.close()


def test_the_connectors_answers() raises:
    var c = UnixConnector("k31_any.sock")
    c.set_dial_host("localhost")
    assert_equal(c.path(), "k31_any.sock")
    assert_true(c.ignores_dial_address())
    assert_false(c.is_tls())
    assert_equal(c.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

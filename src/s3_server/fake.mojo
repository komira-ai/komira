# =============================================================================
# fake.mojo -- FakeS3: s3_server on a loopback port, for tests of S3 clients
# =============================================================================
#
# `FakeS3[RT].start` binds an http_server on 127.0.0.1, port 0 (the kernel
# picks it), over objectstore's `SharedInMemoryConditionalStore` behind its
# `FaultStore`, and serves it from a thread of its own (an async_rt
# `NamedThread` the fake owns), stepping `serve_one_iteration_streamed` with
# an `S3Handler` until it is told to stop. So a client on the test's thread
# (or on several) can block on its requests to `endpoint()`. The fake never
# picks a runtime (docs/design/work_stealing_runtime.md, "A library never
# picks or starts a runtime"): `RT` is the runtime type its caller, a test
# program, serves under, as http_server's `serve_one_iteration_streamed`
# takes it; it is generic over `Runtime`, whose `Sink` that call requires to
# be `NoopSink`. Every request is answered as
# s3_server answers it, with its signature checked against the configured
# keys at the fixed time `now_unix_seconds` the fake was started with.
#
# `store()` is a handle on the objects the fake holds, for a test to seed
# or read them directly; `faults()` is the FaultStore in front of them, for
# a test to fail chosen store calls (its plan, counts and call log are kept
# for the fake's life, one log entry per store call). `exchange` sends the
# bytes of one request on a connection of its own and gives back the whole
# answer, for a test that writes requests by hand; `send_and_close` sends
# one and closes the connection without reading, as a client that ends a
# request early does. `stop` ends the serving thread and gives the number
# of requests it answered, or raises what stopped the thread. The serving
# thread runs until its stop flag is raised: by `stop`, or by a fake dropped
# without `stop`, whose `_StopOnDrop` raises the flag; the thread, not
# joined, is then detached and ends at its next poll, so a test that fails
# early does not leave the thread serving.
#
# Bounds: the serving thread polls at most `_POLL_US` at a time and gives a
# body `_BODY_IDLE_MS` per byte; `exchange` waits at most `_ANSWER_WAIT_MS`
# for each byte of an answer, reads it `_READ_BYTES` at a time, and raises
# when the server sends none or closes the connection first.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_io import try_io_read
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from atomic_alias import AtomicI64
from aws_core import FixedClock
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch_streamed import serve_one_iteration_streamed
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from objectstore import FaultStore, SharedInMemoryConditionalStore

from .config import S3ServerConfig
from .handler import S3Handler

comptime _POLL_US: Int32 = 5_000
comptime _BODY_IDLE_MS = 10_000
comptime _ANSWER_WAIT_MS = 30_000
comptime _READ_BYTES = 1024
comptime _THREAD_NAME = "s3-fake"

comptime FakeStore = FaultStore[SharedInMemoryConditionalStore]
"""The fake's store: an in-memory store behind objectstore's FaultStore."""
comptime FakeHandler = S3Handler[FakeStore, FixedClock]
"""The handler a FakeS3 serves with."""


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


struct _ServeLoop[RT: Runtime](ThreadBody):
    """The serving thread's work (module header)."""

    var server: HttpServer[NoopGrpcDispatch]
    var handler: FakeHandler
    var flag: ArcPointer[_StopFlag]

    def __init__(out self, var server: HttpServer[NoopGrpcDispatch], var handler: FakeHandler, flag: ArcPointer[_StopFlag]):
        self.server = server^
        self.handler = handler^
        self.flag = flag.copy()

    def run(mut self) raises:
        while self.flag[].stop.load() == Int64(0):
            _ = serve_one_iteration_streamed[FakeHandler, Self.RT](
                self.server, self.handler, _POLL_US, _BODY_IDLE_MS
            )


struct _StopOnDrop(Movable):
    """The serving thread's stop flag, raised when the fake is dropped
    (module header)."""

    var flag: ArcPointer[_StopFlag]

    def __init__(out self):
        self.flag = ArcPointer[_StopFlag](_StopFlag())

    def raise_stop(self):
        _ = self.flag[].stop.fetch_add(Int64(1))

    def __deinit__(deinit self):
        self.raise_stop()


def _client_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](_noop_sink(), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](_noop_sink(), BACKEND_EPOLL)


def _head_end(got: List[UInt8]) -> Int:
    """The offset of the blank line that ends the head in `got`, or -1."""
    for i in range(len(got) - 3):
        # The four bytes at i as one word, compared with CR LF CR LF.
        var word = (Int(got[i]) << 24) | (Int(got[i + 1]) << 16) | (Int(got[i + 2]) << 8) | Int(got[i + 3])
        if word == 0x0D0A0D0A:
            return i
    return -1


def _answer_end(got: List[UInt8], bodyless: Bool) raises -> Int:
    """The length of the whole answer at the start of `got`, or -1 while its
    head is not all there. `bodyless`: the answer to a HEAD. s3_server's
    answers all carry Content-Length; a head without one, or with one that
    is not a number, raises."""
    var end = _head_end(got)
    if end < 0:
        return -1
    # The head with its last line's CRLF, so every header line ends in one.
    var head = String(unsafe_from_utf8=Span(got)[0 : end + 2]).lower()
    var at = head.find("\r\ncontent-length:").or_else(-1)
    if at < 0:
        raise Error("FakeS3.exchange: an answer without Content-Length")
    var line_end = head.find("\r\n", at + 2).or_else(-1)
    var length = Int(String(String(head[byte = at + 17 : line_end]).strip()))
    if bodyless:
        length = 0
    return end + 4 + length


def _send_all(mut stream: TcpStream, mut reactor: Reactor[NoopSink], request: List[UInt8]) raises:
    """Write every byte of `request`, looping over short writes."""
    var sent = 0
    while sent < len(request):
        # A blocking write takes at least one byte, or raises.
        sent += Int(stream.write[NoopSink](reactor, Span(request)[sent:]))


struct FakeS3[RT: Runtime](Movable):
    """An s3_server on a loopback port over an in-memory store, served
    under the runtime type `RT` its caller picks (module header)."""

    var _stop: _StopOnDrop
    var _thread: Optional[NamedThread[_ServeLoop[Self.RT]]]
    var _port: UInt16
    var _store: FakeStore

    def __init__(
        out self,
        var stop: _StopOnDrop,
        var thread: NamedThread[_ServeLoop[Self.RT]],
        port: UInt16,
        var store: FakeStore,
    ):
        self._stop = stop^
        self._thread = Optional[NamedThread[_ServeLoop[Self.RT]]](thread^)
        self._port = port
        self._store = store^

    @staticmethod
    def start(var config: S3ServerConfig, now_unix_seconds: Int) raises -> FakeS3[Self.RT]:
        """Serve `config` from a new thread, over an empty store, with every
        signature checked at the time `now_unix_seconds`."""
        var store = FakeStore(SharedInMemoryConditionalStore())
        var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=Router())
        var port = server.local_port()
        var handler = FakeHandler(config^, store.clone(), FixedClock(now_unix_seconds))
        var stop = _StopOnDrop()
        var thread = NamedThread[_ServeLoop[Self.RT]](
            String(_THREAD_NAME), _ServeLoop[Self.RT](server^, handler^, stop.flag)
        )
        return FakeS3[Self.RT](stop^, thread^, port, store^)

    def port(self) -> UInt16:
        return self._port

    def endpoint(self) -> String:
        """`http://127.0.0.1:<port>`, the endpoint an S3 client is given."""
        return String("http://127.0.0.1:") + String(Int(self._port))

    def store(self) -> SharedInMemoryConditionalStore:
        """A handle on the objects the fake serves, to seed or read them
        without going through the fake's FaultStore."""
        return self._store.inner().clone()

    def faults(self) -> FakeStore:
        """A handle on the FaultStore the fake serves through, sharing its
        plan: a call it is told to fail is answered as s3_server answers
        that store refusal."""
        return self._store.clone()

    def exchange(self, request: List[UInt8]) raises -> List[UInt8]:
        """Send the bytes of one request on a new connection and give back
        the whole answer, once its head and body have arrived (module
        header: Bounds)."""
        var reactor = _client_reactor()
        var stream = TcpStream.connect_loopback[NoopSink](reactor, self._port)
        var fd = stream.fd()
        _send_all(stream, reactor, request)
        var bodyless = String(unsafe_from_utf8=Span(request)[0 : min(5, len(request))]) == "HEAD "
        var got = List[UInt8]()
        var failure = String("")
        var buf = List[UInt8](length=_READ_BYTES, fill=UInt8(0))
        while True:
            var end = _answer_end(got, bodyless)
            if end >= 0 and len(got) >= end:
                got.resize(end, UInt8(0))
                break
            var r = try_io_read(fd, Span(buf))
            if r.is_would_block():
                if not wait_readable(fd, Int32(-1), _ANSWER_WAIT_MS):
                    failure = "FakeS3.exchange: no answer within " + String(_ANSWER_WAIT_MS) + " ms"
                    break
                continue
            if r.is_error() or Int(r.value()) <= 0:
                failure = "FakeS3.exchange: the connection ended before the answer did, after " + String(len(got)) + " bytes"
                break
            got.extend(Span(buf)[0 : Int(r.value())])
        # The connection is closed here, after the answer is read: a value's
        # life ends at its last use, so the stream is consumed explicitly.
        _ = stream^
        _ = reactor^
        if failure.byte_length() > 0:
            raise Error(failure)
        return got^

    def send_and_close(self, request: List[UInt8]) raises:
        """Send the bytes of one request on a new connection and close it at
        once, without reading an answer: a client that ends a request early."""
        var reactor = _client_reactor()
        var stream = TcpStream.connect_loopback[NoopSink](reactor, self._port)
        _send_all(stream, reactor, request)
        _ = stream^
        _ = reactor^

    def stop(var self) raises -> Int:
        """Stop serving; the number of requests answered."""
        self._stop.raise_stop()
        var thread = self._thread.take()
        var loop = thread.join()
        return loop.handler.requests

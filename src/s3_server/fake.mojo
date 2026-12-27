# =============================================================================
# fake.mojo -- FakeS3: s3_server on a loopback port, for tests of S3 clients
# =============================================================================
#
# `FakeS3.start` binds an http_server on 127.0.0.1, port 0 (the kernel picks
# it), over objectstore's `SharedInMemoryConditionalStore`, and serves it
# from a thread of its own: the one I/O worker of an async_rt runtime the
# fake owns, stepping `serve_one_iteration_streamed` with an `S3Handler`
# until it is told to stop. So a client on the test's thread (or on several)
# can block on its requests to `endpoint()`. Every request is answered as
# s3_server answers it, with its signature checked against the configured
# keys at the fixed time `now_unix_seconds` the fake was started with.
#
# `store()` is a handle on the objects the fake holds, for a test to seed
# or read them directly. `exchange` sends the bytes of one request on a
# connection of its own and gives back the whole answer, for a test that
# writes requests by hand. `stop` ends the serving thread and gives the
# number of requests it answered. A fake dropped without `stop` stops too:
# `_Lane` raises the stop flag before its runtime joins the thread, so a test
# that fails early does not leave the thread serving.
#
# Bounds: the serving thread polls at most `_POLL_US` at a time and gives a
# body `_BODY_IDLE_MS` per byte; `exchange` waits at most `_ANSWER_WAIT_MS`
# for each byte of an answer and raises when the server sends none.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import try_io_read
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.io_lane import IoTicket, IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.tcp_stream import TcpStream
from atomic_alias import AtomicI64
from aws_core import FixedClock
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch_streamed import serve_one_iteration_streamed
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from objectstore import SharedInMemoryConditionalStore

from .config import S3ServerConfig
from .handler import S3Handler

comptime _POLL_US: Int32 = 5_000
comptime _BODY_IDLE_MS = 10_000
comptime _ANSWER_WAIT_MS = 30_000
comptime _MAX_POLLS = 1 << 22
"""The serving thread's bound: it stops after this many polls even if never
told to (at least 5.8 hours of idle polling)."""

comptime FakeHandler = S3Handler[SharedInMemoryConditionalStore, FixedClock]
"""The handler a FakeS3 serves with."""


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


struct _ServeLoop(IoWork):
    """The serving thread's work (module header)."""

    var server: HttpServer[NoopGrpcDispatch]
    var handler: FakeHandler
    var flag: ArcPointer[_StopFlag]
    var failure: String
    """What stopped the serving thread, when something did."""

    def __init__(out self, var server: HttpServer[NoopGrpcDispatch], var handler: FakeHandler, flag: ArcPointer[_StopFlag]):
        self.server = server^
        self.handler = handler^
        self.flag = flag.copy()
        self.failure = String("")

    def run(mut self) raises:
        var polls = 0
        while self.flag[].stop.load() == Int64(0) and polls < _MAX_POLLS:
            try:
                _ = serve_one_iteration_streamed[FakeHandler, BlockingRuntime[NoopSink]](
                    self.server, self.handler, _POLL_US, _BODY_IDLE_MS
                )
            except e:
                self.failure = String(e)
                return
            polls += 1


struct _Lane(Movable):
    """The runtime whose I/O worker serves, and the stop flag, which is
    raised before the runtime joins its threads (module header)."""

    var flag: ArcPointer[_StopFlag]
    var runtime: PerCoreAsyncRuntime[NoopSink]

    def __init__(out self) raises:
        self.flag = ArcPointer[_StopFlag](_StopFlag())
        self.runtime = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
        self.runtime.attach_workers(1, _noop_sink, BACKEND_MOCK)
        self.runtime.attach_io_workers(1, _noop_sink, BACKEND_MOCK)
        self.runtime.start()

    def raise_stop(self):
        _ = self.flag[].stop.fetch_add(Int64(1))

    def __deinit__(deinit self):
        self.raise_stop()


def _client_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](_noop_sink(), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](_noop_sink(), BACKEND_EPOLL)


def _answer_end(got: List[UInt8], bodyless: Bool) -> Int:
    """The length of the whole answer at the start of `got`, or -1 while its
    head or body is not all there. `bodyless`: the answer to a HEAD."""
    var text = String(unsafe_from_utf8=Span(got))
    var end = text.find("\r\n\r\n")
    if end < 0:
        return -1
    var head = String(text[byte=0:end]).lower()
    var status = String(head[byte=9:12]) if head.byte_length() >= 12 else String("")
    var length = 0
    var at = head.find("\r\ncontent-length:")
    if at >= 0:
        var line_end = head.find("\r\n", at + 2)
        if line_end < 0:
            line_end = head.byte_length()
        try:
            length = Int(String(String(head[byte = at + 17 : line_end]).strip()))
        except:
            return -1
    if bodyless or status == "204" or status == "304":
        length = 0
    var total = end + 4 + length
    return total if len(got) >= total else -1


def _shown(got: List[UInt8]) -> String:
    """The first bytes of `got` as text, each byte outside printable ASCII
    as `\\xHH`."""
    comptime hex = "0123456789abcdef"
    var out = String("")
    for i in range(min(len(got), 512)):
        var c = got[i]
        if c >= UInt8(0x20) and c < UInt8(0x7F):
            out += chr(Int(c))
        else:
            out += "\\x"
            out += hex[byte = Int(c >> 4) : Int(c >> 4) + 1]
            out += hex[byte = Int(c & 15) : Int(c & 15) + 1]
    return out^


struct FakeS3(Movable):
    """An s3_server on a loopback port over an in-memory store (module header)."""

    var _lane: _Lane
    var _ticket: Optional[IoTicket[_ServeLoop]]
    var _port: UInt16
    var _store: SharedInMemoryConditionalStore

    def __init__(
        out self, var lane: _Lane, var ticket: IoTicket[_ServeLoop], port: UInt16, var store: SharedInMemoryConditionalStore
    ):
        self._lane = lane^
        self._ticket = Optional[IoTicket[_ServeLoop]](ticket^)
        self._port = port
        self._store = store^

    @staticmethod
    def start(var config: S3ServerConfig, now_unix_seconds: Int) raises -> FakeS3:
        """Serve `config` from a new thread, over an empty store, with every
        signature checked at the time `now_unix_seconds`."""
        var store = SharedInMemoryConditionalStore()
        var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=Router())
        var port = server.local_port()
        var handler = FakeHandler(config^, store.clone(), FixedClock(now_unix_seconds))
        var lane = _Lane()
        var sub = submit_blocking(lane.runtime.dispatcher(), _ServeLoop(server^, handler^, lane.flag))
        var ticket = sub.take_ticket()
        return FakeS3(lane^, ticket^, port, store^)

    def port(self) -> UInt16:
        return self._port

    def endpoint(self) -> String:
        """`http://127.0.0.1:<port>`, the endpoint an S3 client is given."""
        return String("http://127.0.0.1:") + String(Int(self._port))

    def store(self) -> SharedInMemoryConditionalStore:
        """A handle on the objects the fake serves."""
        return self._store.clone()

    def exchange(self, request: List[UInt8]) raises -> List[UInt8]:
        """Send the bytes of one request on a new connection and give back
        the whole answer, once its head and body have arrived (module
        header: Bounds)."""
        var reactor = _client_reactor()
        var stream = TcpStream.connect_loopback[NoopSink](reactor, self._port)
        var fd = stream.fd()
        var sent = 0
        while sent < len(request):
            var n = Int(stream.write[NoopSink](reactor, Span(request)[sent:]))
            if n <= 0:
                raise Error("FakeS3.exchange: the server took no more of the request")
            sent += n
        var bodyless = len(request) >= 5 and String(unsafe_from_utf8=Span(request)[0:5]) == "HEAD "
        var got = List[UInt8]()
        var failure = String("")
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        while True:
            var end = _answer_end(got, bodyless)
            if end >= 0:
                got.resize(end, UInt8(0))
                break
            var r = try_io_read(fd, Span(buf))
            if r.is_would_block():
                if not wait_readable(fd, Int32(-1), _ANSWER_WAIT_MS):
                    failure = "FakeS3.exchange: no answer within " + String(_ANSWER_WAIT_MS) + " ms"
                    break
                continue
            if r.is_error() or Int(r.value()) <= 0:
                failure = (
                    "FakeS3.exchange: the connection ended before the answer did, after "
                    + String(len(got))
                    + " bytes: "
                    + _shown(got)
                )
                break
            got.extend(Span(buf)[0 : Int(r.value())])
        # The connection is closed here, after the answer is read: a value's
        # life ends at its last use, so the stream is consumed explicitly.
        _ = stream^
        _ = reactor^
        if failure.byte_length() > 0:
            raise Error(failure)
        return got^

    def stop(var self) raises -> Int:
        """Stop serving; the number of requests answered."""
        self._lane.raise_stop()
        var ticket = self._ticket.take()
        var loop = ticket^.wait()
        self._lane.runtime.shutdown()
        if loop.failure.byte_length() > 0:
            raise Error("FakeS3: the serving thread stopped: " + loop.failure)
        return loop.handler.requests

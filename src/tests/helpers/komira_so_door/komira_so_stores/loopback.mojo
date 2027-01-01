# =============================================================================
# komira_so_stores/loopback.mojo -- an in-memory store fake served on a
# loopback port, for tests that reach it through libkomira.
# =============================================================================
#
# komira_test_fake_s3's FakeS3Connector and komira_test_fake_azure's
# FakeAzureConnector are http_core Connectors: each dial is a stream that
# keeps what is written and answers it, as the store would, on its first
# read. A test of src/so hands them to the store code in its own process.
# libkomira takes no Connector: it dials the endpoint a source names with
# its own kernel connector. `LoopbackStore[C]` puts such a fake behind an
# endpoint: it listens on 127.0.0.1, port 0 (the kernel picks it), and
# serves from a thread of its own (an async_rt NamedThread). For each
# connection it accepts, it reads one HTTP/1.1 request (its head, then the
# bytes its Content-Length says), dials the fake, writes the request, reads
# the fake's whole answer and sends it, then closes the connection. Both
# fakes answer `Connection: close`, so a client sends one request per
# connection, and connections are served one at a time, in the order they
# were accepted: the kernel's backlog holds the others, with their requests,
# meanwhile.
#
# So a store answers through libkomira exactly as it answers the store code
# of a test in process: the same objects, the same key it requires, the same
# refusals.
#
# `endpoint()` is the `http://127.0.0.1:<port>` a source names. `stop` ends
# the serving thread and gives the fake back, with what it counted; it
# raises the first error a connection met (a request cut short, a fake that
# raised). A store dropped without `stop` raises the thread's stop flag; the
# thread, not joined, ends at its next poll.
#
# Bounds: the serving thread waits at most `_POLL_MS` at a time for a
# connection, so it sees the stop flag within that; a connection gives its
# request `_IDLE_MS` per read and takes its answer within `_WRITE_SPINS`
# writes, or it is closed and its error kept.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.runtime.tcp_stream import TcpListener
from atomic_alias import AtomicI64
from http_core.transport.io_stream import Connector, IoStream

comptime _RT = BlockingRuntime[NoopSink]
comptime _POLL_MS = 5
comptime _IDLE_MS = 30_000
comptime _READ_BYTES = 65536
comptime _WRITE_SPINS = 1 << 24
comptime _ANSWER_READS = 1 << 20
comptime _BACKLOG: Int32 = 128
comptime _THREAD_NAME = "loopback-store"


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _head_end(got: List[UInt8]) -> Int:
    """The offset of the blank line that ends the head in `got`, or -1."""
    for i in range(len(got) - 3):
        if got[i] == 13 and got[i + 1] == 10 and got[i + 2] == 13 and got[i + 3] == 10:
            return i
    return -1


def _content_length(head: String) raises -> Int:
    """The Content-Length of a request head, 0 when it has none."""
    var lines = head.split("\r\n")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon > 0 and String(line[byte=0:colon]).lower() == "content-length":
            return Int(String(String(line[byte = colon + 1 :]).strip()))
    return 0


def read_request(fd: Int32) raises -> List[UInt8]:
    """One whole request from the connection `fd`: its head, then the bytes
    its Content-Length says. Raises when the client closes first or sends
    nothing for `_IDLE_MS`."""
    var got = List[UInt8]()
    var want = -1
    var buf = List[UInt8](length=_READ_BYTES, fill=UInt8(0))
    while True:
        if want < 0:
            var end = _head_end(got)
            if end >= 0:
                want = end + 4 + _content_length(String(unsafe_from_utf8=Span(got)[0:end]))
        if want >= 0 and len(got) >= want:
            got.resize(want, UInt8(0))
            return got^
        var r = try_io_read(fd, Span(buf))
        if r.is_would_block():
            if not wait_readable(fd, Int32(-1), _IDLE_MS):
                raise Error(String("LOOPBACK_STORE_IDLE: no request byte within ") + String(_IDLE_MS) + " ms")
            continue
        if r.is_error() or Int(r.value()) <= 0:
            raise Error(
                String("LOOPBACK_STORE_CUT: the client closed after ") + String(len(got))
                + " bytes, before its request ended"
            )
        got.extend(Span(buf)[0 : Int(r.value())])


def _send_all(fd: Int32, data: List[UInt8]) raises:
    """Write every byte of `data` to the non-blocking connection `fd`."""
    var sent = 0
    var spins = 0
    while sent < len(data):
        var r = try_io_write(fd, Span(data)[sent:])
        if r.is_ready():
            sent += Int(r.value())
            continue
        if r.is_error():
            raise Error(String("LOOPBACK_STORE_WRITE: errno ") + String(r.value()) + " after " + String(sent) + " bytes")
        spins += 1
        if spins > _WRITE_SPINS:
            raise Error(String("LOOPBACK_STORE_WRITE: the client took no byte after ") + String(sent))


def answer_of[C: Connector](mut connector: C, request: List[UInt8]) raises -> List[UInt8]:
    """The whole answer the fake behind `connector` gives `request`, on a
    stream of its own."""
    var reactor = _reactor()
    var stream = connector.connect[_RT](reactor, UInt32(0), UInt16(0))
    var put = 0
    while put < len(request):
        var w = stream.try_write[_RT](reactor, Span(request)[put:])
        if not w.is_ready():
            raise Error("LOOPBACK_STORE_FAKE: the fake took no request byte")
        put += Int(w.n_bytes())
    var answer = List[UInt8]()
    var buf = List[UInt8](length=_READ_BYTES, fill=UInt8(0))
    for _ in range(_ANSWER_READS):
        var r = stream.try_read[_RT](reactor, Span(buf))
        if r.is_eof() or (r.is_ready() and r.n_bytes() == 0):
            stream^.close()
            return answer^
        if not r.is_ready():
            raise Error("LOOPBACK_STORE_FAKE: the fake's answer could not be read")
        answer.extend(Span(buf)[0 : Int(r.n_bytes())])
    raise Error("LOOPBACK_STORE_FAKE: the fake's answer did not end")


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


struct _StopOnDrop(Movable):
    """The serving thread's stop flag, raised when the store is dropped."""

    var flag: ArcPointer[_StopFlag]

    def __init__(out self):
        self.flag = ArcPointer[_StopFlag](_StopFlag())

    def raise_stop(self):
        _ = self.flag[].stop.fetch_add(Int64(1))

    def __deinit__(deinit self):
        self.raise_stop()


struct _Serve[C: Connector](ThreadBody):
    """The serving thread's work (module header)."""

    var listener: TcpListener
    var connector: Self.C
    var flag: ArcPointer[_StopFlag]
    var served: Int
    var failure: String

    def __init__(out self, var listener: TcpListener, var connector: Self.C, flag: ArcPointer[_StopFlag]):
        self.listener = listener^
        self.connector = connector^
        self.flag = flag.copy()
        self.served = 0
        self.failure = String("")

    def into_connector(deinit self) -> Self.C:
        """The fake, once the thread is joined."""
        return self.connector^

    def run(mut self) raises:
        var fd = self.listener.fd()
        while self.flag[].stop.load() == Int64(0):
            if not wait_readable(fd, Int32(-1), _POLL_MS):
                continue
            var r = self.listener.try_accept()
            if r.is_would_block():
                continue
            if not r.is_ready():
                raise Error(String("LOOPBACK_STORE_ACCEPT: errno ") + String(r.value()))
            var conn = Int32(r.value())
            try:
                var request = read_request(conn)
                _send_all(conn, answer_of(self.connector, request))
                self.served += 1
            except e:
                if self.failure.byte_length() == 0:
                    self.failure = String(e)
            close_fd(conn)


struct LoopbackStore[C: Connector](Movable):
    """A fake store `C` served on a loopback port (module header)."""

    var _stop: _StopOnDrop
    var _thread: NamedThread[_Serve[Self.C]]
    var _port: UInt16

    def __init__(out self, var connector: Self.C) raises:
        """Serve `connector`'s fake from a new thread on 127.0.0.1, at a port
        the kernel picks."""
        var listener = TcpListener.bind_loopback(UInt16(0), _BACKLOG)
        var port = listener.local_port()
        var stop = _StopOnDrop()
        var thread = NamedThread[_Serve[Self.C]](
            String(_THREAD_NAME), _Serve[Self.C](listener^, connector^, stop.flag)
        )
        self._stop = stop^
        self._thread = thread^
        self._port = port

    def endpoint(self) -> String:
        """`http://127.0.0.1:<port>`: the endpoint a source names."""
        return String("http://127.0.0.1:") + String(Int(self._port))

    def stop(var self) raises -> Self.C:
        """Stop serving and give the fake back. Raises the first error a
        connection met, naming how many requests were answered."""
        self._stop.raise_stop()
        var body = self._thread.join()
        if body.failure.byte_length() > 0:
            raise Error(
                String("LOOPBACK_STORE_FAILED after ") + String(body.served) + " answered request(s): " + body.failure
            )
        return body^.into_connector()

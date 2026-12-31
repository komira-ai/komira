# =============================================================================
# test_http_transport_on_work_stealing.mojo — TlsHttpTransport.request from a
# task on WorkStealingRuntime, against a TLS server on 127.0.0.1
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. A transport that started a private runtime for
# its own request would fail by that name when a service calls it from a
# task. `TlsHttpTransport.request` sends on the reactor its caller passes in.
#
# Each task makes one request in one step, on a worker, with a reactor of the
# step's own (a task holds no `Reactor` between steps, the `StealableTask`
# rule); `RT` is the runtime the task runs on, `WorkStealingRuntime`, whose
# `Sink` is `NoopSink`. The task finishes DONE with "marked " or "unmarked "
# (whether its thread drives a runtime), then the status and body it got, so
# a pass is a request made on a worker and not on the thread that spawned it.
#
# The server runs on an I/O lane thread of a `PerCoreAsyncRuntime` the test
# builds (as in test_client_tls_on_loopback), listens on 127.0.0.1 at a port
# the kernel picks, and serves a fixed number of connections one after
# another: the TLS handshake, then one HTTP/1.1 request, answered `200` with
# `Connection: close` and a body that echoes the request line, the
# `authorization` value and the request body, so a case sees what was sent.
# The transport's connector factory trusts only the test root CA and pins
# the name `localhost`, which the leaf certificate carries.
#
# The cases:
#   * a GET, a POST with a JSON body and a DELETE, each from its own task,
#     come back 200 with what was sent, on a marked thread, while the
#     spawning thread is not marked;
#   * a request to a server whose certificate chains to another CA ends ERR
#     with the client's handshake error, and not with a runtime the call
#     started.
#
# Fixtures: the test certificates of http_core (root_ca signs leaf_cert;
# other_leaf_cert chains to a CA the client does not trust). No clock
# assertion: each case joins its task and then its server.
# =============================================================================

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import (
    BACKEND_EPOLL,
    BACKEND_KQUEUE,
    BACKEND_MOCK,
    Reactor,
)
from async_rt.reactor.socket_setup import inet_loopback_be, wait_readable
from async_rt.runtime.io_lane import IoTicket, IoWork, submit_blocking
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from http_client.http_transport import (
    PM_METHOD_DELETE,
    PM_METHOD_GET,
    PM_METHOD_POST,
    TlsHttpTransport,
)
from http_client.pool import VERIFY_PEER
from http_client.tls_connector import TlsConnector, default_client_tls_config
from http_core.tls import (
    ServerTls,
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TlsConnection,
    tls_init,
)
from http_core.transport.kernel_tcp import KernelTcpConnector


comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"
# The server waits in poll(2) for its socket to be readable when an accept,
# a handshake step or a read would block, so it takes no CPU from the client
# while it waits. Each wait ends when the socket is readable or after
# _WAIT_SLICE_MS; _WAIT_CAP bounds how many it makes, so a client that never
# comes ends the server with an error instead of holding the test. Neither
# is asserted on.
comptime _WAIT_SLICE_MS = 100
comptime _WAIT_CAP = 600
comptime _SPIN_CAP = 1 << 26

comptime _TOKEN = "Bearer tok-ws-1"


def _fixture(name: String) raises -> String:
    return Path(_FIXTURES + name).read_text()


# -----------------------------------------------------------------------------
# The server
# -----------------------------------------------------------------------------


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


def _accept(listener: TcpListener) raises -> Int32:
    for _ in range(_WAIT_CAP):
        var r = listener.try_accept()
        if r.is_ready():
            return Int32(r.value())
        if r.is_error():
            raise Error(
                "test server: accept failed, errno " + String(r.value())
            )
        _ = wait_readable(listener.fd(), Int32(-1), _WAIT_SLICE_MS)
    raise Error("test server: no client connected")


def _handshake(mut conn: TlsConnection, fd: Int32) raises -> Bool:
    var waits = 0
    for _ in range(_SPIN_CAP):
        var outcome = conn.handshake()
        if outcome == TLS_OUTCOME_DONE:
            return True
        if outcome == TLS_OUTCOME_BLOCKED_ON_READ:
            if waits == _WAIT_CAP:
                return False
            waits += 1
            _ = wait_readable(fd, Int32(-1), _WAIT_SLICE_MS)
        elif outcome != TLS_OUTCOME_BLOCKED_ON_WRITE:
            return False
    return False


def _content_length(head: String) -> Int:
    """The value of the `Content-Length` line of a request head, its name
    in any case, 0 when there is none."""
    var at = head.lower().find("\r\ncontent-length: ").or_else(-1)
    if at < 0:
        return 0
    var start = at + String("\r\ncontent-length: ").byte_length()
    var n = 0
    var b = head.as_bytes()
    for i in range(start, len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            break
        n = n * 10 + Int(b[i] - UInt8(ord("0")))
    return n


def _header_value(head: String, name: String) -> String:
    """The value of the line `<name>: <value>` of a request head, `name`
    given in lower case and matched in any case, or `<none>`."""
    var key = String("\r\n") + name + ": "
    var at = head.lower().find(key).or_else(-1)
    if at < 0:
        return String("<none>")
    var start = at + key.byte_length()
    var end = head.find("\r\n", start).or_else(head.byte_length())
    return String(head[byte=start:end])


def _read_request(mut conn: TlsConnection, fd: Int32) raises -> String:
    """Read one request, its head and its body; answer what the server
    echoes: the request line, `|`, the `authorization` value, `|`, the
    body."""
    var got = String()
    for _ in range(_WAIT_CAP):
        var head_end = got.find("\r\n\r\n").or_else(-1)
        if head_end >= 0:
            var head = String(got[byte=0 : head_end + 2])
            var want = head_end + 4 + _content_length(head)
            if got.byte_length() >= want:
                var line = String(
                    head[byte = 0 : head.find("\r\n").or_else(0)]
                )
                return (
                    line
                    + "|"
                    + _header_value(head, "authorization")
                    + "|"
                    + String(got[byte = head_end + 4 : want])
                )
        var buf = List[UInt8](capacity=4096)
        var r = conn.recv(buf, 4096)
        if r[0] == TLS_OUTCOME_DONE:
            if r[1] == 0:
                raise Error("test server: the client closed before its request")
            got += String(unsafe_from_utf8=Span(buf)[0 : r[1]])
        elif r[0] == TLS_OUTCOME_BLOCKED_ON_READ:
            _ = wait_readable(fd, Int32(-1), _WAIT_SLICE_MS)
        else:
            raise Error("test server: the request could not be read")
    raise Error("test server: the request never ended")


def _send_all(mut conn: TlsConnection, text: String) raises:
    var data = text.as_bytes()
    var sent = 0
    for _ in range(_SPIN_CAP):
        if sent == len(data):
            return
        var r = conn.send(data[sent:])
        if r[0] == TLS_OUTCOME_DONE:
            sent += r[1]
        elif r[0] != TLS_OUTCOME_BLOCKED_ON_WRITE:
            raise Error("test server: the answer could not be sent")
    raise Error("test server: the answer was never sent")


struct _TlsServer(IoWork):
    """Serves `connections` connections on `listener`, one after another,
    and records for each the echo it answered, or `<no handshake>`."""

    var listener: TcpListener
    var tls: ServerTls
    var connections: Int
    var served: List[String]

    def __init__(
        out self,
        var listener: TcpListener,
        var tls: ServerTls,
        connections: Int,
    ):
        self.listener = listener^
        self.tls = tls^
        self.connections = connections
        self.served = List[String]()

    def run(mut self) raises:
        for _ in range(self.connections):
            var fd = _accept(self.listener)
            var socket = TcpStream(fd)
            var conn = self.tls.connection()
            conn.bind_fd(fd)
            if _handshake(conn, fd):
                var echo = _read_request(conn, fd)
                _send_all(
                    conn,
                    String("HTTP/1.1 200 OK\r\nContent-Length: ")
                    + String(echo.byte_length())
                    + "\r\nConnection: close\r\n\r\n"
                    + echo,
                )
                _ = conn.shutdown()
                self.served.append(echo^)
            else:
                self.served.append(String("<no handshake>"))
            _ = conn^
            _ = socket^


def _serve(
    mut lane: PerCoreAsyncRuntime[NoopSink],
    var listener: TcpListener,
    cert: String,
    key: String,
    connections: Int,
) raises -> IoTicket[_TlsServer]:
    """Start a server on `listener` presenting fixture `cert` with `key`
    for `connections` connections."""
    var alpn: List[String] = ["http/1.1"]
    var tls = ServerTls(_fixture(cert), _fixture(key), alpn)
    var sub = submit_blocking(
        lane.dispatcher(), _TlsServer(listener^, tls^, connections)
    )
    return sub.take_ticket()


def _finish(var ticket: IoTicket[_TlsServer]) raises -> List[String]:
    """Wait for the server job and give what it served."""
    var server = ticket^.wait()
    return server.served.copy()


# -----------------------------------------------------------------------------
# The client: TlsHttpTransport from a task
# -----------------------------------------------------------------------------


def _loopback_tls(host: String) raises -> TlsConnector[KernelTcpConnector]:
    """The transport's connector factory: the public-CA client config with
    its trust store replaced by the test root CA, and the name `localhost`
    pinned, so a URL that names 127.0.0.1 is checked against the name the
    leaf certificate carries."""
    var config = default_client_tls_config()
    config.wipe_trust()
    config.add_trust_pem(_fixture("root_ca.pem"))
    var connector = TlsConnector[KernelTcpConnector](
        config^, KernelTcpConnector.new(), VERIFY_PEER
    )
    connector.set_server_name_for_next_connect(String("localhost"))
    return connector^


def _backend() -> UInt8:
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


struct _Request(StealableTask):
    """A task whose one step makes one `TlsHttpTransport.request`. It
    finishes DONE with "marked " or "unmarked ", then the status, a space
    and the body; ERR with the request's message."""

    comptime Output = String

    var method: Int
    var url: String
    var body: String

    def __init__(out self, method: Int, url: String, body: String):
        self.method = method
        self.url = url
        self.body = body

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var mark = String("marked ") if thread_drives_runtime() else String(
            "unmarked "
        )
        try:
            var reactor = Reactor[NoopSink](
                NoopSink(_placeholder=UInt8(0)), _backend()
            )
            var transport = TlsHttpTransport(_loopback_tls)
            var resp = transport.request[_Rt](
                self.method,
                self.url,
                String("Authorization"),
                String(_TOKEN),
                self.body,
                reactor,
            )
            return TaskStep[String].done(
                mark + String(resp.status) + " " + resp.body
            )
        except e:
            return TaskStep[String].error(String(e))


comptime _Rt = WorkStealingRuntime[_Request]
"""The runtime the tasks run on, and the `RT` of each request."""


def _runtime() raises -> _Rt:
    return _Rt(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )


def _join_done(var handle: WorkStealingJoinHandle[_Request]) raises -> String:
    """Join a task that must finish DONE; its value. A task that ended ERR
    fails here with its message, so a NestedRuntimeError is named."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(
            String("the task did not finish DONE: ") + outcome.message()
        )
    return outcome.take_value()


def _listen() raises -> TcpListener:
    """A listener on 127.0.0.1 at a port the kernel picks."""
    return TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_requests_from_a_work_stealing_task_need_no_runtime_of_their_own(
) raises:
    """A GET, a POST with a body and a DELETE, each from a task on a worker,
    reach the server with the auth header and body given, and come back 200
    on a marked thread."""
    tls_init()
    var lane = _lane()
    var listener = _listen()
    var base = String("https://127.0.0.1:") + String(listener.local_port())
    var server = _serve(lane, listener^, "leaf_cert.pem", "leaf_key.pem", 3)
    var rt = _runtime()

    var got = _join_done(
        rt.spawn(_Request(PM_METHOD_GET, base + "/v1/items", String("")))
    )
    assert_equal(got, "marked 200 GET /v1/items HTTP/1.1|" + _TOKEN + "|")
    got = _join_done(
        rt.spawn(_Request(PM_METHOD_POST, base + "/v1/items", '{"n":1}'))
    )
    assert_equal(
        got, "marked 200 POST /v1/items HTTP/1.1|" + _TOKEN + '|{"n":1}'
    )
    got = _join_done(
        rt.spawn(_Request(PM_METHOD_DELETE, base + "/v1/items/7", String("")))
    )
    assert_equal(got, "marked 200 DELETE /v1/items/7 HTTP/1.1|" + _TOKEN + "|")
    assert_false(thread_drives_runtime())

    var served = _finish(server^)
    lane.shutdown()
    assert_equal(len(served), 3)
    _ = rt^


def test_an_untrusted_server_from_a_work_stealing_task_ends_with_the_handshake_error(
) raises:
    """A request from a task to a server whose certificate chains to
    another CA ends ERR with the client's handshake error, not with a
    runtime the call started; the server saw no handshake complete."""
    tls_init()
    var lane = _lane()
    var listener = _listen()
    var url = (
        String("https://127.0.0.1:")
        + String(listener.local_port())
        + "/v1/items"
    )
    var server = _serve(
        lane, listener^, "other_leaf_cert.pem", "other_leaf_key.pem", 1
    )
    var rt = _runtime()

    var handle = rt.spawn(_Request(PM_METHOD_GET, url, String("")))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_true(msg.find("handshake failed").or_else(-1) >= 0, msg)
    assert_false("NestedRuntimeError" in msg, msg)

    var served = _finish(server^)
    lane.shutdown()
    assert_equal(len(served), 1)
    assert_equal(served[0], "<no handshake>")
    _ = rt^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

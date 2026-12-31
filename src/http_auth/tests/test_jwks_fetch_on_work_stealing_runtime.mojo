# =============================================================================
# test_jwks_fetch_on_work_stealing_runtime.mojo: the production JWKS fetcher
# runs on a worker of WorkStealingRuntime.
# =============================================================================
#
# A worker thread of WorkStealingRuntime is marked as one that drives a
# runtime, so building a runtime on it raises NestedRuntimeError
# (async_rt/runtime/nested_runtime.mojo). A worker refuses only the building
# of a runtime: the task builds a plain Reactor (not a runtime) in its step,
# drives it, and passes it to the fetch, which runs on the reactor its caller
# passes in. This test fetches a JWK Set from a task on that runtime, and the
# fetch must reach the issuer and bring back its answer.
#
# The issuer is a TLS server on 127.0.0.1 at a port the kernel picks, run on
# the test's own thread (not a worker) after the task is spawned: it serves
# one connection, records the request line it read, and answers 200 with a
# fixed JWK Set and a Cache-Control header. Its waits spin on non-blocking
# calls, each bounded by `_SPIN_CAP`, so a client that never comes ends the
# test with an error instead of a hang. The fetcher dials through a connector
# that trusts only http_core's test CA, under the name `localhost`, which the
# test certificate carries.
#
# Fixtures: the test certificates of http_core (root_ca signs leaf_cert).
# =============================================================================

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_setup import inet_loopback_be
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from http_auth import HttpsJwksFetcher, JwksFetchResult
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
# The server's waits spin on non-blocking calls; this bounds each one.
comptime _SPIN_CAP = 1 << 26
comptime _JWKS = '{"keys":[]}'


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _fixture(name: String) raises -> String:
    return Path(_FIXTURES + name).read_text()


def _test_ca(host: String) raises -> TlsConnector[KernelTcpConnector]:
    """A connector that trusts only the test CA and verifies the peer under
    `localhost`, the name the test certificate carries (the URL dials the
    address 127.0.0.1)."""
    var config = default_client_tls_config()
    config.wipe_trust()
    config.add_trust_pem(_fixture("root_ca.pem"))
    # The two-argument form verifies the peer.
    var connector = TlsConnector[KernelTcpConnector](
        config^, KernelTcpConnector.new()
    )
    connector.set_server_name_for_next_connect(String("localhost"))
    return connector^


# -----------------------------------------------------------------------------
# The task: one fetch, on a worker.
# -----------------------------------------------------------------------------


struct _FetchTask(StealableTask):
    """Fetches `url` in its one step and finishes with the result, or fails
    with the fetch's error text."""

    comptime Output = JwksFetchResult

    var url: String

    def __init__(out self, var url: String):
        self.url = url^

    def step(mut self, mut io: StepIo) -> TaskStep[JwksFetchResult]:
        try:
            var fetcher = HttpsJwksFetcher(_test_ca)
            # The reactor is a local of the step: a task holds no Reactor.
            var reactor = _reactor()
            return TaskStep[JwksFetchResult].done(
                fetcher.fetch[WorkStealingRuntime[_FetchTask]](
                    self.url, reactor
                )
            )
        except e:
            return TaskStep[JwksFetchResult].error(String(e))


# -----------------------------------------------------------------------------
# The issuer: one TLS connection, served on the test's thread.
# -----------------------------------------------------------------------------


def _accept(listener: TcpListener) raises -> Int32:
    for _ in range(_SPIN_CAP):
        var r = listener.try_accept()
        if r.is_ready():
            return Int32(r.value())
        if r.is_error():
            raise Error("test issuer: accept failed, errno " + String(r.value()))
    raise Error("test issuer: no client connected")


def _handshake(mut conn: TlsConnection) raises:
    for _ in range(_SPIN_CAP):
        var outcome = conn.handshake()
        if outcome == TLS_OUTCOME_DONE:
            return
        if (
            outcome != TLS_OUTCOME_BLOCKED_ON_READ
            and outcome != TLS_OUTCOME_BLOCKED_ON_WRITE
        ):
            raise Error("test issuer: the TLS handshake failed")
    raise Error("test issuer: the TLS handshake never ended")


def _read_request_head(mut conn: TlsConnection) raises -> String:
    var got = String()
    for _ in range(_SPIN_CAP):
        if got.find("\r\n\r\n").or_else(-1) >= 0:
            return got
        var buf = List[UInt8](capacity=4096)
        var r = conn.recv(buf, 4096)
        if r[0] == TLS_OUTCOME_DONE:
            if r[1] == 0:
                raise Error("test issuer: the client closed before its request")
            got += String(unsafe_from_utf8=Span(buf)[0 : r[1]])
        elif r[0] != TLS_OUTCOME_BLOCKED_ON_READ:
            raise Error("test issuer: the request could not be read")
    raise Error("test issuer: the request never ended")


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
            raise Error("test issuer: the answer could not be sent")
    raise Error("test issuer: the answer was never sent")


def _serve_one(listener: TcpListener) raises -> String:
    """Serve one connection: the JWK Set with `Cache-Control: max-age=60`.
    Returns the request line the client sent."""
    var alpn: List[String] = ["http/1.1"]
    var tls = ServerTls(_fixture("leaf_cert.pem"), _fixture("leaf_key.pem"), alpn)
    var fd = _accept(listener)
    var socket = TcpStream(fd)
    var conn = tls.connection()
    conn.bind_fd(fd)
    _handshake(conn)
    var head = _read_request_head(conn)
    _send_all(
        conn,
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Cache-Control: max-age=60\r\nContent-Length: "
        + String(_JWKS.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + _JWKS,
    )
    _ = conn.shutdown()
    _ = conn^
    _ = socket^
    return String(head[byte = 0 : head.find("\r\n").or_else(-1)])


# -----------------------------------------------------------------------------
# The case.
# -----------------------------------------------------------------------------


def test_a_fetch_from_a_work_stealing_task_reaches_the_issuer() raises:
    """A task on WorkStealingRuntime fetches the JWK Set: the fetch does not
    fail with NestedRuntimeError, it reaches the issuer with a GET of the
    URL's path, and the task finishes with the issuer's status, its
    Cache-Control header and its body."""
    tls_init()
    var listener = TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))
    var url = "https://127.0.0.1:" + String(listener.local_port()) + "/keys"
    var rt = WorkStealingRuntime[_FetchTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=1,
            worker_threads=Optional[Int](2),
        )
    )
    var handle = rt.spawn(_FetchTask(url))
    var request_line = String()
    var issuer_error = String()
    try:
        request_line = _serve_one(listener)
    except e:
        issuer_error = String(e)
    var outcome = handle^.join()
    _ = rt^
    _ = listener^
    # The task's own error first: it says why the fetch never came.
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    assert_equal(issuer_error, String(""))
    assert_equal(request_line, String("GET /keys HTTP/1.1"))
    var fetched = outcome.take_value()
    assert_equal(fetched.status, 200)
    assert_true(Bool(fetched.cache_control))
    assert_equal(fetched.cache_control.value(), String("max-age=60"))
    assert_equal(
        String(unsafe_from_utf8=Span(fetched.body)), String(_JWKS)
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

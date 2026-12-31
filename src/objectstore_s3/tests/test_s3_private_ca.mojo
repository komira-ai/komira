# A custom `https://` endpoint whose certificate a private CA signed
# (`S3Config.ca_file`, trust.mojo): the store trusts that CA, and no other.
#
# A server on an I/O lane thread listens on 127.0.0.1 at a port the kernel
# picks and serves a fixed number of connections: the TLS handshake with
# http_core's test leaf certificate (CN and SAN `localhost`, signed by the
# test root CA), then one HTTP/1.1 request, read whole and answered by
# komira's fake S3 (`FakeS3Connector.serve`), which closes the connection.
# The store dials `https://localhost:<port>` over the kernel TCP connector,
# one attempt per request, so each request is one connection.
#
# Fixtures: http_core's test certificates (root_ca signs leaf_cert;
# other_ca signs other_leaf_cert and is a CA the leaf does not chain to).

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, BACKEND_MOCK, Reactor
from async_rt.reactor.socket_setup import inet_loopback_be
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.io_lane import IoTicket, IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from http_core.tls import (
    ServerTls,
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TlsConnection,
    tls_init,
)
from http_core.transport.io_stream import TRANSPORT_KIND_KERNEL_TCP
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.types import STORE_ERR_NOT_SENT, ObjectMeta, StoreError
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config, s3_connector_factory
from objectstore_s3.trust import _S3Dial
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"
comptime _RT = BlockingRuntime[NoopSink]
comptime _Cond = S3ConditionalStore[_RT, KernelTcpConnector, StaticCredsSource, FixedClock]
# The server's waits spin on non-blocking calls; this bounds each one, so a
# client that never comes ends the job with an error instead of a hang.
comptime _SPIN_CAP = 1 << 26


def _fixture(name: String) raises -> String:
    with open(_FIXTURES + name, "r") as f:
        return f.read()


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


def _accept(listener: TcpListener) raises -> Int32:
    for _ in range(_SPIN_CAP):
        var r = listener.try_accept()
        if r.is_ready():
            return Int32(r.value())
        if r.is_error():
            raise Error("test server: accept failed, errno " + String(r.value()))
    raise Error("test server: no client connected")


def _handshake(mut conn: TlsConnection) -> Bool:
    for _ in range(_SPIN_CAP):
        var outcome = conn.handshake()
        if outcome == TLS_OUTCOME_DONE:
            return True
        if outcome != TLS_OUTCOME_BLOCKED_ON_READ and outcome != TLS_OUTCOME_BLOCKED_ON_WRITE:
            return False
    return False


def _content_length(head: String) raises -> Int:
    var lines = head.split("\r\n")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon > 0 and String(line[byte=0:colon]).lower() == "content-length":
            return Int(String(String(line[byte = colon + 1 :]).strip()))
    return 0


def _read_request(mut conn: TlsConnection) raises -> List[UInt8]:
    """One whole request: its head, then the bytes its Content-Length says."""
    var got = List[UInt8]()
    var want = -1
    for _ in range(_SPIN_CAP):
        if want < 0:
            var text = String(unsafe_from_utf8=Span(got))
            var end = text.find("\r\n\r\n").or_else(-1)
            if end >= 0:
                want = end + 4 + _content_length(String(text[byte=0:end]))
        if want >= 0 and len(got) >= want:
            return got^
        var buf = List[UInt8](capacity=65536)
        var r = conn.recv(buf, 65536)
        if r[0] == TLS_OUTCOME_DONE:
            if r[1] == 0:
                raise Error("test server: the client closed before its request ended")
            got.extend(Span(buf)[0 : r[1]])
        elif r[0] != TLS_OUTCOME_BLOCKED_ON_READ:
            raise Error("test server: the request could not be read")
    raise Error("test server: the request never ended")


def _send_all(mut conn: TlsConnection, data: List[UInt8]) raises:
    var sent = 0
    for _ in range(_SPIN_CAP):
        if sent == len(data):
            return
        var r = conn.send(Span(data)[sent:])
        if r[0] == TLS_OUTCOME_DONE:
            sent += r[1]
        elif r[0] != TLS_OUTCOME_BLOCKED_ON_WRITE:
            raise Error("test server: the answer could not be sent")
    raise Error("test server: the answer was never sent")


struct _FakeS3OverTls(IoWork):
    """Serves connections on `listener`, one after another, until it has
    answered `answers` requests (each answered by `fake`) or accepted
    `connections` connections; records whether each handshake completed."""

    var listener: TcpListener
    var tls: ServerTls
    var answers: Int
    var connections: Int
    var fake: FakeS3Connector
    var handshakes: List[Bool]
    var answered: Int

    def __init__(out self, var listener: TcpListener, var tls: ServerTls, answers: Int, connections: Int):
        self.listener = listener^
        self.tls = tls^
        self.answers = answers
        self.connections = connections
        self.fake = FakeS3Connector()
        self.handshakes = List[Bool]()
        self.answered = 0

    def seen(self) -> String:
        """What the server saw, for an assertion's message."""
        var out = String("answered=") + String(self.answered) + " handshakes="
        for i in range(len(self.handshakes)):
            out += "1" if self.handshakes[i] else "0"
        return out^

    def run(mut self) raises:
        while self.answered < self.answers and len(self.handshakes) < self.connections:
            var fd = _accept(self.listener)
            var socket = TcpStream(fd)
            var conn = self.tls.connection()
            conn.bind_fd(fd)
            var done = _handshake(conn)
            if done:
                _send_all(conn, self.fake.serve(_read_request(conn)))
                self.answered += 1
                _ = conn.shutdown()
            self.handshakes.append(done)
            _ = conn^
            _ = socket^


def _serve(
    mut lane: PerCoreAsyncRuntime[NoopSink], var listener: TcpListener, answers: Int, connections: Int
) raises -> IoTicket[_FakeS3OverTls]:
    var alpn: List[String] = ["http/1.1"]
    var tls = ServerTls(_fixture("leaf_cert.pem"), _fixture("leaf_key.pem"), alpn)
    var sub = submit_blocking(lane.dispatcher(), _FakeS3OverTls(listener^, tls^, answers, connections))
    return sub.take_ticket()


def _config(endpoint: String, ca_file: String) raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint=endpoint,
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=1,
            deadline_ms=Int64(60_000),
        ),
        ca_file=ca_file,
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _mk_tcp() raises -> KernelTcpConnector:
    return KernelTcpConnector.new()


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def test_a_custom_ca_is_trusted_for_the_endpoint_it_signed() raises:
    """A PUT and a GET over TLS to an endpoint whose certificate the named
    CA signed: both handshakes complete and the object reads back."""
    tls_init()
    var lane = _lane()
    var listener = TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))
    var endpoint = String("https://localhost:") + String(Int(listener.local_port()))
    var server = _serve(lane, listener^, 2, 4)
    var store = _Cond.built(
        "lake",
        _config(endpoint, _FIXTURES + "root_ca.pem"),
        _mk_tcp,
        _reactor(),
        HttpClientConfig.defaults(),
        _creds(),
        FixedClock(_T0),
    )
    var meta: ObjectMeta
    try:
        meta = store.put(Path.parse("k"), _bytes("over a private CA"))
    except e:
        raise Error("the PUT to " + endpoint + " failed: " + String(e))
    var got: List[UInt8]
    try:
        got = store.get(Path.parse("k"))
    except e:
        raise Error("the GET from " + endpoint + " failed: " + String(e))
    var served = server^.wait()
    # The lane runs the server: it lives until the server is done.
    lane.shutdown()
    assert_equal(String(unsafe_from_utf8=Span(got)), "over a private CA")
    assert_true(meta.etag.byte_length() > 0)
    # Every connection the store made completed its handshake.
    assert_equal(served.seen(), "answered=2 handshakes=11")


def test_an_unknown_ca_is_refused_before_a_request_is_sent() raises:
    """The same endpoint, trusting a CA that did not sign its certificate:
    the handshake fails as the certificate is untrusted, so no request is
    sent (the server answers only after a handshake that completes), and
    the PUT raises that refusal."""
    tls_init()
    var lane = _lane()
    var listener = TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))
    var endpoint = String("https://localhost:") + String(Int(listener.local_port()))
    var server = _serve(lane, listener^, 1, 1)
    var store = _Cond.built(
        "lake",
        _config(endpoint, _FIXTURES + "other_ca.pem"),
        _mk_tcp,
        _reactor(),
        HttpClientConfig.defaults(),
        _creds(),
        FixedClock(_T0),
    )
    try:
        _ = store.put(Path.parse("k"), _bytes("must not arrive"))
        raise Error("a PUT under an unknown CA was answered")
    except e:
        # The store raises NOT_SENT (no request left), carrying the TLS
        # handshake's refusal of the server's certificate.
        assert_equal(StoreError.kind_of(String(e)), STORE_ERR_NOT_SENT, String(e))
        assert_true(String(e).find("handshake failed").or_else(-1) >= 0, String(e))
        assert_true(String(e).find("Certificate is untrusted").or_else(-1) >= 0, String(e))
    var served = server^.wait()
    # The lane runs the server: it lives until the server is done.
    lane.shutdown()
    assert_equal(served.seen(), "answered=0 handshakes=0")


def test_a_ca_file_that_cannot_be_read_is_refused_when_the_store_is_built() raises:
    try:
        _ = _Cond.built(
            "lake",
            _config("https://localhost:1", "absent/ca.pem"),
            _mk_tcp,
            _reactor(),
        _reactor(),
            HttpClientConfig.defaults(),
            _creds(),
            FixedClock(_T0),
        )
        raise Error("a store trusting an absent CA file was built")
    except e:
        assert_true(String(e).startswith("TlsTrust: absent/ca.pem cannot be read: "), String(e))


def _mk_claims_tls() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(List[UInt8]()))


def _mk_scripted_plain() raises -> ScriptedConnector:
    return ScriptedConnector()


def test_a_connector_that_dials_tls_itself_is_refused_with_a_ca_file() raises:
    try:
        _ = S3ConditionalStore[_RT, ScriptedConnector, StaticCredsSource, FixedClock].built(
            "lake",
            _config("https://localhost:1", _FIXTURES + "root_ca.pem"),
            _mk_claims_tls,
            _reactor(),
            HttpClientConfig.defaults(),
            _creds(),
            FixedClock(_T0),
        )
        raise Error("TLS was laid over a connector that dials TLS")
    except e:
        assert_equal(
            String(e),
            "S3Config.ca_file: the connector dials TLS itself; with a CA file it must dial plain TCP, and the"
            + " store lays TLS trusting that file over it",
        )


def test_a_ca_file_is_only_for_a_custom_https_endpoint() raises:
    for endpoint in ["http://127.0.0.1:9000", ""]:
        try:
            _ = _config(endpoint, _FIXTURES + "root_ca.pem")
            raise Error("a CA file was taken for '" + endpoint + "'")
        except e:
            assert_equal(
                String(e),
                "S3Config: ca_file is for a custom https:// endpoint, and the endpoint is '" + endpoint + "'",
            )


def test_the_production_factory_dials_plain_under_a_ca_file() raises:
    """With a CA file the factory gives the plain connector, which the
    store's own TLS goes over; without one an https endpoint gets TLS."""
    var with_ca = s3_connector_factory[ScriptedConnector](
        "https://localhost:1", _mk_scripted_plain, _mk_claims_tls, "ca.pem"
    )
    assert_false(with_ca().is_tls())
    var without = s3_connector_factory[ScriptedConnector]("https://localhost:1", _mk_scripted_plain, _mk_claims_tls)
    assert_true(without().is_tls())


def test_the_dial_answers_for_the_arm_it_holds() raises:
    """With a CA file the dial is TLS over the kernel TCP connector; with
    none it is the caller's connector, answering for itself."""
    tls_init()
    var tls = _S3Dial[KernelTcpConnector](
        _config("https://localhost:1", _FIXTURES + "root_ca.pem"), KernelTcpConnector.new()
    )
    assert_true(tls.is_tls())
    assert_equal(tls.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)
    tls.set_dial_host("localhost")
    var plain = _S3Dial[ScriptedConnector](_config("http://127.0.0.1:9000", ""), ScriptedConnector())
    assert_false(plain.is_tls())
    assert_equal(plain.transport_kind(), ScriptedConnector().transport_kind())
    plain.set_dial_host("127.0.0.1")
    var claims = _S3Dial[ScriptedConnector](_config("http://127.0.0.1:9000", ""), _mk_claims_tls())
    assert_true(claims.is_tls(), "the plain arm does not answer for its connector")


def main() raises:
    test_a_custom_ca_is_trusted_for_the_endpoint_it_signed()
    test_an_unknown_ca_is_refused_before_a_request_is_sent()
    test_a_ca_file_that_cannot_be_read_is_refused_when_the_store_is_built()
    test_a_connector_that_dials_tls_itself_is_refused_with_a_ca_file()
    test_a_ca_file_is_only_for_a_custom_https_endpoint()
    test_the_production_factory_dials_plain_under_a_ca_file()
    test_the_dial_answers_for_the_arm_it_holds()
    print("OK")

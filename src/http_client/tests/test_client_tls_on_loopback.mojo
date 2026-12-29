# =============================================================================
# test_client_tls_on_loopback.mojo — ClientTlsConnector and
# JudgedAddressConnector against a TLS server on 127.0.0.1
# =============================================================================
#
# A server on an I/O lane thread listens on 127.0.0.1 at a port the kernel
# picks, and serves a fixed number of connections: the TLS handshake (it
# asks for a client certificate that chains to either test CA), then one
# HTTP/1.1 request answered `200 ok` with `Connection: close`. For each
# connection it records the name the client sent in SNI, the client's leaf
# certificate, and whether the handshake completed. The client is
# `HttpClient` over the connectors under test, dialling with the kernel TCP
# connector; every request is a new connection.
#
# The cases:
#   * a client certificate replaced in place is the one the next request
#     presents: both files are rewritten between two requests, and the
#     server sees the first pair's leaf, then the second's;
#   * a renewal caught between its two renames (a new key beside the old
#     certificate) and a certificate file that is gone each keep the pair
#     in use, and the request still succeeds;
#   * a server certificate from another CA is refused when the client
#     trusts one given CA, and when it trusts the bundled roots; trusting
#     that other CA instead lets the same server through;
#   * dialling a judged address: the name sent in SNI is the URL's
#     (`localhost`), not the address (127.0.0.1), and the request succeeds;
#     under a URL name the certificate does not carry the handshake fails,
#     although the certificate does carry the address dialled, so the check
#     is against the name; that name has no address, so reaching the server
#     at all shows the client dialled the judged address without a lookup.
#
# Fixtures: the test certificates of http_core (root_ca signs leaf_cert and
# client_cert; other_ca signs other_leaf_cert and other_client_cert). The
# identity files are written in the test's scratch directory.
# =============================================================================

from std.os import remove
from std.os.path import exists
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
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from encoding import pem_decode
from http_client.client import HttpClient, build_get_request
from http_client.client_tls import ClientIdentity, ClientTlsConnector, TlsTrust
from http_client.header_map import HeaderMap
from http_client.judged_address import JudgedAddressConnector
from http_client.url import Url
from http_core.tls import (
    ServerTls,
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TlsConnection,
    client_cert_chain,
    tls_init,
)
from http_core.transport.io_stream import Connector
from http_core.transport.kernel_tcp import KernelTcpConnector
from net.dns import IpAddr
from runtime_paths import test_tmpdir


comptime _RT = PerCoreAsyncRuntime[NoopSink]
comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"
# The server waits in poll(2) for its socket to be readable when an accept,
# a handshake step or a read would block, so it takes no CPU from the client
# while it waits and sees a client that closed at once. Each wait ends when
# the socket is readable or after _WAIT_SLICE_MS; _WAIT_CAP bounds how many
# it makes (about 60 s of waiting at most), so a client that never comes
# ends the job with an error instead of a hang. A send that would block is tried again, at most _SPIN_CAP times.
comptime _WAIT_SLICE_MS = 100
comptime _WAIT_CAP = 600
comptime _SPIN_CAP = 1 << 26


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _fixture(name: String) raises -> String:
    return Path(_FIXTURES + name).read_text()


def _leaf_der(name: String) raises -> List[UInt8]:
    """The DER of the first certificate in fixture `name`."""
    return pem_decode(_fixture(name), "CERTIFICATE")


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


def _scratch(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _write(path: String, text: String) raises:
    Path(path).write_text(text)


def _both_cas() raises -> String:
    """A CA file holding both test CAs: the server takes a client
    certificate from either, so it records whichever the client presents."""
    var path = _scratch("k31_both_cas.pem")
    _write(path, _fixture("root_ca.pem") + _fixture("other_ca.pem"))
    return path


struct _Served(Copyable, Movable):
    """What the server saw on one connection."""

    var sni: String
    var client_leaf: List[UInt8]
    var handshake_done: Bool

    def __init__(
        out self, sni: String, var client_leaf: List[UInt8], handshake_done: Bool
    ):
        self.sni = sni
        self.client_leaf = client_leaf^
        self.handshake_done = handshake_done


def _accept(listener: TcpListener) raises -> Int32:
    for _ in range(_WAIT_CAP):
        var r = listener.try_accept()
        if r.is_ready():
            return Int32(r.value())
        if r.is_error():
            raise Error("test server: accept failed, errno " + String(r.value()))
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


def _read_request_head(mut conn: TlsConnection, fd: Int32) raises:
    var got = String()
    for _ in range(_WAIT_CAP):
        if got.find("\r\n\r\n").or_else(-1) >= 0:
            return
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
    """Serves `connections` connections on `listener`, one after another."""

    var listener: TcpListener
    var tls: ServerTls
    var connections: Int
    var served: List[_Served]

    def __init__(
        out self, var listener: TcpListener, var tls: ServerTls, connections: Int
    ):
        self.listener = listener^
        self.tls = tls^
        self.connections = connections
        self.served = List[_Served]()

    def run(mut self) raises:
        for _ in range(self.connections):
            var fd = _accept(self.listener)
            var socket = TcpStream(fd)
            var conn = self.tls.connection()
            conn.bind_fd(fd)
            var done = _handshake(conn, fd)
            var sni = String("")
            var name = conn.sni_hostname()
            if name:
                sni = name.value()
            var leaf = List[UInt8]()
            if done:
                var chain = client_cert_chain(conn)
                if len(chain) > 0:
                    leaf = chain[0].copy()
                _read_request_head(conn, fd)
                _send_all(
                    conn,
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n"
                    "Connection: close\r\n\r\nok",
                )
                _ = conn.shutdown()
            self.served.append(_Served(sni, leaf^, done))
            _ = conn^
            _ = socket^


def _listen() raises -> TcpListener:
    """A listener on 127.0.0.1 at a port the kernel picks."""
    return TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))


def _serve(
    mut lane: PerCoreAsyncRuntime[NoopSink],
    var listener: TcpListener,
    cert: String,
    key: String,
    connections: Int,
) raises -> IoTicket[_TlsServer]:
    """Start a server on `listener` presenting fixture `cert` with `key`,
    asking for a client certificate from either test CA, for `connections`
    connections."""
    var alpn: List[String] = ["http/1.1"]
    var tls = ServerTls(
        _fixture(cert), _fixture(key), alpn, Optional[String](_both_cas())
    )
    var sub = submit_blocking(
        lane.dispatcher(), _TlsServer(listener^, tls^, connections)
    )
    return sub.take_ticket()


def _finish(var ticket: IoTicket[_TlsServer]) raises -> List[_Served]:
    """Wait for the server job and give what it saw."""
    var server = ticket^.wait()
    return server.served.copy()


def _get[C: Connector](mut client: HttpClient[C], url: String) raises -> String:
    """GET `url`; the status and body as "<status> <body>"."""
    var reactor = _reactor()
    var req = build_get_request(Url.parse(url), HeaderMap())
    var resp = client.send_buffered[_RT](req^, reactor)
    return String(Int(resp.status)) + " " + String(
        unsafe_from_utf8=Span(resp.body.bytes_ref())
    )


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_a_replaced_client_certificate_is_presented_by_the_next_request() raises:
    tls_init()
    var lane = _lane()
    var listener = _listen()
    var port = listener.local_port()
    var server = _serve(lane, listener^, "leaf_cert.pem", "leaf_key.pem", 4)
    var url = "https://localhost:" + String(port) + "/hello"
    var cert_path = _scratch("k31_host_cert.pem")
    var key_path = _scratch("k31_host_key.pem")
    _write(cert_path, _fixture("client_cert.pem"))
    _write(key_path, _fixture("client_key.pem"))

    var client = HttpClient[ClientTlsConnector[KernelTcpConnector]].with_defaults(
        ClientTlsConnector[KernelTcpConnector](
            KernelTcpConnector.new(),
            TlsTrust.from_pem_file(_FIXTURES + "root_ca.pem"),
            Optional[ClientIdentity](ClientIdentity(cert_path.copy(), key_path.copy())),
        )
    )
    # 1: the pair the connector was made with.
    assert_equal(_get(client, url), "200 ok")
    # 2: both files replaced in place, as a renewal does.
    _write(cert_path, _fixture("other_client_cert.pem"))
    _write(key_path, _fixture("other_client_key.pem"))
    assert_equal(_get(client, url), "200 ok")
    # 3: a renewal caught between its renames: a key that is not the
    # certificate's. The pair in use is kept.
    _write(key_path, _fixture("client_key.pem"))
    assert_equal(_get(client, url), "200 ok")
    # 4: the certificate file is gone. The pair in use is kept.
    remove(cert_path)
    assert_equal(_get(client, url), "200 ok")

    var served = _finish(server^)
    lane.shutdown()
    remove(key_path)
    assert_equal(len(served), 4)
    assert_true(served[0].client_leaf == _leaf_der("client_cert.pem"))
    assert_true(served[1].client_leaf == _leaf_der("other_client_cert.pem"))
    assert_true(served[2].client_leaf == _leaf_der("other_client_cert.pem"))
    assert_true(served[3].client_leaf == _leaf_der("other_client_cert.pem"))


def test_a_server_certificate_from_another_ca_is_refused() raises:
    tls_init()
    var lane = _lane()
    # The server's certificate is other_ca's; the client trusts root_ca.
    var listener = _listen()
    var port = listener.local_port()
    var server = _serve(lane, listener^, "other_leaf_cert.pem", "other_leaf_key.pem", 3)
    var url = "https://localhost:" + String(port) + "/"

    var given = HttpClient[ClientTlsConnector[KernelTcpConnector]].with_defaults(
        ClientTlsConnector[KernelTcpConnector](
            KernelTcpConnector.new(),
            TlsTrust.from_pem_file(_FIXTURES + "root_ca.pem"),
        )
    )
    var refused = String()
    try:
        _ = _get(given, url)
    except e:
        refused = String(e)
    assert_true(refused.find("handshake failed").or_else(-1) >= 0, refused)

    # The bundled roots do not hold a test CA either.
    var bundled = HttpClient[
        ClientTlsConnector[KernelTcpConnector]
    ].with_defaults(
        ClientTlsConnector[KernelTcpConnector](
            KernelTcpConnector.new(), TlsTrust.bundled()
        )
    )
    var refused_bundled = String()
    try:
        _ = _get(bundled, url)
    except e:
        refused_bundled = String(e)
    assert_true(refused_bundled.find("handshake failed").or_else(-1) >= 0, refused_bundled)

    # Trusting the CA that did sign it lets the same server through.
    var other = HttpClient[ClientTlsConnector[KernelTcpConnector]].with_defaults(
        ClientTlsConnector[KernelTcpConnector](
            KernelTcpConnector.new(),
            TlsTrust.from_pem_file(_FIXTURES + "other_ca.pem"),
        )
    )
    assert_equal(_get(other, url), "200 ok")

    var served = _finish(server^)
    lane.shutdown()
    assert_equal(len(served), 3)
    assert_false(served[0].handshake_done)
    assert_false(served[1].handshake_done)
    assert_true(served[2].handshake_done)


def test_a_judged_address_is_dialled_under_the_urls_name() raises:
    tls_init()
    var lane = _lane()
    var listener = _listen()
    var port = listener.local_port()
    var server = _serve(lane, listener^, "leaf_cert.pem", "leaf_key.pem", 2)
    var judged = IpAddr(family=Int32(2), v4_be=inet_loopback_be())
    var client = HttpClient[
        JudgedAddressConnector[ClientTlsConnector[KernelTcpConnector]]
    ].with_defaults(
        JudgedAddressConnector[ClientTlsConnector[KernelTcpConnector]](
            ClientTlsConnector[KernelTcpConnector](
                KernelTcpConnector.new(),
                TlsTrust.from_pem_file(_FIXTURES + "root_ca.pem"),
            ),
            judged,
        )
    )
    # The certificate names localhost and 127.0.0.1.
    assert_equal(
        _get(client, "https://localhost:" + String(port) + "/"),
        "200 ok",
    )
    # judged.invalid has no address and the certificate does not name it.
    var refused = String()
    try:
        _ = _get(client, "https://judged.invalid:" + String(port) + "/")
    except e:
        refused = String(e)
    assert_true(refused.find("handshake failed").or_else(-1) >= 0, refused)

    var served = _finish(server^)
    lane.shutdown()
    assert_equal(len(served), 2)
    assert_equal(served[0].sni, "localhost")
    assert_true(served[0].handshake_done)
    assert_equal(served[1].sni, "judged.invalid")
    assert_false(served[1].handshake_done)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

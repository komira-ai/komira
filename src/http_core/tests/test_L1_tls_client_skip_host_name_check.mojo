"""L1 client: `TlsConnection.skip_host_name_check` drops the host-name
check and keeps the chain check.

A loopback TCP connection on a kernel-chosen port (port 0) carries a TLS 1.3
handshake between an in-process server holding the test leaf certificate
(issued by the test root, naming `localhost` and 127.0.0.1) and a client
that trusts the test root only. The client asks for a host the certificate
does not name.

What each test holds:

  1. Without the call, the client refuses the certificate: the chain is
     trusted, the name is not the host's.
  2. With the call, the same handshake finishes on both sides.
  3. With the call and a trust store that does not hold the test root, the
     client still refuses the certificate: the chain is checked.
"""

from std.pathlib import Path
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream

from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

comptime BRT = BlockingRuntime[NoopSink]
comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"
# A host the test leaf certificate does not name.
comptime _OTHER_HOST = "db.elsewhere.test"


def _tcp_pair() raises -> Tuple[Int32, Int32]:
    """A connected loopback TCP pair on a kernel-chosen port (port 0):
    (accepted end, connecting end). The caller owns and closes both fds."""
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](
        reactor, listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    var pair = (server.release_fd(), client.release_fd())
    _ = rt^
    return pair


def _server_config() raises -> TlsConfig:
    var c = TlsConfig()
    c.load_cert(
        Path(_FIXTURES + "leaf_cert.pem").read_text(),
        Path(_FIXTURES + "leaf_key.pem").read_text(),
    )
    return c^


def _client_config(trust_root: Bool) raises -> TlsConfig:
    """Verification on, the trust store emptied, then the test root added
    when `trust_root`."""
    var c = TlsConfig()
    c.set_cipher_preferences(String("default_tls13"))
    c.wipe_trust()
    if trust_root:
        c.add_trust_pem(Path(_FIXTURES + "root_ca.pem").read_text())
    return c^


def _handshake(skip_name: Bool, trust_root: Bool) raises -> UInt8:
    """Run the handshake to its end and return the client's last outcome:
    DONE when both sides finished, ERROR when the client refused."""
    tls_init()
    var fds = _tcp_pair()
    var server_config = _server_config()
    var client_config = _client_config(trust_root)
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var client = TlsConnection.new_client(client_config)
    client.bind_fd(fds[1])
    client.set_server_name(String(_OTHER_HOST))
    if skip_name:
        client.skip_host_name_check()
    var result = UInt8(255)  # neither: the rounds ran out
    var sv_done = False
    var cl_done = False
    for _ in range(256):
        var sv_wait = Int32(-1)
        var cl_wait = Int32(-1)
        if not sv_done:
            var o = server.handshake()
            sv_done = o == TLS_OUTCOME_DONE or o == TLS_OUTCOME_ERROR
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                sv_wait = server.fd()
        if not cl_done:
            var o = client.handshake()
            if o == TLS_OUTCOME_ERROR:
                result = o
                break
            cl_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                cl_wait = client.fd()
        if sv_done and cl_done:
            result = TLS_OUTCOME_DONE
            break
        if (sv_done or sv_wait >= 0) and (cl_done or cl_wait >= 0):
            _ = wait_readable(sv_wait, cl_wait, -1)
    _ = client^
    _ = server^
    _ = client_config^
    _ = server_config^
    close_fd(fds[0])
    close_fd(fds[1])
    assert_true(result != UInt8(255), "the handshake did not end in 256 rounds")
    return result


def test_a_name_the_certificate_lacks_is_refused() raises:
    assert_equal(
        Int(_handshake(skip_name=False, trust_root=True)),
        Int(TLS_OUTCOME_ERROR),
        "a trusted chain naming another host is refused",
    )


def test_skipping_the_name_check_accepts_the_trusted_chain() raises:
    assert_equal(
        Int(_handshake(skip_name=True, trust_root=True)),
        Int(TLS_OUTCOME_DONE),
        "the trusted chain is accepted whatever host it names",
    )


def test_skipping_the_name_check_still_checks_the_chain() raises:
    assert_equal(
        Int(_handshake(skip_name=True, trust_root=False)),
        Int(TLS_OUTCOME_ERROR),
        "a chain the trust store does not hold is refused",
    )


def main() raises:
    test_a_name_the_certificate_lacks_is_refused()
    test_skipping_the_name_check_accepts_the_trusted_chain()
    test_skipping_the_name_check_still_checks_the_chain()
    print("test_L1_tls_client_skip_host_name_check: 3 passed")

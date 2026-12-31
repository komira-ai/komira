"""L1 the certificate chain a server presented, read by its client
(`server_cert_chain` and `UnverifiedChainProbe`).

Each test makes its own certificates: a CA (self-signed, P-256) and a leaf
the CA issues for `localhost`. A server-mode `TlsConnection` serves the leaf
and the CA, or the leaf alone, over a non-blocking socketpair to a client.

  - An `UnverifiedChainProbe`, which trusts nothing, reads exactly the leaf
    and the CA, in that order and byte for byte, over TLS 1.2 and over
    TLS 1.3; from a server that sends the leaf alone it reads the leaf
    alone.
  - Read before the handshake has returned DONE, the chain is refused with
    `SERVER_CERT_CHAIN_BEFORE_HANDSHAKE`, by the probe and by a client
    `TlsConnection`.
  - A CA pinned by hash: the SHA-256 of the last certificate the probe read
    is the CA's; a client that then trusts that CA alone verifies the
    server, and the chain it reads is the same two certificates.
  - A verifying client reads the chain as the server sent it, not the one it
    built: from a server that sends the leaf alone, one certificate, though
    the client's chain runs on to the CA it trusts.
  - A verifying client whose handshake failed (it trusts another CA) is
    refused with `SERVER_CERT_CHAIN_BEFORE_HANDSHAKE`: a chain that did not
    verify is never handed out by a connection that verifies.
  - A server-mode connection is refused with `SERVER_CERT_CHAIN_SERVER_MODE`.
  - A server that sends eight certificates: the probe reads the first seven,
    in order (s2n reads at most seven).
  - A handshake that resumed a session (no certificate is sent) gives an
    empty chain.
"""

from std.ffi import external_call

from crypto import sha256
from crypto.cert import (
    CertificateTemplate,
    KeyUsage,
    P256PrivateKey,
    certificate_self_sign,
    certificate_sign,
)
from encoding import pem_encode
from http_core.tls import (
    SERVER_CERT_CHAIN_BEFORE_HANDSHAKE,
    SERVER_CERT_CHAIN_SERVER_MODE,
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TLS_VERSION_TLS12,
    TLS_VERSION_TLS13,
    TlsConfig,
    TlsConnection,
    UnverifiedChainProbe,
    server_cert_chain,
)
from std.testing import assert_equal, assert_true


comptime _AF_UNIX: Int32 = 1
comptime _SOCK_STREAM: Int32 = 1
# 2026-12-01 and 2046-12-01, 00:00:00 UTC.
comptime _NOT_BEFORE: Int64 = 1796083200
comptime _NOT_AFTER: Int64 = 2427235200


# -----------------------------------------------------------------------------
# Certificates
# -----------------------------------------------------------------------------


struct _Pki(Movable):
    """A CA and a leaf it issued for `localhost`, as DER, and the leaf's key
    as PEM (PKCS#8)."""

    var ca_der: List[UInt8]
    var leaf_der: List[UInt8]
    var leaf_key_pem: String

    def __init__(out self, ca_name: String) raises:
        var ca_key = P256PrivateKey.generate()
        var ca_template = CertificateTemplate(1, _NOT_BEFORE, _NOT_AFTER, ca_name)
        ca_template.is_ca = True
        ca_template.path_len = Optional[Int](0)
        ca_template.key_usage = KeyUsage(False, True, True)
        self.ca_der = certificate_self_sign(ca_template, ca_key)
        var leaf_key = P256PrivateKey.generate()
        var leaf_template = CertificateTemplate(2, _NOT_BEFORE, _NOT_AFTER, "localhost")
        leaf_template.dns_names = ["localhost"]
        leaf_template.key_usage = KeyUsage(True, False, False)
        leaf_template.server_auth = True
        self.leaf_der = certificate_sign(
            leaf_template, Span(leaf_key.public_key_der()), ca_key, Span(self.ca_der)
        )
        self.leaf_key_pem = leaf_key.pkcs8_pem()

    def ca_pem(self) raises -> String:
        return pem_encode("CERTIFICATE", Span(self.ca_der))

    def leaf_pem(self) raises -> String:
        return pem_encode("CERTIFICATE", Span(self.leaf_der))


def _self_signed(serial: UInt64, name: String) raises -> List[UInt8]:
    """A self-signed CA certificate (DER) for `name`, on a key of its own."""
    var key = P256PrivateKey.generate()
    var template = CertificateTemplate(serial, _NOT_BEFORE, _NOT_AFTER, name)
    template.is_ca = True
    template.key_usage = KeyUsage(False, True, True)
    return certificate_self_sign(template, key)


def _server_config(chain_pem: String, key_pem: String, policy: String) raises -> TlsConfig:
    """A server config that serves the PEM chain `chain_pem` (leaf first)
    under the s2n security policy `policy`."""
    var config = TlsConfig()
    config.load_cert(chain_pem, key_pem)
    config.set_cipher_preferences(policy)
    return config^


def _verifying_client(trusted_ca_pem: String) raises -> TlsConfig:
    """A client config that trusts the CA `trusted_ca_pem` and nothing else."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(trusted_ca_pem)
    return config^


# -----------------------------------------------------------------------------
# Transport and handshake drivers
# -----------------------------------------------------------------------------


def _socketpair() raises -> Tuple[Int32, Int32]:
    """A connected AF_UNIX pair, both ends non-blocking."""
    var sv = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: the pointer's origin is `sv`, which outlives the synchronous
    # socketpair call (it is read below); the call writes two Int32 into it
    # and keeps no pointer.
    var rc = external_call["socketpair", Int32](
        _AF_UNIX, _SOCK_STREAM, Int32(0), sv.unsafe_ptr()
    )
    if rc != Int32(0):
        raise Error("socketpair() returned " + String(Int(rc)))
    for i in range(2):
        if external_call["komira_fcntl_set_nonblock", Int32](sv[i]) < 0:
            raise Error("komira_fcntl_set_nonblock failed")
    return (sv[0], sv[1])


def _close_fd(fd: Int32):
    if fd < 0:
        return
    var _rc = external_call["close", Int32](fd)


def _outcome_str(o: UInt8) -> StaticString:
    """The name of a `TLS_OUTCOME_*` ordinal (`-> StaticString`, as in the
    other TLS tests, so the literals stay literal)."""
    if o == TLS_OUTCOME_DONE:
        return "DONE"
    if o == TLS_OUTCOME_BLOCKED_ON_READ:
        return "BLOCKED_ON_READ"
    if o == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return "BLOCKED_ON_WRITE"
    if o == TLS_OUTCOME_ERROR:
        return "ERROR"
    return "UNKNOWN"


def _drive(mut server: TlsConnection, mut client: TlsConnection) raises -> String:
    """Alternate handshake steps until both ends are DONE or one is ERROR;
    names the two outcomes. A handshake takes a handful of steps; 64 without
    an end is a failure of the test."""
    var s = UInt8(255)
    var c = UInt8(255)
    for _ in range(64):
        if s != TLS_OUTCOME_DONE:
            s = server.handshake()
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = client.handshake()
        if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (
            s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE
        ):
            return "server " + String(_outcome_str(s)) + ", client " + String(_outcome_str(c))
    raise Error("handshake did not end in 64 steps")


def _drive_probe(mut server: TlsConnection, mut probe: UnverifiedChainProbe) raises -> String:
    """`_drive` with an `UnverifiedChainProbe` as the client."""
    var s = UInt8(255)
    var c = UInt8(255)
    for _ in range(64):
        if s != TLS_OUTCOME_DONE:
            s = server.handshake()
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = probe.handshake()
        if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (
            s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE
        ):
            return "server " + String(_outcome_str(s)) + ", client " + String(_outcome_str(c))
    raise Error("handshake did not end in 64 steps")


@fieldwise_init
struct _ProbeResult(Movable):
    var outcomes: String
    var chain: List[List[UInt8]]
    var tls_version: Int


def _probe(server_config: TlsConfig) raises -> _ProbeResult:
    """One probe handshake against a server on `server_config`; the chain is
    read straight after the handshake, with nothing sent. `tls_version` is
    the one the server negotiated."""
    var fds = _socketpair()
    var result = _ProbeResult(String("not run"), List[List[UInt8]](), 0)
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var probe = UnverifiedChainProbe()
        probe.bind_fd(fds[1])
        probe.set_server_name("localhost")
        result.outcomes = _drive_probe(server, probe)
        result.chain = probe.server_cert_chain()
        result.tls_version = server.negotiated_tls_version()
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])
    return result^


def _error_of(conn: TlsConnection) -> String:
    try:
        _ = server_cert_chain(conn)
    except e:
        return String(e)
    return String("no error")


def _error_of_probe(probe: UnverifiedChainProbe) -> String:
    try:
        _ = probe.server_cert_chain()
    except e:
        return String(e)
    return String("no error")


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(what + ": byte " + String(i) + " differs")


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------


def test_probe_reads_leaf_then_ca_over_tls12() raises:
    var pki = _Pki("Probe Test CA")
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default"
    )
    var r = _probe(server_config)
    assert_equal(r.outcomes, "server DONE, client DONE")
    assert_equal(r.tls_version, TLS_VERSION_TLS12)
    assert_equal(len(r.chain), 2)
    _assert_bytes(r.chain[0], pki.leaf_der, "leaf")
    _assert_bytes(r.chain[1], pki.ca_der, "CA")


def test_probe_reads_leaf_then_ca_over_tls13() raises:
    var pki = _Pki("Probe Test CA")
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default_tls13"
    )
    var r = _probe(server_config)
    assert_equal(r.outcomes, "server DONE, client DONE")
    assert_equal(r.tls_version, TLS_VERSION_TLS13)
    assert_equal(len(r.chain), 2)
    _assert_bytes(r.chain[0], pki.leaf_der, "leaf")
    _assert_bytes(r.chain[1], pki.ca_der, "CA")


def test_probe_reads_a_lone_leaf() raises:
    var pki = _Pki("Probe Test CA")
    var server_config = _server_config(pki.leaf_pem(), pki.leaf_key_pem, "default_tls13")
    var r = _probe(server_config)
    assert_equal(r.outcomes, "server DONE, client DONE")
    assert_equal(len(r.chain), 1)
    _assert_bytes(r.chain[0], pki.leaf_der, "leaf")


def test_probe_before_handshake_is_refused() raises:
    var probe = UnverifiedChainProbe()
    assert_equal(_error_of_probe(probe), String(SERVER_CERT_CHAIN_BEFORE_HANDSHAKE))
    # Bound, with the handshake started but not done: still refused.
    var fds = _socketpair()
    try:
        probe.bind_fd(fds[1])
        assert_equal(_outcome_str(probe.handshake()), "BLOCKED_ON_READ")
        assert_equal(_error_of_probe(probe), String(SERVER_CERT_CHAIN_BEFORE_HANDSHAKE))
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_client_connection_before_handshake_is_refused() raises:
    var pki = _Pki("Probe Test CA")
    var config = _verifying_client(pki.ca_pem())
    var conn = TlsConnection.new_client(config)
    assert_equal(_error_of(conn), String(SERVER_CERT_CHAIN_BEFORE_HANDSHAKE))


def test_pinned_ca_then_verified_connection() raises:
    var pki = _Pki("Pinned CA")
    var pin = sha256(Span(pki.ca_der))
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default_tls13"
    )
    # 1. The probe: read the chain, keep its last certificate when its
    #    SHA-256 is the pin.
    var r = _probe(server_config)
    assert_equal(r.outcomes, "server DONE, client DONE")
    var ca = r.chain[len(r.chain) - 1].copy()
    var got = sha256(Span(ca))
    for i in range(32):
        assert_equal(got[i], pin[i])
    # 2. A connection that trusts that CA alone, verifies the server and its
    #    name, and reads the same two certificates.
    var client_config = _verifying_client(pem_encode("CERTIFICATE", Span(ca)))
    var fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        assert_equal(_drive(server, client), "server DONE, client DONE")
        var chain = server_cert_chain(client)
        assert_equal(len(chain), 2)
        _assert_bytes(chain[0], pki.leaf_der, "leaf")
        _assert_bytes(chain[1], pki.ca_der, "CA")
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_verified_connection_reads_the_chain_as_sent() raises:
    var pki = _Pki("Sent Chain CA")
    var server_config = _server_config(pki.leaf_pem(), pki.leaf_key_pem, "default_tls13")
    var client_config = _verifying_client(pki.ca_pem())
    var fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        assert_equal(_drive(server, client), "server DONE, client DONE")
        var chain = server_cert_chain(client)
        assert_equal(len(chain), 1)
        _assert_bytes(chain[0], pki.leaf_der, "leaf")
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_failed_verification_is_refused() raises:
    var pki = _Pki("Served CA")
    var other = _Pki("Other CA")
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default_tls13"
    )
    var client_config = _verifying_client(other.ca_pem())
    var fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        var outcomes = _drive(server, client)
        assert_true(outcomes.endswith("client ERROR"), outcomes)
        assert_equal(_error_of(client), String(SERVER_CERT_CHAIN_BEFORE_HANDSHAKE))
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_server_mode_connection_is_refused() raises:
    var pki = _Pki("Probe Test CA")
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default_tls13"
    )
    var fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var probe = UnverifiedChainProbe()
        probe.bind_fd(fds[1])
        probe.set_server_name("localhost")
        assert_equal(_drive_probe(server, probe), "server DONE, client DONE")
        assert_equal(_error_of(server), String(SERVER_CERT_CHAIN_SERVER_MODE))
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_probe_reads_at_most_seven_certificates() raises:
    var pki = _Pki("Probe Test CA")
    var extra = List[List[UInt8]]()
    var chain_pem = pki.leaf_pem()
    for i in range(7):
        var der = _self_signed(UInt64(10 + i), "Extra CA " + String(i))
        chain_pem += pem_encode("CERTIFICATE", Span(der))
        extra.append(der^)
    var server_config = _server_config(chain_pem, pki.leaf_key_pem, "default_tls13")
    var r = _probe(server_config)
    assert_equal(r.outcomes, "server DONE, client DONE")
    assert_equal(len(r.chain), 7)
    _assert_bytes(r.chain[0], pki.leaf_der, "leaf")
    for i in range(6):
        _assert_bytes(r.chain[i + 1], extra[i], "certificate " + String(i + 1))


def test_resumed_handshake_gives_an_empty_chain() raises:
    var pki = _Pki("Resumption CA")
    # TLS 1.2 ("default"): the ticket is the client's once the handshake is
    # DONE, with no post-handshake message to read.
    var server_config = _server_config(
        pki.leaf_pem() + pki.ca_pem(), pki.leaf_key_pem, "default"
    )
    server_config.enable_session_tickets()
    var client_config = _verifying_client(pki.ca_pem())
    client_config.enable_session_tickets()
    var session = List[UInt8]()
    var fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        assert_equal(_drive(server, client), "server DONE, client DONE")
        assert_equal(len(server_cert_chain(client)), 2)
        var ticket = client.get_session()
        assert_true(Bool(ticket), "no session after a full TLS 1.2 handshake")
        session = ticket.take()
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])
    fds = _socketpair()
    try:
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        client.set_session(Span(session))
        assert_equal(_drive(server, client), "server DONE, client DONE")
        assert_true(client.is_session_resumed(), "the second handshake did not resume")
        assert_equal(len(server_cert_chain(client)), 0)
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def main() raises:
    test_probe_reads_leaf_then_ca_over_tls12()
    test_probe_reads_leaf_then_ca_over_tls13()
    test_probe_reads_a_lone_leaf()
    test_probe_before_handshake_is_refused()
    test_client_connection_before_handshake_is_refused()
    test_pinned_ca_then_verified_connection()
    test_verified_connection_reads_the_chain_as_sent()
    test_failed_verification_is_refused()
    test_server_mode_connection_is_refused()
    test_probe_reads_at_most_seven_certificates()
    test_resumed_handshake_gives_an_empty_chain()

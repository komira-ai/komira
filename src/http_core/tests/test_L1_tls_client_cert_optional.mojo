"""L1 server TLS with an optional client certificate (`ServerTls` with a
client CA file, and `client_cert_chain`).

Each test drives a full handshake over a non-blocking socketpair: one end is a
server-mode connection from `ServerTls.connection()`, the other a client-mode
`TlsConnection` that trusts only the test root and sends SNI `localhost`.

  - A client that presents no certificate completes the handshake, and the
    server reads an empty client chain.
  - A client certificate issued by the CA file's CA completes the handshake
    although its DNS name (`host-a.example`) is not the SNI the client sent:
    the server checks the chain, not a host name. The chain the server reads is
    that certificate, leaf first, as DER the X.509 parser reads back.
  - A client certificate issued by a CA the file does not hold fails the
    server's handshake.
  - Without a CA file the server asks for no certificate, so a client that has
    one completes the handshake and the server reads an empty chain.
  - A CA file that holds no certificate, or does not exist, is refused when the
    `ServerTls` is built.
  - The wire form of a client chain (3-byte length, then DER, repeated) splits
    in order, and a truncated one is refused.
"""

from std.ffi import external_call
from std.pathlib import Path

from crypto.cert.x509 import x509_parse_certificate, x509_subject_alt_names
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    ServerTls,
    TlsConfig,
    TlsConnection,
    client_cert_chain,
    tls_init,
)
from http_core.tls.server_tls import _split_cert_list
from std.testing import assert_equal, assert_true


comptime _AF_UNIX: Int32 = 1
comptime _SOCK_STREAM: Int32 = 1
comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"


def _read(name: String) raises -> String:
    return Path(_FIXTURES + name).read_text()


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


def _drive(
    mut server: TlsConnection, mut client: TlsConnection
) raises -> Tuple[UInt8, UInt8]:
    """Alternate handshake steps until both ends are DONE or one is ERROR;
    returns (server outcome, client outcome). A handshake takes a handful of
    steps; 64 without an end is a failure of the test."""
    var server_outcome: UInt8 = UInt8(255)
    var client_outcome: UInt8 = UInt8(255)
    var server_done = False
    var client_done = False
    for _ in range(64):
        if not server_done:
            server_outcome = server.handshake()
            if server_outcome == TLS_OUTCOME_ERROR:
                return (server_outcome, client_outcome)
            server_done = server_outcome == TLS_OUTCOME_DONE
        if not client_done:
            client_outcome = client.handshake()
            if client_outcome == TLS_OUTCOME_ERROR:
                return (server_outcome, client_outcome)
            client_done = client_outcome == TLS_OUTCOME_DONE
        if server_done and client_done:
            return (server_outcome, client_outcome)
    raise Error(
        "handshake did not end in 64 steps (server="
        + _outcome_str(server_outcome) + ", client="
        + _outcome_str(client_outcome) + ")"
    )


def _server(client_ca_file: Optional[String]) raises -> ServerTls:
    var alpn: List[String] = ["http/1.1"]
    return ServerTls(
        _read("leaf_cert.pem"), _read("leaf_key.pem"), alpn, client_ca_file
    )


def _client_config(cert: String, key: String) raises -> TlsConfig:
    """A client that trusts only the test root; with `cert` and `key` (when not
    empty) as the certificate it presents."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(_read("root_ca.pem"))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(_read(cert), _read(key))
    return config^


def _handshake(
    server_tls: ServerTls, client_config: TlsConfig
) raises -> Tuple[UInt8, UInt8, List[List[UInt8]]]:
    """One handshake; returns the two outcomes and the client chain the server
    read after it (empty unless the server end is DONE)."""
    var fds = _socketpair()
    var chain = List[List[UInt8]]()
    var outcomes = (UInt8(255), UInt8(255))
    try:
        var server = server_tls.connection()
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        outcomes = _drive(server, client)
        if outcomes[0] == TLS_OUTCOME_DONE:
            chain = client_cert_chain(server)
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])
    return (outcomes[0], outcomes[1], chain^)


def _error_of_server(client_ca_file: String) -> String:
    try:
        _ = _server(Optional[String](client_ca_file))
    except e:
        return String(e)
    return String("no error")


def test_no_client_certificate_passes() raises:
    var server_tls = _server(Optional[String](_FIXTURES + "root_ca.pem"))
    var result = _handshake(server_tls, _client_config("", ""))
    assert_equal(_outcome_str(result[0]), "DONE")
    assert_equal(_outcome_str(result[1]), "DONE")
    assert_equal(len(result[2]), 0)


def test_trusted_client_certificate_passes_and_is_read() raises:
    var server_tls = _server(Optional[String](_FIXTURES + "root_ca.pem"))
    var result = _handshake(
        server_tls, _client_config("client_cert.pem", "client_key.pem")
    )
    assert_equal(_outcome_str(result[0]), "DONE")
    assert_equal(_outcome_str(result[1]), "DONE")
    var chain = result[2].copy()
    assert_equal(len(chain), 1)
    var leaf = x509_parse_certificate(Span(chain[0]))
    var names = x509_subject_alt_names(leaf).value().copy()
    assert_equal(len(names.dns_names), 1)
    assert_equal(names.dns_names[0], "host-a.example")


def test_client_certificate_of_unknown_ca_fails() raises:
    var server_tls = _server(Optional[String](_FIXTURES + "root_ca.pem"))
    var result = _handshake(
        server_tls,
        _client_config("other_client_cert.pem", "other_client_key.pem"),
    )
    assert_equal(_outcome_str(result[0]), "ERROR")


def test_without_ca_file_no_certificate_is_asked_for() raises:
    var server_tls = _server(Optional[String]())
    var result = _handshake(
        server_tls, _client_config("client_cert.pem", "client_key.pem")
    )
    assert_equal(_outcome_str(result[0]), "DONE")
    assert_equal(_outcome_str(result[1]), "DONE")
    assert_equal(len(result[2]), 0)


def test_ca_file_without_certificate_is_refused() raises:
    var message = _error_of_server(_FIXTURES + "leaf_key.pem")
    assert_true(
        message.startswith("ServerTls: the client CA file holds no certificate s2n accepts: "),
        message,
    )


def test_missing_ca_file_is_refused() raises:
    var message = _error_of_server(_FIXTURES + "no_such_ca.pem")
    assert_true(
        message.startswith("ServerTls: the client CA file cannot be read: "),
        message,
    )


def test_wire_chain_splits_in_order() raises:
    var wire: List[UInt8] = [0, 0, 2, 0xAA, 0xBB, 0, 0, 1, 0xCC]
    var certs = _split_cert_list(Span(wire))
    assert_equal(len(certs), 2)
    assert_equal(len(certs[0]), 2)
    assert_equal(certs[0][0], UInt8(0xAA))
    assert_equal(certs[0][1], UInt8(0xBB))
    assert_equal(len(certs[1]), 1)
    assert_equal(certs[1][0], UInt8(0xCC))
    var empty = List[UInt8]()
    assert_equal(len(_split_cert_list(Span(empty))), 0)


def test_truncated_wire_chain_is_refused() raises:
    var short_length: List[UInt8] = [0, 0]
    var short_cert: List[UInt8] = [0, 0, 3, 0xAA, 0xBB]
    var empty_cert: List[UInt8] = [0, 0, 0]
    var cases = List[List[UInt8]]()
    cases.append(short_length^)
    cases.append(short_cert^)
    cases.append(empty_cert^)
    for i in range(len(cases)):
        var message = String("no error")
        try:
            _ = _split_cert_list(Span(cases[i]))
        except e:
            message = String(e)
        assert_equal(message, "client_cert_chain: the certificate list s2n returned is malformed")


def main() raises:
    tls_init()
    test_no_client_certificate_passes()
    test_trusted_client_certificate_passes_and_is_read()
    test_client_certificate_of_unknown_ca_fails()
    test_without_ca_file_no_certificate_is_asked_for()
    test_ca_file_without_certificate_is_refused()
    test_missing_ca_file_is_refused()
    test_wire_chain_splits_in_order()
    test_truncated_wire_chain_is_refused()

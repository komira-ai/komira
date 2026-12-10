"""L1 `ServerTls.swap`: a new certificate and key for the next handshakes,
without a restart.

The server starts with the test root's leaf (`leaf_cert.pem`); the swap puts in
the leaf another CA issued (`other_leaf_cert.pem`, CA `other_ca.pem`). Clients
trust exactly one of the two CAs, so which certificate a handshake was served
shows in whether it completes.

  - After a swap the next handshake is served the new certificate: a client
    that trusts only the old CA fails, one that trusts only the new CA
    completes.
  - A connection opened before the swap keeps working after it: it still
    sends and receives over what it negotiated.
  - A connection made before the swap whose handshake runs after it is served
    the old certificate: it is bound to the config it was made with.
  - A swap whose key is not the certificate's is refused, and the server keeps
    serving the old certificate.
  - A swap keeps the client CA file: after it, a client certificate of an
    unknown CA still fails the handshake and one of the file's CA passes.
"""

from std.ffi import external_call
from std.pathlib import Path

from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    ServerTls,
    TlsConfig,
    TlsConnection,
    tls_init,
)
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


def _client_config(ca: String, cert: String, key: String) raises -> TlsConfig:
    """A client that trusts only the CA in the fixture `ca`; with `cert` and
    `key` (when not empty) as the certificate it presents."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(_read(ca))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(_read(cert), _read(key))
    return config^


def _server(client_ca_file: Optional[String]) raises -> ServerTls:
    var alpn: List[String] = ["http/1.1"]
    return ServerTls(
        _read("leaf_cert.pem"), _read("leaf_key.pem"), alpn, client_ca_file
    )


def _handshake(
    server_tls: ServerTls, client_config: TlsConfig
) raises -> Tuple[UInt8, UInt8]:
    """One handshake from a fresh connection of `server_tls`."""
    var fds = _socketpair()
    var outcomes = (UInt8(255), UInt8(255))
    try:
        var server = server_tls.connection()
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        outcomes = _drive(server, client)
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])
    return outcomes


def _swap_error(mut server_tls: ServerTls, cert: String, key: String) -> String:
    try:
        server_tls.swap(_read(cert), _read(key))
    except e:
        return String(e)
    return String("no error")


def test_swapped_certificate_serves_next_handshake() raises:
    var server_tls = _server(Optional[String]())
    var old_ca = _client_config("root_ca.pem", "", "")
    var new_ca = _client_config("other_ca.pem", "", "")
    var before = _handshake(server_tls, old_ca)
    assert_equal(_outcome_str(before[0]), "DONE")
    assert_equal(_outcome_str(before[1]), "DONE")
    var before_new = _handshake(server_tls, new_ca)
    assert_equal(_outcome_str(before_new[1]), "ERROR")

    server_tls.swap(_read("other_leaf_cert.pem"), _read("other_leaf_key.pem"))

    var after_old = _handshake(server_tls, old_ca)
    assert_equal(_outcome_str(after_old[1]), "ERROR")
    var after_new = _handshake(server_tls, new_ca)
    assert_equal(_outcome_str(after_new[0]), "DONE")
    assert_equal(_outcome_str(after_new[1]), "DONE")


def _send_all(mut conn: TlsConnection, text: String) raises:
    var bytes = text.as_bytes()
    var sent = 0
    for _ in range(64):
        if sent == len(bytes):
            return
        var result = conn.send(bytes[sent:])
        if result[0] == TLS_OUTCOME_ERROR:
            raise Error("send failed")
        if result[1] > 0:
            sent += result[1]
    raise Error("send did not finish in 64 steps")


def _recv_text(mut conn: TlsConnection, want: Int) raises -> String:
    var got = List[UInt8]()
    for _ in range(64):
        if len(got) >= want:
            break
        var buf = List[UInt8](capacity=want)
        var result = conn.recv(buf, want - len(got))
        if result[0] == TLS_OUTCOME_ERROR:
            raise Error("recv failed")
        for i in range(result[1]):
            got.append(buf[i])
    return String(unsafe_from_utf8=Span(got))


def test_open_connection_keeps_working_after_swap() raises:
    var server_tls = _server(Optional[String]())
    var client_config = _client_config("root_ca.pem", "", "")
    var fds = _socketpair()
    try:
        var server = server_tls.connection()
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        var outcomes = _drive(server, client)
        assert_equal(_outcome_str(outcomes[0]), "DONE")
        assert_equal(_outcome_str(outcomes[1]), "DONE")

        server_tls.swap(_read("other_leaf_cert.pem"), _read("other_leaf_key.pem"))

        _send_all(client, "ping")
        assert_equal(_recv_text(server, 4), "ping")
        _send_all(server, "pong")
        assert_equal(_recv_text(client, 4), "pong")
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])


def test_connection_made_before_swap_is_served_the_old_certificate() raises:
    var server_tls = _server(Optional[String]())
    var old_ca = _client_config("root_ca.pem", "", "")
    var fds = _socketpair()
    var outcomes = (UInt8(255), UInt8(255))
    try:
        var server = server_tls.connection()
        server_tls.swap(_read("other_leaf_cert.pem"), _read("other_leaf_key.pem"))
        server.bind_fd(fds[0])
        var client = TlsConnection.new_client(old_ca)
        client.bind_fd(fds[1])
        client.set_server_name("localhost")
        outcomes = _drive(server, client)
    finally:
        _close_fd(fds[0])
        _close_fd(fds[1])
    assert_equal(_outcome_str(outcomes[0]), "DONE")
    assert_equal(_outcome_str(outcomes[1]), "DONE")


def test_swap_with_a_key_not_of_the_certificate_is_refused() raises:
    var server_tls = _server(Optional[String]())
    var message = _swap_error(server_tls, "other_leaf_cert.pem", "leaf_key.pem")
    assert_true(
        message.startswith("TlsConfig.load_cert: "),
        message,
    )
    var after = _handshake(server_tls, _client_config("root_ca.pem", "", ""))
    assert_equal(_outcome_str(after[0]), "DONE")
    assert_equal(_outcome_str(after[1]), "DONE")


def test_swap_keeps_the_client_ca_file() raises:
    var server_tls = _server(Optional[String](_FIXTURES + "root_ca.pem"))
    server_tls.swap(_read("other_leaf_cert.pem"), _read("other_leaf_key.pem"))
    var unknown = _handshake(
        server_tls,
        _client_config("other_ca.pem", "other_client_cert.pem", "other_client_key.pem"),
    )
    assert_equal(_outcome_str(unknown[0]), "ERROR")
    var known = _handshake(
        server_tls,
        _client_config("other_ca.pem", "client_cert.pem", "client_key.pem"),
    )
    assert_equal(_outcome_str(known[0]), "DONE")
    assert_equal(_outcome_str(known[1]), "DONE")


def main() raises:
    tls_init()
    test_swapped_certificate_serves_next_handshake()
    test_open_connection_keeps_working_after_swap()
    test_connection_made_before_swap_is_served_the_old_certificate()
    test_swap_with_a_key_not_of_the_certificate_is_refused()
    test_swap_keeps_the_client_ca_file()

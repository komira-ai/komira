# http_core

The part of the HTTP stack that a client and a server share, used by
`http_client` and `http_server` (which do not depend on each
other). The package root exports nothing; import the submodules:

- `http_core.codec`: HTTP/1.1 as pure functions over byte spans.
  `parse_request_head` parses a request line and header block under
  `ParseLimits` and reports need-more or a typed error with the status to
  answer (400, 413, 414, 417, 431, 501 or 505); `ChunkedDecoder` / `decode_block`
  decode a chunked body incrementally; `HttpRequest`, `HttpResponse` and
  `serialize_response` build the wire form.
- `http_core.codec.h2`: HTTP/2 frames, HPACK (`HpackEncoder`,
  `HpackDecoder`, RFC 7541), stream and connection state, flow control, the
  connection preface and ALPN.
- `http_core.tls`: TLS over s2n-tls (`TlsConfig`, `TlsConnection`,
  `TlsStream`), with certificate verification, SNI, ALPN and session
  resumption. `ServerTls` is a server's TLS: it can ask clients for a
  certificate they need not give, checked against the certificates of a CA
  file, and `swap` serves a new certificate and key from the next connection
  on while open connections keep theirs; `client_cert_chain` is the chain a
  client presented. `server_cert_chain` is the chain a server presented, as
  it sent it, and `UnverifiedChainProbe` a client handshake that verifies
  nothing and sends no application data, run only to read that chain.
- `http_core.transport`: the `IoStream` and `Connector` traits, plain
  TCP on `async_rt`'s reactor, a scripted in-memory stream for tests,
  stream parking, gRPC trailer (with optional `grpc-status-details-bin`)
  and `grpc-timeout` handling, and `GrpcMetadata`, the request header
  fields a gRPC handler is given.

It is not a client or a server: connection pools, routing, redirects and
retries are in the packages above it.

## Examples

Parse an HTTP/1.1 request head; header names come back lowercase and the
body starts at `headers_end_off`:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from http_core.codec import HTTP_METHOD_POST, PARSE_ERR_METHOD_LOWERCASE
from http_core.codec import ParseLimits, parse_request_head


def main() raises:
    def wire(text: String) -> List[UInt8]:
        var bytes = text.as_bytes()
        var out = List[UInt8]()
        for i in range(len(bytes)):
            out.append(bytes[i])
        return out^

    var request = wire("POST /orders?id=7 HTTP/1.1\r\nHost: example.com\r\nContent-Length: 2\r\n\r\n{}")
    var head = parse_request_head(Span(request), ParseLimits.defaults())
    assert_true(head.err.is_ok())
    assert_equal(Int(head.request.method.code), Int(HTTP_METHOD_POST))
    assert_equal(head.request.path, "/orders")
    assert_equal(head.request.query_string, "id=7")
    assert_equal(head.request.headers["host"], "example.com")
    assert_equal(head.content_length, 2)
    assert_equal(len(request) - head.headers_end_off, 2)  # the body
    assert_false(head.connection_close)

    var partial = wire("GET / HTTP/1.1\r\nHost: exa")
    assert_true(parse_request_head(Span(partial), ParseLimits.defaults()).err.is_need_more())

    var bad = wire("get / HTTP/1.1\r\n\r\n")
    var refused = parse_request_head(Span(bad), ParseLimits.defaults())
    assert_equal(Int(refused.err.kind), Int(PARSE_ERR_METHOD_LOWERCASE))
    assert_equal(Int(refused.err.status), 501)
```

A chunked body, decoded:

```mojo module
from std.testing import assert_equal
from http_core.codec import CHUNKED_RES_DONE, ChunkedDecoder, ParseLimits, decode_block


def main() raises:
    var text = "5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".as_bytes()
    var chunked = List[UInt8]()
    for i in range(len(text)):
        chunked.append(text[i])
    var decoder = ChunkedDecoder.init()
    var body = List[UInt8]()
    var result = decode_block(decoder, Span(chunked), ParseLimits.defaults(), body)
    assert_equal(Int(result.outcome), Int(CHUNKED_RES_DONE))
    assert_equal(len(body), 11)  # "hello world"
    assert_equal(body[5], UInt8(ord(" ")))
```

HPACK: a header block encoded and decoded again, and the one-byte static
table entry for `:method: GET`:

```mojo module
from std.testing import assert_equal
from http_core.codec.h2 import HpackDecoder, HpackEncoder, HpackHeader


def main() raises:
    var encoder = HpackEncoder(max_table_size=4096)
    var decoder = HpackDecoder(max_table_size=4096)
    var headers = List[HpackHeader]()
    headers.append(HpackHeader(":method", "POST"))
    headers.append(HpackHeader(":path", "/api"))
    headers.append(HpackHeader("content-type", "application/json"))
    var block = encoder.encode_block(headers^)
    var decoded = decoder.decode_block(Span(block))
    assert_equal(len(decoded), 3)
    assert_equal(decoded[1].name, ":path")
    assert_equal(decoded[2].value, "application/json")

    var indexed: List[UInt8] = [0x82]
    var fresh = HpackDecoder()
    var get = fresh.decode_block(Span(indexed))
    assert_equal(get[0].name, ":method")
    assert_equal(get[0].value, "GET")
```

A TLS client connection over s2n-tls, the C this package links (its shared
library, from an installed package). The first `TlsConfig` initialises
s2n-tls once for the process; nothing is sent before `handshake`:

```mojo module
from std.testing import assert_equal
from http_core.tls import TlsConfig, TlsConnection


def main() raises:
    var config = TlsConfig()
    var protocols: List[String] = ["h2", "http/1.1"]
    config.set_alpn_protocols(protocols)
    var conn = TlsConnection.new_client(config)
    conn.set_server_name("example.com")
    assert_equal(conn.bytes_buffered(), 0)
```

A client that checks the server's certificate chain and not its host name
(libpq's `verify-ca`; `add_trust_pem` gives the chain its roots): the server
name is still sent, and `skip_host_name_check` keeps s2n from comparing it
with the certificate:

```mojo module
from http_core.tls import TlsConfig, TlsConnection


def main() raises:
    var config = TlsConfig()
    var conn = TlsConnection.new_client(config)
    conn.set_server_name("db.example.com")
    conn.skip_host_name_check()
```

`ServerTls` is a server's TLS. The next two examples read the throwaway test
certificates under `tests/fixtures/tls`, which the library lists in
`readme_data` (its BUCK file), so each example runs with them at the paths the
tests open them by. Each handshake runs over a loopback TCP connection that
the helpers at the top of the example open: `handshake` binds a server-mode and a
client-mode `TlsConnection` to its two ends, drives both until each is done or
one fails, and names the two outcomes.

With a client CA file the server asks every client for a certificate that
chains to a certificate of the file, and a client may give none.
`client_cert_chain` is the chain the client presented, leaf first, as DER:

```mojo module
from std.pathlib import Path

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
)
from std.testing import assert_equal, assert_true

comptime FIXTURES = "src/http_core/tests/fixtures/tls/"


def pem(name: String) raises -> String:
    return Path(FIXTURES + name).read_text()


def outcome(o: UInt8) -> String:
    if o == TLS_OUTCOME_DONE:
        return "DONE"
    if o == TLS_OUTCOME_ERROR:
        return "ERROR"
    if o == TLS_OUTCOME_BLOCKED_ON_READ:
        return "BLOCKED_ON_READ"
    if o == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return "BLOCKED_ON_WRITE"
    return "not run"


def handshake(mut server: TlsConnection, mut client: TlsConnection) raises -> String:
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    var server_fd = Int32(accepted.value())
    var s = UInt8(255)
    var c = UInt8(255)
    try:
        server.bind_fd(server_fd)
        client.bind_fd(client_fd)
        client.set_server_name("localhost")
        for _ in range(64):
            if s != TLS_OUTCOME_DONE:
                s = server.handshake()
            if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
                c = client.handshake()
            if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE):
                break
            if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
                _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, -1)
    except e:
        close_fd(server_fd)
        close_fd(client_fd)
        raise e^
    close_fd(server_fd)
    close_fd(client_fd)
    return "server " + outcome(s) + ", client " + outcome(c)
from crypto.cert.x509 import x509_parse_certificate, x509_subject_alt_names
from http_core.tls import ServerTls, client_cert_chain


def client(ca: String, cert: String = "", key: String = "") raises -> TlsConfig:
    """A client that trusts only the CA in `ca` and presents `cert` (its key
    `key`), or no certificate when `cert` is empty."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(pem(ca))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(pem(cert), pem(key))
    return config^


def main() raises:
    var alpn: List[String] = ["http/1.1"]
    var ca_file = FIXTURES + "root_ca.pem"
    var server_tls = ServerTls(pem("leaf_cert.pem"), pem("leaf_key.pem"), alpn, Optional[String](ca_file))

    # A client with no certificate is served; the chain the server reads is empty.
    var anonymous = client("root_ca.pem")
    var server = server_tls.connection()
    var conn = TlsConnection.new_client(anonymous)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    assert_equal(len(client_cert_chain(server)), 0)

    # A certificate the CA file's CA issued is served and read back.
    var known = client("root_ca.pem", "client_cert.pem", "client_key.pem")
    server = server_tls.connection()
    conn = TlsConnection.new_client(known)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    var chain = client_cert_chain(server)
    assert_equal(len(chain), 1)
    var leaf = x509_parse_certificate(Span(chain[0]))
    var names = x509_subject_alt_names(leaf).value().copy()
    assert_equal(names.dns_names[0], "host-a.example")

    # A certificate another CA issued fails the server's handshake.
    var stranger = client("root_ca.pem", "other_client_cert.pem", "other_client_key.pem")
    server = server_tls.connection()
    conn = TlsConnection.new_client(stranger)
    assert_true(handshake(server, conn).startswith("server ERROR"))
```

`swap` serves a new certificate and key from the next `connection()` on. A
connection made before the swap keeps the pair it was made with, and a swap
that fails changes nothing:

```mojo module
from std.pathlib import Path

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
)
from std.testing import assert_equal, assert_true

comptime FIXTURES = "src/http_core/tests/fixtures/tls/"


def pem(name: String) raises -> String:
    return Path(FIXTURES + name).read_text()


def outcome(o: UInt8) -> String:
    if o == TLS_OUTCOME_DONE:
        return "DONE"
    if o == TLS_OUTCOME_ERROR:
        return "ERROR"
    if o == TLS_OUTCOME_BLOCKED_ON_READ:
        return "BLOCKED_ON_READ"
    if o == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return "BLOCKED_ON_WRITE"
    return "not run"


def handshake(mut server: TlsConnection, mut client: TlsConnection) raises -> String:
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    var server_fd = Int32(accepted.value())
    var s = UInt8(255)
    var c = UInt8(255)
    try:
        server.bind_fd(server_fd)
        client.bind_fd(client_fd)
        client.set_server_name("localhost")
        for _ in range(64):
            if s != TLS_OUTCOME_DONE:
                s = server.handshake()
            if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
                c = client.handshake()
            if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE):
                break
            if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
                _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, -1)
    except e:
        close_fd(server_fd)
        close_fd(client_fd)
        raise e^
    close_fd(server_fd)
    close_fd(client_fd)
    return "server " + outcome(s) + ", client " + outcome(c)


def client(ca: String, cert: String = "", key: String = "") raises -> TlsConfig:
    """A client that trusts only the CA in `ca` and presents `cert` (its key
    `key`), or no certificate when `cert` is empty."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(pem(ca))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(pem(cert), pem(key))
    return config^
from http_core.tls import ServerTls


def main() raises:
    var alpn: List[String] = ["http/1.1"]
    var server_tls = ServerTls(pem("leaf_cert.pem"), pem("leaf_key.pem"), alpn)
    var trusts_old = client("root_ca.pem")
    var trusts_new = client("other_ca.pem")

    var made_before = server_tls.connection()
    server_tls.swap(pem("other_leaf_cert.pem"), pem("other_leaf_key.pem"))

    # The next connection is served the new certificate, which the other CA issued.
    var server = server_tls.connection()
    var conn = TlsConnection.new_client(trusts_new)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    server = server_tls.connection()
    conn = TlsConnection.new_client(trusts_old)
    assert_true(handshake(server, conn).endswith("client ERROR"))

    # The connection made before the swap is served the old one.
    conn = TlsConnection.new_client(trusts_old)
    assert_equal(handshake(made_before, conn), "server DONE, client DONE")

    # A key that is not the certificate's is refused, and the new pair stays.
    var message = String("no error")
    try:
        server_tls.swap(pem("leaf_cert.pem"), pem("other_leaf_key.pem"))
    except e:
        message = String(e)
    assert_true(message.startswith("TlsConfig.load_cert: "), message)
    server = server_tls.connection()
    conn = TlsConnection.new_client(trusts_new)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
```

`server_cert_chain(conn)` is the chain the server of a client-mode connection
sent, leaf first, each certificate as DER, in the order the server sent it.
Read it once `handshake()` has returned DONE; no application data need have
been sent.
Before that it raises `SERVER_CERT_CHAIN_BEFORE_HANDSHAKE` (a handshake that
failed never returns DONE), and on a server-mode connection
`SERVER_CERT_CHAIN_SERVER_MODE`. On a connection that verifies it is the chain
as sent, not the one the client built: a root the server did not send is not
in it. s2n keeps at most seven certificates.

Its one use without verification is a caller that pins a CA by hash and does
not trust it yet. `UnverifiedChainProbe` is a client connection that verifies
nothing and has no `send` or `recv`: the caller runs its handshake only to read
the chain, checks the SHA-256 of the certificate the chain ends in, closes, and
then opens a new connection that trusts that CA alone and verifies. The
example serves the test leaf and its root, and runs both handshakes over
loopback TCP:

```mojo module
from std.pathlib import Path

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from crypto import sha256
from encoding import pem_decode, pem_encode
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    UnverifiedChainProbe,
    server_cert_chain,
)
from std.testing import assert_equal, assert_true

comptime FIXTURES = "src/http_core/tests/fixtures/tls/"


def pem(name: String) raises -> String:
    return Path(FIXTURES + name).read_text()


def loopback_pair() raises -> Tuple[Int32, Int32]:
    """The two ends (server, client) of a loopback TCP connection."""
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    return (Int32(accepted.value()), client_fd)


def step(mut server: TlsConnection, s: UInt8, server_fd: Int32, c: UInt8, client_fd: Int32) raises -> UInt8:
    """One server handshake step, after waiting for either end to be readable
    when neither is blocked on a write."""
    if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
        _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, 1000)
    return server.handshake() if s != TLS_OUTCOME_DONE else s


def ended(s: UInt8, c: UInt8) -> Bool:
    return s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE)


def main() raises:
    var server_config = TlsConfig()
    server_config.load_cert(pem("leaf_cert.pem") + pem("root_ca.pem"), pem("leaf_key.pem"))
    var root_pem = pem("root_ca.pem")
    var pin = sha256(Span(pem_decode(root_pem.as_bytes(), "CERTIFICATE")))

    # 1. Probe: verify nothing, send no application data, read the chain.
    var fds = loopback_pair()
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var probe = UnverifiedChainProbe()
    probe.set_server_name("localhost")
    probe.bind_fd(fds[1])
    var s = UInt8(255)
    var c = UInt8(255)
    for _ in range(64):
        s = step(server, s, fds[0], c, fds[1])
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = probe.handshake()
        if ended(s, c):
            break
    assert_equal(c, TLS_OUTCOME_DONE)
    var chain = probe.server_cert_chain()
    close_fd(fds[0])
    close_fd(fds[1])
    assert_equal(len(chain), 2)  # the leaf, then the root, as the server sent them

    # 2. The CA the chain ends in is the pinned one.
    var ca = chain[len(chain) - 1].copy()
    var got = sha256(Span(ca))
    for i in range(32):
        assert_equal(got[i], pin[i])

    # 3. A new connection that trusts that CA alone and verifies.
    var trusted = TlsConfig()
    trusted.wipe_trust()
    trusted.add_trust_pem(pem_encode("CERTIFICATE", Span(ca)))
    fds = loopback_pair()
    server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var conn = TlsConnection.new_client(trusted)
    conn.set_server_name("localhost")
    conn.bind_fd(fds[1])
    s = UInt8(255)
    c = UInt8(255)
    for _ in range(64):
        s = step(server, s, fds[0], c, fds[1])
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = conn.handshake()
        if ended(s, c):
            break
    assert_equal(c, TLS_OUTCOME_DONE)
    assert_equal(len(server_cert_chain(conn)), 2)
    close_fd(fds[0])
    close_fd(fds[1])
```

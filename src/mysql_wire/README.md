# mysql_wire

A client for the MySQL client/server protocol, in Mojo: the v10 handshake, the
TLS upgrade, `caching_sha2_password` authentication, and `COM_QUERY` with its
text resultset, `COM_STMT_PREPARE` for a statement's result columns, and
`COM_QUIT`. It is the MySQL client of the database source
([docs/design/database_source.md](https://github.com/komira-ai/komira/blob/main/docs/design/database_source.md),
"MySQL: the client/server protocol, text resultset").

- **TLS, always, and verified.** The client sends the SSLRequest and runs TLS
  on the same socket before it says anything about the login. The server's
  chain must end at a trusted root (the system's, or exactly the PEM roots
  given to the connection) and its certificate must name the location's
  host. A server whose greeting does not offer TLS is refused with
  `DATABASE_TLS_REQUIRED`, and the client sends it nothing.
- **`caching_sha2_password` only.** The fast path (the scramble of the
  server's nonce), the full path (the password, sent only inside TLS; never
  the RSA exchange) and an auth switch to the same method. A switch to
  `mysql_native_password`, `mysql_clear_password` or any other method is
  refused by name with `DATABASE_AUTH_METHOD_UNSUPPORTED`; a wrong password
  (error 1045) is `DATABASE_AUTH_FAILED`.
- **The text resultset.** `COM_QUERY`, the column definitions, one row per
  packet as the text MySQL writes for each type, or NULL. An answer saying
  more results follow is `DATABASE_QUERY_NOT_ONE_RESULT`; a server error is
  `DATABASE_SERVER_ERROR` with its number and SQLSTATE.
- **Prepare, never execute.** `start_prepare(sql)` sends `COM_STMT_PREPARE`;
  `poll` reads the statement's parameter definitions (skipped) and result
  column definitions, closes the statement with `COM_STMT_CLOSE` and returns
  `MYSQL_DONE` with `columns()` holding the result columns (none for a
  statement that returns no rows). `start_quit` sends `COM_QUIT`; `poll`
  returns `MYSQL_DONE` and the connection is closed after.
- **Poll-shaped.** `MysqlConnection` owns a connected, non-blocking
  `TcpStream`. `poll_connect` and `poll` do what the socket allows and return
  `MYSQL_WANT_READ` or `MYSQL_WANT_WRITE` (wait on `fd()`) or the event they
  reached; the caller chooses how to wait.

Messages follow the database source's grammar,
`<CODE>: <operation> mysql://<host>:<port>/<database> [key=value ...]`, and
never hold the password, the user name, the server's error text or a row.

The package depends on `async_rt` (the socket), `http_core` (TLS over s2n-tls)
and `crypto` (SHA-256). Its tests drive the client against an in-process fake
server on a loopback socket; no MySQL server is needed.

## Examples

A location writes itself without any credential:

```mojo
from std.testing import assert_equal
from mysql_wire import MysqlLocation

assert_equal(String(MysqlLocation("db.example.com", 3306, "shop")), "mysql://db.example.com:3306/shop")
assert_equal(String(MysqlLocation("::1", 3307, "shop")), "mysql://[::1]:3307/shop")
```

A server whose greeting does not offer TLS is refused before any login is
sent. Here the server is the other end of a loopback connection, and its
greeting is written by hand: protocol 10, version `8.4.3`, a nonce, and every
capability flag except `CLIENT_SSL` (0x800).

```mojo
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_send
from async_rt.reactor.socket_setup import close_fd
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from mysql_wire import (
    DATABASE_TLS_REQUIRED,
    MYSQL_WANT_READ,
    MysqlConnection,
    MysqlLocation,
)

var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
var client = TcpStream.connect_loopback[NoopSink](reactor, listener.local_port())
var server = listener.accept[NoopSink](reactor)
# Both ends as bare fds, taken before the runtime goes: the client's goes
# to the connection, the server's is closed at the end.
var server_fd = server.release_fd()
var client_fd = client.release_fd()
_ = rt^

var greeting: List[UInt8] = [
    0x49, 0x00, 0x00, 0x00, 0x0A, 0x38, 0x2E, 0x34, 0x2E, 0x33, 0x00, 0x07, 0x00, 0x00, 0x00, 0x01,
    0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x00, 0xFF, 0xF7, 0xFF, 0x02, 0x00, 0xFF, 0xDF, 0x15,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E,
    0x0F, 0x10, 0x11, 0x12, 0x13, 0x14, 0x00, 0x63, 0x61, 0x63, 0x68, 0x69, 0x6E, 0x67, 0x5F, 0x73,
    0x68, 0x61, 0x32, 0x5F, 0x70, 0x61, 0x73, 0x73, 0x77, 0x6F, 0x72, 0x64, 0x00,
]
assert_equal(try_send(server_fd, Span(greeting)), Int64(len(greeting)))

var conn = MysqlConnection(
    TcpStream(client_fd),
    MysqlLocation("localhost", 3306, "shop"),
    "app",
    "uri.0123456789abcdef",
)
var code = String("")
var message = String("")
try:
    while conn.poll_connect(String("s3cret").as_bytes()) == MYSQL_WANT_READ:
        pass
except e:
    code = e.code.copy()
    message = String(e)
assert_equal(code, String(DATABASE_TLS_REQUIRED))
assert_equal(message, "DATABASE_TLS_REQUIRED: connect mysql://localhost:3306/shop at=greeting tls=verify-full")
close_fd(server_fd)
```

With a server that offers TLS, the same loop runs until `MYSQL_CONNECTED`
(waiting on `conn.fd()` for each `MYSQL_WANT_READ` or `MYSQL_WANT_WRITE`);
then `conn.start_query(sql)` and `conn.poll()` give `MYSQL_COLUMNS`
(`conn.columns()`), a `MYSQL_ROW` per row (`conn.take_row()`, whose
`text(i)` and `is_null(i)` read each value) and `MYSQL_DONE`, or
`MYSQL_DONE` alone with `conn.affected_rows()` for a statement that returns
no rows. The welded tests under `tests/` run each of these against a fake
server.

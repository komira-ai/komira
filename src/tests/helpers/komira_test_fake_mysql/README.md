# komira_test_fake_mysql

A fake MySQL server for tests of the real client path. A test runs the fake and a
client body on two threads; the client connects with mysql_wire's
`MysqlConnection` (TCP, the v10 greeting, SSLRequest, TLS, HandshakeResponse41,
caching_sha2_password) and uses `start_query`, `start_prepare` and `start_quit` as
production does. Test-only (no conda package): a package names it in `test_deps`.

## What the fake serves

- A loopback listener on 127.0.0.1, port 0, bound before the threads start.
- The v10 greeting: capabilities 0xDFFFFFFF (without CLIENT_SSL when the script's
  `tls` is False), a 20-byte nonce and the plugin caching_sha2_password.
- The SSLRequest, then a TLS 1.3 server with http_core's throwaway certificate. A
  test that logs in stages `src/http_core/tests/fixtures/tls/leaf_cert.pem`,
  `leaf_key.pem` and `root_ca.pem` in its BUCK `test_data`
  (`FAKE_MY_TLS_CERT_PATH`, `FAKE_MY_TLS_KEY_PATH`, `FAKE_MY_TLS_ROOT_PATH`); the
  client trusts exactly the root (`MysqlConnection`'s `trust_pem`), with host
  127.0.0.1, which the certificate names. A client that sends a packet that is no
  SSLRequest after the greeting fails the run.
- HandshakeResponse41 (user and database are logged), then the login the script
  names (`auth`):
  - `FAKE_MY_AUTH_FAST`: the caching_sha2 scramble of the nonce is verified
    against the scripted password (an empty password sends none); the server
    answers 0x01 0x03, then OK.
  - `FAKE_MY_AUTH_FULL`: 0x01 0x04, then the password and a NUL are compared, then
    OK.
  - `FAKE_MY_AUTH_NATIVE`: an auth switch to mysql_native_password (the client
    refuses it by name).

  A wrong scramble or password, or a user other than the scripted one, is ERR 1045
  #28000; a database other than the scripted one is ERR 1049 #42000 in place of
  the OK.
- COM_QUERY of a text the script holds (`add_query`): OK, an ERR packet, or a text
  resultset (the column count, one ColumnDefinition41 per column with the scripted
  database as schema and an empty table, an EOF, the rows, the closing EOF). A
  `rows_then_close` answer closes the connection before the closing EOF;
  `more_results` sets the more-results flag on the closing EOF. A text added twice
  answers in order and the last answer repeats.
- COM_STMT_PREPARE of a text the script holds (`add_prepare`,
  `add_prepare_error`): COM_STMT_PREPARE_OK (statement ids count from 1 per
  connection, no parameters), the result columns' definitions and an EOF when
  there are any, or an ERR packet. COM_STMT_CLOSE is counted and not answered.
- A COM_QUERY or COM_STMT_PREPARE the script does not hold is ERR 1064 #42000 and
  is logged; a command the fake does not serve is ERR 1047 #08S01. COM_QUIT, or
  the client closing, ends a connection.
- The text of an ERR packet quotes the logged-in user and the scripted password, so
  a test can assert that a client's message holds neither.

Rows are built with `FakeMyRow`: `add_text`, `add_bytes` and `add_null` append one
value each.

## How a test drives it

```text
var script = FakeMyScript("komira", "s3cret", "shop")
script.add_query("SET x = 1", FakeMyAnswer.ok())
script.add_query(select_sql, FakeMyAnswer.rows(columns^, rows^))
script.add_prepare(probe_sql, columns^)

struct Body(FakeMyClient):
    def run(mut self, port: UInt16) raises:
        # connect to 127.0.0.1:port with MysqlConnection and the root at
        # FAKE_MY_TLS_ROOT_PATH; keep what the test asserts in this struct's
        # own fields.

var body = Body(...)
var log = run_fake_mysql(script^, body)
# log.queries(0), log.prepares(0), log.closes(0), log.quit(0), log.user(0),
# log.database(0), log.tls(0), log.logged_in(0)
```

`FakeMyScript(user, password, database, auth, tls, connections)` also says how
many connections are served in sequence. The log numbers connections from 0 in
the order accepted.

## Failures

`run_fake_mysql` rethrows a failure of either side after both threads are joined:
`fake mysql server failed: ...` or `client body failed: ...`. A client body that
expects an error catches it itself. The fake closes its listener and its
connections when it returns, so a client never waits on a dead server; a client
that finishes early (or fails before it connects) wakes the fake's accept wait,
and a connection the client closed is a normal end for it.

The fake does not define the login source trait of `db_source`: the client body
decides how to connect.

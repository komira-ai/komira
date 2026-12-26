# komira_test_fake_postgres

A fake Postgres server for tests of the real client path. A test runs the fake and
a client body on two threads; the client connects with `PgConnection.connect`
(TCP, SSLRequest, TLS, StartupMessage, SCRAM-SHA-256, ReadyForQuery) and uses
`pg_describe_columns`, simple queries and `PgCopyOutOp` as production does.
Test-only (no conda package): a package names it in `test_deps`.

## What the fake serves

- A loopback listener on 127.0.0.1, port 0, bound before the threads start.
- SSLRequest: `S` and a TLS 1.3 server with http_core's throwaway certificate, or
  `N` (the script's `tls_accept`). A test that answers `S` stages
  `src/http_core/tests/fixtures/tls/leaf_cert.pem` and `leaf_key.pem` in its
  BUCK `test_data` (`FAKE_PG_TLS_CERT_PATH`, `FAKE_PG_TLS_KEY_PATH`). The
  certificate is not trusted, so the client uses `PgTlsMode.require()`.
- StartupMessage (user and database are logged), then the login the script
  names (`auth`): SCRAM-SHA-256 verified against the scripted password (fixed
  salt, `FAKE_PG_SCRAM_ITERATIONS` iterations; the client proof is checked and the
  server signature sent; a wrong proof or a user other than the scripted one is
  FATAL 28P01 and the connection ends), or an MD5 or cleartext request. A
  database other than the scripted one is FATAL 3D000 after the login.
- Parse and Describe of the unnamed statement, answered by `FakePgParse`:
  `with_columns` (RowDescription of name, type oid, type modifier), `error`
  (an ErrorResponse sqlstate at Parse), `no_data` or `hang_up` (no answer:
  the fake closes the connection, as a server that went away does). After an
  error the fake reads on to Sync, as Postgres does.
- A simple Query starting `BEGIN`, `COMMIT` or `ROLLBACK`: CommandComplete and
  ReadyForQuery with the transaction status (`T` in a transaction, `E` after
  an error; a COMMIT of a failed transaction is a ROLLBACK). The script's
  `begin_sqlstate` or `commit_sqlstate` answers BEGIN or COMMIT with an
  ErrorResponse of that SQLSTATE instead; with `commit_connection`, only that
  connection's COMMIT is refused.
- `refuse_login_connection` refuses the login of that one connection with
  FATAL 28P01, its password right or not.
- A simple Query that is exactly a `FakePgCopy` text: a binary COPY
  (CopyOutResponse, the 19-byte header, one CopyData per scripted row, the
  trailer, CopyDone, CommandComplete, ReadyForQuery), or an ErrorResponse
  (25006 for a write in a read-only transaction).
- A simple Query that is exactly a `FakePgQuery` text (after BEGIN, COMMIT and
  ROLLBACK, before the COPY texts): `FakePgQuery(sql, names)` with `add_row`
  answers a RowDescription of `names` (each type oid 25, text format), one
  DataRow per row (a `None` value is NULL) and CommandComplete `SELECT <rows>`;
  `FakePgQuery.error(sql, sqlstate)` an ErrorResponse (the transaction becomes
  failed); `FakePgQuery.command(sql, tag)` a bare CommandComplete (`SET`).
- A simple Query that is exactly a `FakePgCopyIn` text (after the `FakePgQuery`
  and `FakePgCopy` texts): `FakePgCopyIn(sql, columns)` answers CopyInResponse
  (overall binary, `columns` binary columns), then reads the CopyData stream
  (cut anywhere): the 19-byte header (a wrong signature, flags or extension is
  ErrorResponse 22P03), tuples (a field count other than `columns` is 22P04),
  the trailer (a tuple after it, or a CopyDone before it, is 22P03), and
  answers CopyDone with CommandComplete `COPY <rows>` and ReadyForQuery. Every
  tuple is logged (`FakePgLog.copied_rows`, as `FakePgRow.tuple_bytes` spells
  it). `FakePgCopyIn.fail_at(sql, columns, row, sqlstate, constraint, column)`
  answers ErrorResponse (severity ERROR, the SQLSTATE, message `scripted`, the
  `n` constraint and `c` column fields when they are not empty) and
  ReadyForQuery (status `E` in a transaction) once the `row`th tuple (from 1)
  has been read, without logging that tuple, and drops every later CopyData,
  CopyDone or CopyFail of that COPY. `FakePgCopyIn.refuse(sql, sqlstate)` is an
  ErrorResponse instead of CopyInResponse. A CopyFail is ErrorResponse 57014 and
  ReadyForQuery, and counted (`FakePgLog.copy_fails`). The COPY statement is
  recorded like every statement.
- `commit_hang_up` in the script: a COMMIT is recorded and the connection is
  closed with no answer (the server may or may not have committed). Other
  connections are unaffected.
- Any statement the script does not hold is ErrorResponse 42601 and recorded; a
  message type the fake does not serve is ErrorResponse 0A000. Terminate, or the
  client closing, ends a connection.

Rows are built with `FakePgValue`, one encoder per type from the binary send
layouts: `int2`, `int4`, `int8`, `float4`, `float8`, `boolean`, `text` (also
varchar), `bytea`, `date` (days from 2000-01-01), `time`, `timestamp`,
`timestamptz` (microseconds from 2000-01-01), `numeric` (from decimal text) and
`null`. `FakePgRow.add` collects one tuple; `FakePgCopy.add_row` appends it, and
`FakePgRow.tuple_bytes` is the form `FakePgLog.copied_rows` returns for a COPY in.

## How a test drives it

```text
var script = FakePgScript("komira", "s3cret", "crm")
script.add_parse(FakePgParse.with_columns(select_sql, columns^))
script.add_copy(copy^)

struct Body(FakePgClient):
    def run(mut self, port: UInt16) raises:
        # connect to 127.0.0.1:port with PgConfig(...) and tls = PgTlsMode.require();
        # keep what the test asserts in this struct's own fields.

var body = Body(...)
var log = run_fake_postgres(script^, body)
# log.statements(0), log.user(0), log.database(0), log.tls(0), log.ready(0)
```

`FakePgScript(user, password, database, auth, tls_accept, connections)` also
says how many connections are served: up to that many at the same time, one
`fork_join` thread each (the listener's backlog is 16). A client may hold
several connections open and use them in any order. The log numbers
connections from 0 in the order accepted; every entry is written under a lock,
so the log is in one global order, the order the fake received it.
`log.position(connection, sql)` is the index, among every SQL text any
connection sent, of the first `sql` that connection sent (-1 when it sent
none), and `log.connection_of(sql)` is the first connection that sent `sql`
(-1 when none did).

## Failures

`run_fake_postgres` rethrows a failure of either side after both threads are
joined: `fake postgres server failed: ...` or `client body failed: ...`. A
client body that expects an error catches it itself. The fake closes its
listener and its connections when it returns, so a client never waits on a dead
server; a client that finishes early (or fails before it connects) wakes the
fake's accept wait, and a connection the client closed is a normal end for it.

The fake does not define the login source trait of `db_source_postgres`: the
client body decides how to connect.

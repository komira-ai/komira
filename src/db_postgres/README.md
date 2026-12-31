# db_postgres

The Postgres driver for `db`, over its own pgwire v3 client.

- `PgDatabase` conforms to `db`'s `SqlDatabase` (and to
  `PooledResource`): `execute`, `query`, the nine structured operations
  (rendered through `db`'s shared `render_*`, with `$1`, `$2`, ...
  placeholders), transactions and `claim_pending`. Parameters are bound in
  Postgres's binary format through the extended protocol.
- `to_pg_params` maps `db` `DbValue`s to `PgValue` bind parameters
  (UUID, int4, int8, timestamptz, jsonb, text[], bool and bytea get their own
  OIDs; anything else binds as text), and `pg_rows_to_db_rows` renders a
  binary-format `PgRows` result into `db`'s `DbRows`. These two are the
  bridge for callers that drive a query with the poll-shaped `PgQueryOp`
  instead of the blocking `PgDatabase.query`.
- `PgPool` is `db`'s `Pool` over `PgDatabase`. `PgPool.connect[RT](reactor,
  config, size)` opens its `size` connections, one after another, on the
  reactor its caller passes. `PgDatabase.pooled_connect`, the factory of `db`'s
  `PooledResource`, has no reactor, so it raises
  `POOLED_CONNECT_NEEDS_REACTOR` and dials nothing.
- `db_postgres.wire` is the client: `PgConfig`, `PgConnection`
  (TCP, the SSLRequest preamble and TLS, SCRAM-SHA-256 authentication,
  simple and extended-protocol queries), `PgRow` / `PgRows` / `PgValue` over
  a closed set of OIDs, `PgError`, and the reactor-driven `PgQueryOp` and
  `PgTxAsyncOp`.
- The binary COPY reader, for reading a table or a query result:
  `pg_describe_columns` reads the columns a SELECT returns, `pg_copy_columns`
  maps their types (refusing a type komira does not read, by name), and the
  reactor-driven `PgCopyOutOp` runs `COPY (...) TO STDOUT (FORMAT binary)`
  and hands its rows out in `PgCopyBatch`es, decoded by `PgCopyFrame`. A
  `bpchar` (`char(n)`) value is read without its trailing spaces, as DuckDB's
  postgres extension reads it; a `text` or `varchar` value keeps them.
  `pg_cancel` cancels the statement a session runs, with the `PgCancelKey`
  its startup kept.
- The binary COPY writer, for writing a table: `PgCopyRows` gathers tuples in
  the binary COPY layout (`begin_row`, then one encoder per field: `null`,
  `boolean`, `int2`, `int4`, `int8`, `float4`, `float8`, `text`, `jsonb`,
  `bytea`, `numeric`, `date`, `time`, `timestamp`, `timestamptz`, `uuid`,
  `interval`; dates and timestamps are taken from 1970 and sent from 2000,
  with the infinite values as Postgres's own), and `pg_copy_in_start`,
  `pg_copy_in_send`, `pg_copy_in_finish` and `pg_copy_in_abort` run
  `COPY ... FROM STDIN (FORMAT binary)` on a `PgConnection`. Each reads on to
  ReadyForQuery before it returns or raises. A server's refusal is raised as
  `pg_refusal_text`: `PgError[<severity> <sqlstate>]` with the constraint and
  column names when the server sent them, and never its message text.

`PgConfig` uses TLS unless its mode says otherwise: under every mode that
encrypts, a server that will not do TLS is refused (`DATABASE_TLS_REQUIRED`).
Its `tls` mode is `PgTlsMode.verify_full()` by default, which checks the
server's certificate chain against the trust store and its host name;
`PgTlsMode.verify_full(root_file)` checks them against the root certificates
of a PEM file instead of the trust store; `PgTlsMode.verify_ca(root_file)`
checks the chain against that file and not the name; `PgTlsMode.require()`
encrypts without the check. `PgTlsMode.prefer()` encrypts without the check
when the server answers the SSLRequest with `S` and goes on in plaintext when
it answers `N` (a handshake that fails after `S` is not tried again in
plaintext); any other answer is `DATABASE_TLS_REQUIRED`. `PgTlsMode.disable()`
sends no SSLRequest and runs the whole session, the SCRAM exchange included,
in plaintext. The message of every refusal on a mode that does not check the
certificate ends its location with `tls=<mode>`. A certificate a `verify` mode
refuses, and a root file that cannot be read or holds no certificate, are
`DATABASE_TLS_VERIFY_FAILED`. A server that asks for an MD5 or a cleartext
password is refused (`DATABASE_AUTH_METHOD_UNSUPPORTED`): the client sends a
password only inside SCRAM-SHA-256.

`PgConfig.session` (`PgSessionOptions`) is what a session is opened with,
none of it by default: `application_name` and `search_path` go in the
StartupMessage; `statement_timeout_ms` and `lock_timeout_ms` are set on the
session once it is authenticated (a statement past one fails with SQLSTATE
57014 or 55P03, and the session stays usable); `require_synchronous_commit`
refuses a session whose `synchronous_commit` is not `on` or `remote_apply`
(`DATABASE_SERVER_ERROR`).

`PgListener` is a session of its own that `LISTEN`s on a fixed set of
channels and hands out what it hears, one `PgHeard` per `next`: a notice
(`PgNotice`), `LISTENING` when a connection was handed to it (the first time
or again after one was lost, with every channel's `LISTEN` run again, so
notices sent meanwhile may have been missed), `QUIET` when nothing came
within the wait, or `LOST` (the connection failed, or there is none). The
caller makes its connection with `listener.config()`, the config it was
given with the startup options and without the time limits and
`synchronous_commit` check, and hands it to `listen_on`. At most
`PG_LISTEN_PENDING_CAP` notices wait to be handed out; past that it answers
`LISTENING`. `pg_notify` sends notices on any session.

A listener's loop, against a server (`reactor` is the caller's):

```text
var listener = PgListener(config^, ["jobs"])
while True:
    if not listener.connected():
        try:
            var conn = PgConnection.connect[RT](reactor, listener.config())
            _ = listener.listen_on[RT](reactor, conn^)  # LISTENING or LOST
        except e:
            ...  # back off, then dial again
        continue
    var heard = listener.next[RT](reactor, 1000)
    if heard.kind == PG_HEARD_NOTICE:
        ...  # heard.notice.value().channel, .payload
    elif heard.kind == PG_HEARD_LISTENING:
        ...  # look again at what the notices would have said
```

The driver never starts a runtime: every call that talks to a server
runs on the reactor its caller passes. A synchronous caller passes the
reactor of the `BlockingRuntime` its program built:

```text
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var pool = PgPool.connect[BlockingRuntime[NoopSink]](reactor, config^, 4)
var lease = pool.checkout()
var db = pool.take(lease)
db.begin[BlockingRuntime[NoopSink]](reactor)
...
pool.give_back(lease, db^)
```

Talking to a server needs one, so the examples below run only the parts that
need no server: SQL rendering, parameter encoding and result decoding.

## Examples

The SQL the structured operations send to Postgres, and how a parameter list
binds:

```mojo module
from std.testing import assert_equal
from db import DbValue, Filter, LOGICAL_INT4, Order, Pred, render_query_rows
from db_postgres import PgDatabase, to_pg_params
from db_postgres.wire import OID_INT4, OID_INT8, OID_TEXT, OID_UUID


def main() raises:
    var preds = List[Pred]()
    preds.append(Pred.eq("owner", DbValue.text("ana")))
    preds.append(Pred.lt("attempts", DbValue.int4(Int32(3))))
    var order = List[Order]()
    order.append(Order.descending("created_at"))
    var next_bind = 0
    var sql = render_query_rows[PgDatabase](
        "tasks", ["id", "state"], Filter.all_of(preds^), order, True, next_bind
    )
    assert_equal(
        sql,
        "SELECT id, state FROM tasks WHERE owner = $1 AND attempts < $2"
        + " ORDER BY created_at DESC LIMIT $3",
    )
    assert_equal(next_bind, 3)

    var params = List[DbValue]()
    params.append(DbValue.text("ana"))
    params.append(DbValue.int4(Int32(3)))
    params.append(DbValue.int8(Int64(-2)))
    params.append(DbValue.null(LOGICAL_INT4))
    var pg = to_pg_params(params)
    assert_equal(pg[0].oid, OID_TEXT)
    assert_equal(pg[1].oid, OID_INT4)
    assert_equal(pg[3].is_null, True)

    # int8 binds as 8 big-endian bytes; a NULL has no body.
    var body = pg[2].binary_body()
    assert_equal(len(body), 8)
    assert_equal(body[0], 0xFF)
    assert_equal(body[7], 0xFE)
    assert_equal(len(pg[3].binary_body()), 0)
```

A binary-format result row, as the server sends it, rendered to `DbRows`:

```mojo module
from std.testing import assert_equal, assert_true
from db_postgres import pg_rows_to_db_rows
from db_postgres.wire import OID_INT8, OID_TEXT, PgRow, PgRows


def main() raises:
    # Two columns: int8 42 (8 big-endian bytes) and the text "done".
    var data: List[UInt8] = [0, 0, 0, 0, 0, 0, 0, 42, 0x64, 0x6F, 0x6E, 0x65]
    var offsets: List[Int] = [0, 8, 12]
    var nulls: List[Bool] = [False, False]
    var oids: List[UInt32] = [OID_INT8, OID_TEXT]
    var rows = List[PgRow]()
    rows.append(PgRow(data^, offsets^, nulls^, oids.copy(), True))
    var pg_rows = PgRows(rows^, ["n", "state"])

    var db_rows = pg_rows_to_db_rows(pg_rows, oids, ["n", "state"])
    assert_equal(db_rows.__len__(), 1)
    assert_equal(db_rows.row(0).get_int8(0), Int64(42))
    assert_equal(db_rows.row(0).get_text(db_rows.column_index("state")), "done")
```

A binary COPY of one integer column, as the server sends it, read into a
batch:

```mojo module
from std.testing import assert_equal
from db_postgres.wire import (
    OID_INT4,
    PG_COL_INTEGER,
    PG_COPY_READY,
    PgCopyColumn,
    PgCopyFrame,
    PgSite,
    PgTlsMode,
)


def main() raises:
    var columns = List[PgCopyColumn]()
    columns.append(PgCopyColumn("n", OID_INT4, PG_COL_INTEGER))
    var site = PgSite.of("db.example.com", 5432, "crm", PgTlsMode.verify_full())
    var frame = PgCopyFrame(columns^, site^, 1024)
    var wire: List[UInt8] = [
        # CopyOutResponse: binary, one column, binary.
        0x48, 0, 0, 0, 9, 1, 0, 1, 0, 1,
        # CopyData: the signature, flags, extension length, one tuple of one
        # 4-byte field holding 42, and the trailer.
        0x64, 0, 0, 0, 35,
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 1, 0, 0, 0, 4, 0, 0, 0, 42,
        0xFF, 0xFF,
        # CopyDone, CommandComplete "COPY 1", ReadyForQuery.
        0x63, 0, 0, 0, 4,
        0x43, 0, 0, 0, 11, 0x43, 0x4F, 0x50, 0x59, 0x20, 0x31, 0,
        0x5A, 0, 0, 0, 5, 0x49,
    ]
    frame.feed(wire)
    assert_equal(frame.drain(), PG_COPY_READY)
    var batch = frame.take_batch()
    assert_equal(batch.row_count(), 1)
    assert_equal(batch.get_int64(0, 0), Int64(42))
```

Tuples for a binary COPY input, as the server reads them: a tuple of an int4
and a text, a NULL, and a numeric (123.45 is the digit groups 123 and 4500
with weight 0 and scale 2):

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from db_postgres.wire import PgCopyRows

var rows = PgCopyRows()
rows.begin_row(3)
rows.int4(Int32(7))
rows.text("ab")
rows.null()
rows.begin_row(1)
rows.numeric(Scalar[DType.int128](12345), 2)
assert_equal(rows.rows(), 2)

var bytes = rows.take()
assert_equal(rows.byte_length(), 0)
# Tuple one: three fields; int4 7; text "ab"; NULL.
var first: List[UInt8] = [
    0, 3, 0, 0, 0, 4, 0, 0, 0, 7, 0, 0, 0, 2, 0x61, 0x62, 0xFF, 0xFF, 0xFF, 0xFF,
]
for i in range(len(first)):
    assert_equal(bytes[i], first[i])
# Tuple two: one field of 12 bytes: 2 digit groups, weight 0, positive,
# scale 2, then 123 and 4500.
var second: List[UInt8] = [
    0, 1, 0, 0, 0, 12, 0, 2, 0, 0, 0, 0, 0, 2, 0, 123, 0x11, 0x94,
]
for i in range(len(second)):
    assert_equal(bytes[len(first) + i], second[i])
assert_equal(len(bytes), len(first) + len(second))
```

The TLS modes, the statements a session runs once it is opened, the
`LISTEN` query a listener sends, a listener with no server, and a notice
read off the wire:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from db_postgres.wire import (
    PgConfig,
    PgListener,
    PgSessionOptions,
    PgTlsMode,
    pg_listen_sql,
    pg_notification,
    pg_session_sql,
)
from db_postgres.wire.pgwire import BackendMessage, MSG_NOTIFICATION


def main() raises:
    var ca = PgTlsMode.verify_ca("/etc/komira/pg-root.pem")
    assert_equal(ca.name(), "verify-ca")
    assert_true(ca.verifies())
    assert_false(ca.checks_host_name())

    # `prefer` takes TLS when the server offers it and plaintext when it does
    # not; `disable` never asks. Neither checks a certificate.
    var prefer = PgTlsMode.prefer()
    assert_equal(prefer.name(), "prefer")
    assert_true(prefer.asks_for_tls())
    assert_true(prefer.takes_plaintext())
    var plain = PgTlsMode.disable()
    assert_equal(plain.name(), "disable")
    assert_false(plain.asks_for_tls())
    assert_false(plain.verifies())

    var config = PgConfig("db.example.com", 5432, "app", "secret", "crm")
    config.tls = ca^
    config.session.application_name = String("app-server")
    config.session.search_path = String("app_state")
    config.session.statement_timeout_ms = UInt32(30000)
    config.session.lock_timeout_ms = UInt32(5000)
    config.session.require_synchronous_commit = True
    assert_equal(
        pg_session_sql(config.session),
        "SET statement_timeout = 30000; SET lock_timeout = 5000;"
        + " SHOW synchronous_commit",
    )

    assert_equal(pg_listen_sql(["jobs", "Leases"]), 'LISTEN "jobs";LISTEN "Leases";')

    # A listener is made without a server, and answers LOST until a connection
    # is handed in; its config leaves the limits and the check off.
    var listener = PgListener(config.copy(), ["jobs"])
    assert_false(listener.connected())
    assert_false(Bool(listener.config().session.statement_timeout_ms))
    assert_equal(listener.config().session.search_path.value(), "app_state")

    # A NotificationResponse body: process id 7, channel "jobs", payload "done".
    var body: List[UInt8] = [0, 0, 0, 7, 0x6A, 0x6F, 0x62, 0x73, 0, 0x64, 0x6F, 0x6E, 0x65, 0]
    var notice = pg_notification(BackendMessage(MSG_NOTIFICATION, body^))
    assert_equal(Int(notice.pid), 7)
    assert_equal(notice.channel, "jobs")
    assert_equal(notice.payload, "done")
```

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
- `PgPool` is `db`'s `Pool` over `PgDatabase`.
- `db_postgres.wire` is the client: `PgConfig`, `PgConnection`
  (TCP, the SSLRequest preamble and TLS, SCRAM-SHA-256 authentication,
  simple and extended-protocol queries), `PgRow` / `PgRows` / `PgValue` over
  a closed set of OIDs, `PgError`, and the reactor-driven `PgQueryOp` and
  `PgTxAsyncOp`.
- The binary COPY reader, for reading a table or a query result:
  `pg_describe_columns` reads the columns a SELECT returns, `pg_copy_columns`
  maps their types (refusing a type komira does not read, by name), and the
  reactor-driven `PgCopyOutOp` runs `COPY (...) TO STDOUT (FORMAT binary)`
  and hands its rows out in `PgCopyBatch`es, decoded by `PgCopyFrame`.
  `pg_cancel` cancels the statement a session runs, with the `PgCancelKey`
  its startup kept.

`PgConfig` always uses TLS: a server that will not do TLS is refused
(`DATABASE_TLS_REQUIRED`). Its `tls` mode is `PgTlsMode.verify_full()` by
default, which checks the server's certificate chain against the trust store
and its host name; `PgTlsMode.require()` encrypts without the check. A server
that asks for an MD5 or a cleartext password is refused
(`DATABASE_AUTH_METHOD_UNSUPPORTED`): the client sends a password only inside
SCRAM-SHA-256.

Talking to a server needs one, so the examples below run only the parts that
need no server: SQL rendering, parameter encoding and result decoding.

## Examples

The SQL the structured operations send to Postgres, and how a parameter list
binds:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from db import DbValue, Filter, LOGICAL_INT4, Order, Pred, render_query_rows
from db_postgres import PgDatabase, to_pg_params
from db_postgres.wire import OID_INT4, OID_INT8, OID_TEXT, OID_UUID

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

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from db_postgres import pg_rows_to_db_rows
from db_postgres.wire import OID_INT8, OID_TEXT, PgRow, PgRows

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

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from db_postgres.wire import (
    OID_INT4,
    PG_COL_INTEGER,
    PG_COPY_READY,
    PgCopyColumn,
    PgCopyFrame,
    PgSite,
    PgTlsMode,
)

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

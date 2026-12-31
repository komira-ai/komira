# db_source_postgres

The two Postgres scan kinds: `komira.postgres.table` (every row of a table) and
`komira.postgres.query` (the result of one statement). A scan is a
`ScanBinding` whose params are typed, never a connection string: `host`,
`port` (an int64 from 1 to 65535), `database`, `tls` (`verify-full` or
`require`), then `schema` and `table`, or `query` (the database's own SQL,
read as written). The query kind also takes `partition_column` (STR) and
`partition_num` (I64, at least 1) together, and `partition_lo` and
`partition_hi` (I64, `lo <= hi`) together and only with them, under the same
rules and messages as `komira.sqlite.query`. A param no kind defines is
refused by name, and so is an `arg.<i>`: a Postgres query has no bound
values. The kind ids are 2748951071
(table) and 2501594659 (query).

The binding carries the NAME of the credential the session sealed the user and
password under (`ScanBinding.credential`, the plan's `access.credential`). It
never carries a user, a password or a connection string. The name moves the
binding's identity and is not in its fingerprint, which is
`db_source.db_binding_fingerprint` over the params.

The name is a digest of `postgresql://<user>@<host>:<port>/<database>` (the
Python SDK's `uri.<16 hex>`), with no password in it. Two connection strings
with the same user, host, port and database but two passwords name one
credential, and the password sealed later is the session's value for both.

- `postgres_table_binding(host, port, database, tls, schema, table, credential,
  columns)`, `postgres_query_binding(host, port, database, tls, query,
  credential, columns, partition)` (`partition` a `PgPartition(column, num,
  lo=, hi=)`, or None) and `postgres_binding_from_params(kind_id, params,
  columns, credential)` build the binding. They validate (unknown key, wrong
  type, a host or database `check_server_location` refuses, a port outside 1
  to 65535, a `tls` that is neither mode, an empty `schema`, `table` or
  `query`) and keep the params canonical. `columns` is the learned schema,
  empty only before the probe.
- `postgres_table_descriptor()` and `postgres_query_descriptor()` are the kinds
  as the optimizer sees them: the conjunctive-comparison gate (the kind reads
  every row and the engine keeps the whole filter), columnar, no snapshot
  token.
- `DbLoginSource` is the seam to the sealed values: `login(credential,
  location)` returns a `DbLogin` (a `user` and a `password` as a `SecretValue`).
  The engine's session implements it; a resolver asks for the login when it
  connects and for nothing else. A source that has no value under the name
  refuses with its own message, before any connection is made.
- `postgres_table_resolver[L, RT](logins, connections)` and
  `postgres_query_resolver[L, RT](logins, connections)` are the erased
  resolvers an engine registers. A resolver starts no runtime and no thread:
  `RT` is the runtime its caller drives, and the caller passes that runtime's
  reactor to `learn_binding` and `open_scan`, on whose thread every
  connection is driven. `connections` (the engine's worker count) bounds the
  connections a scan reads its splits on, with
  `POSTGRES_SCAN_MAX_CONNECTIONS` (8) as the cap; it defaults to the cap.
  - The probe (`PostgresScanResolver.learn_binding(params, credential,
    reactor)`; `build_binding(params)` has no credential and no reactor, so it
    connects to nothing: it checks the params, asks the login source for the
    login of no name, which the source refuses with its own message, and
    raises `CREDENTIAL_UNBOUND` if the source gave one) connects, logs in with SCRAM-SHA-256 over TLS and
    sends Parse and Describe of `SELECT * FROM "<schema>"."<table>"` (or the
    query as written). It sends no BEGIN and no COPY, and reads no row. It
    returns the binding with the columns the server has. A partitioned
    query's probe also checks that `partition_column` is a smallint,
    integer or bigint column of the result, and describes
    `SELECT MIN("c"), MAX("c") FROM (<query>) AS p`, which Postgres prepares
    only for one SELECT (`DATABASE_PARTITION_UNSUPPORTED` otherwise).
  - `open_scan(request, reactor)` connects, opens `BEGIN ISOLATION LEVEL REPEATABLE READ
    READ ONLY`, describes again and compares the columns with the binding's
    (`DATABASE_SCHEMA_CHANGED` otherwise), runs one binary
    `COPY (...) TO STDOUT (FORMAT binary)`, converts the rows to Arrow batches
    of `POSTGRES_SCAN_BATCH_ROWS`, COMMITs and closes. A table scan reads
    only the projected columns, in the projection's order, and stops at the
    request's row limit (`LIMIT n`); a query scan reads the query inside
    `COPY (<query>` and a newline `)` and ignores both, leaving out one
    final `;` (and the spaces after it), which Postgres refuses inside the
    parentheses. A binding of the other kind is refused
    (`SCAN_RESOLVER_FOREIGN_KIND`).
  - The splits. A table scan with no row limit asks `pg_class` for the
    table's `relkind` and `relpages` after the describe: an ordinary table
    or materialized view of more than `PG_PAGES_PER_SPLIT` (1000) pages is
    cut into `ctid` ranges of 1000 pages, the first with no lower bound and
    the last open-ended (`relpages` is an estimate). A partitioned query with
    no row limit is cut into `partition_num` ranges of its column, at the
    cuts `partition_lo` and `partition_hi` place, or at those of the
    column's MIN and MAX read on the coordinator; a NULL MIN or MAX reads the
    query whole. The first range also reads the NULLs.
  - One split is read by the COPY above on the open's own connection. More
    are read under one snapshot: that connection, the coordinator, runs
    `SELECT pg_export_snapshot()` and stays open; up to `connections`
    connections, all driven on the caller's reactor on the calling thread,
    read the splits at once, each connection its splits in turn,
    each split in its own `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY`
    and `SET TRANSACTION SNAPSHOT '<id>'` before its COPY, then COMMIT; the
    coordinator COMMITs after the last. The batches are returned in split
    order. A failed split stops the others from starting another, the
    coordinator closes with no COMMIT, and the first failed split's refusal
    is raised (a refused import is `DATABASE_SERVER_ERROR: snapshot ...
    sqlstate=<s>`).
  - The query is trusted SQL. It runs as written inside the COPY, in a
    `READ ONLY` transaction that refuses writes to tables but is no sandbox:
    a function the login may call still runs, so a query belongs in a scan
    only when its author is trusted with the login.
  - One open reads the whole result into memory, as Arrow batches, before
    it returns them; a result larger than memory is not streamed.
  - The password is revealed only to the startup exchange, as a String that
    lives for that call. Every refusal is raised without the server's own
    text: a login failure is `DATABASE_AUTH_FAILED ... sqlstate=28P01
    credential=<name>`, another server error is `DATABASE_SERVER_ERROR ...
    sqlstate=<s>`, a missing table or schema is `DATABASE_TABLE_NOT_FOUND`, a
    column type komira does not read is `DATABASE_TYPE_UNSUPPORTED`, and a
    connection failure is `DATABASE_TRANSPORT`.
- `pg_columns_schema(columns)` and `pg_batch_to_record_batch(batch, columns)`
  are the Arrow shape of a COPY: boolean, int16, int32, int64, float32,
  float64, decimal128(p, s), string, binary, date32, time64[us],
  timestamp[us] and timestamp[us, UTC], every column nullable. A `numeric(p,
  s)` with p up to 38 is decimal128(p, s); a `numeric` with no precision, or
  with p over 38, is float64 (DOUBLE).
- The write. `PostgresWriteTarget(host, port, database, tls, schema, table,
  credential)` names where a write goes (`schema` may be empty: the server's
  search path then decides). `PostgresTableWriter[L, RT].begin(logins,
  target, mode, schema, reactor)` checks everything that needs no row,
  connects as a scan does, on the `reactor` of the runtime `RT` the caller
  drives and moves in, and opens `BEGIN`; `append(batch)` sends rows; `commit()` ends the COPY,
  sends `COMMIT` and returns the rows sent. `PostgresTableSink[L, RT](logins,
  target, mode, reactor)` is the writer as a `Sink` (`init_sink`,
  `accept_batch`, `finish`, `rows()`); a second `init_sink` is refused. `mode` is one of plan_wire's `DATABASE_WRITE_CREATE`,
  `_REPLACE`, `_APPEND_OR_CREATE` and `_DELETE_ROWS_OR_CREATE`.
  - Before any connection: a frame with no column, an empty table name, a
    name (schema, table or column) with a NUL byte or over 63 bytes (where
    Postgres cuts an identifier), an empty column name and two columns of one
    name are `DATABASE_LOCATION_REFUSED`; a column of a type Postgres is not
    given is `DATABASE_TYPE_UNSUPPORTED` naming the column and the type. The
    login is asked for after these, so a refused write never asks for it.
  - CREATE gives `boolean` to BOOL; `smallint` to INT8, INT16 and UINT8;
    `integer` to INT32 and UINT16; `bigint` to INT64 and UINT32;
    `numeric(20,0)` to UINT64; `real` and `double precision` to FLOAT32 and
    FLOAT64; `numeric(p,s)` to DECIMAL128; `text` to STRING, LARGE_STRING and
    a string DICTIONARY; `bytea` to BINARY and LARGE_BINARY; `date` to DATE32;
    `time` to TIME32_S, TIME32_MS and TIME64_US; `timestamp` or, with a time
    zone, `timestamptz` to TIMESTAMP_S, _MS and _US; `interval` to
    INTERVAL_MONTH_DAY_NANO (nanoseconds cut to microseconds toward zero).
    Every other type is refused.
  - An append to a table that exists reads its columns from the catalog:
    every frame column must be a table column and every NOT NULL column with
    no default must be in the frame (`DATABASE_COLUMN_MISMATCH`), and every
    frame column must be one komira casts to the table column's type
    (`DATABASE_CAST_FAILED`, before any row): integers to smallint, integer,
    bigint or numeric (each value range-checked), FLOAT32 to real or double
    precision, FLOAT64 to double precision, DECIMAL128 to numeric, a string to
    text, varchar, bpchar, json, jsonb or uuid (a text that is not a UUID is
    refused with its row), binary to bytea, and the date, time and timestamp
    types to their own.
  - One transaction. A failure before `COMMIT` is sent ends a COPY that is open
    with CopyFail, sends `ROLLBACK` and closes the connection; a writer or
    sink dropped before `commit` does the same. The server's refusal of rows
    arrives when the COPY ends, so it is raised by `commit`. A connection lost
    after `COMMIT` was sent is `DATABASE_COMMIT_UNKNOWN`: the writer sends
    `COMMIT` once, never reconnects and never retries.
  - Messages are `<CODE>: write postgres://<host>:<port>/<database>
    table=<schema>.<table>[ column=<c>][ sqlstate=<s>][ tls=require]:
    <reason>`. A server's refusal is mapped by its SQLSTATE (class 23
    `DATABASE_CONSTRAINT_VIOLATED`, naming the constraint and the column the
    server gives; 42501 `DATABASE_PRIVILEGE_DENIED`; 42P07
    `DATABASE_TABLE_EXISTS`; class 22 `DATABASE_CAST_FAILED`; any other
    `DATABASE_SERVER_ERROR`). No message holds a row's value, the server's
    own text, a user or a password.
  - `pg_write_column`, `pg_cast_column` and `pg_encode_rows`
    (postgres_write_types.mojo) are the type plan and the tuples; the SQL is
    `pg_create_table_sql`, `pg_drop_table_sql`, `pg_delete_rows_sql`,
    `pg_table_columns_sql` and `pg_copy_in_sql` (postgres_write_sql.mojo).
- `db_source_postgres_integration` (`integration/`, not in the package) reads
  both kinds against the pinned PostgreSQL server it starts, and holds the
  types and values to the pinned DuckDB's postgres extension over the same
  tables. It runs on the farm by `./buck2 test` of that target, never in
  the pull request's check.
- `postgres_scan_identity_corpus()` lists what makes two scans of a kind
  different, for core's identity audit.
- `postgres_split` is the arithmetic of the splits (`pg_table_split_count`,
  `pg_partition_count`, `pg_partition_cut`, `pg_split_worker_count`) and
  `postgres_sql` their statements (`pg_copy_table_split_sql`,
  `pg_copy_partition_sql`, `pg_set_snapshot_sql`).

## Examples

Bindings are typed and validated; the fingerprint of a table scan is a
function of its params alone, and the credential's name moves the identity but
not the fingerprint:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from arrow.schema import Schema
from db_source import db_binding_fingerprint
from db_source_postgres import (
    postgres_binding_from_params,
    postgres_table_binding,
    postgres_table_kind_id,
)
from scan_source.scan_params import ScanParams

var table = postgres_table_binding(
    "db.example.com", 5432, "crm", "verify-full", "public", "orders",
    "uri.3f9a0c1d2b7e4a51", Schema(),
)
assert_equal(table.name, "postgres://db.example.com:5432/crm table=public.orders")
assert_equal(table.credential, "uri.3f9a0c1d2b7e4a51")

var params = ScanParams()
params.put_str("host", "db.example.com")
params.put_i64("port", 5432)
params.put_str("database", "crm")
params.put_str("tls", "verify-full")
params.put_str("schema", "public")
params.put_str("table", "orders")
assert_equal(
    table.fingerprint, db_binding_fingerprint("komira.postgres.table", params)
)

var other = postgres_table_binding(
    "db.example.com", 5432, "crm", "verify-full", "public", "orders",
    "uri.0000000000000000", Schema(),
)
assert_equal(table.fingerprint, other.fingerprint)
assert_true(table.identity_hash() != other.identity_hash())

# A free-form key such as a connection string is refused by name.
params.put_str("dsn", "postgresql://app:secret@db.example.com/crm")
var message = String("")
try:
    _ = postgres_binding_from_params(postgres_table_kind_id(), params, Schema())
except e:
    message = String(e)
assert_equal(
    message,
    "DATABASE_LOCATION_REFUSED: decode komira.postgres.table: the param 'dsn'"
    " is not defined by this kind",
)
```

An engine registers the erased resolvers with the login source of its session.
A credential the source holds no value for is refused before any connection
is made:

```mojo module
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresScanResolver,
    postgres_query_kind_id,
    postgres_query_resolver,
    postgres_table_kind_id,
    postgres_table_resolver,
)
from scan_source.scan_params import ScanParams
from secret_store import SecretValue


struct SessionLogins(DbLoginSource):
    var sealed: String
    var user: String
    var password: String

    def __init__(
        out self, var sealed: String, var user: String, var password: String
    ):
        self.sealed = sealed^
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.sealed:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


def main() raises:
    var resolver = postgres_table_resolver[SessionLogins, BlockingRuntime[NoopSink]](
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(resolver.kind_id(), postgres_table_kind_id())
    assert_equal(resolver.kind_name(), "komira.postgres.table")
    var query = postgres_query_resolver[SessionLogins, BlockingRuntime[NoopSink]](
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(query.kind_id(), postgres_query_kind_id())
    # The unerased resolver, for a caller that keeps the login source's type.
    var direct = PostgresScanResolver[SessionLogins, BlockingRuntime[NoopSink]](
        True, SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(direct.descriptor().kind_name, "komira.postgres.query")

    var params = ScanParams()
    params.put_str("host", "db.example.com")
    params.put_i64("port", 5432)
    params.put_str("database", "crm")
    params.put_str("tls", "verify-full")
    params.put_str("schema", "public")
    params.put_str("table", "orders")
    var message = String("")
    try:
        _ = resolver.build_binding(params)
    except e:
        message = String(e)
    assert_equal(
        message,
        "CREDENTIAL_UNBOUND: credential= has no sealed value on this session",
    )
```

The statements a scan sends, the names of the refusals, the Arrow shape of a
COPY, and the corpora core's identity audit reads:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_frame import PgCopyBatch
from db_postgres.wire.pg_copy_types import (
    PG_COL_BIGINT,
    PG_COL_VARCHAR,
    PgCopyColumn,
)
from db_source_postgres import (
    POSTGRES_SCAN_MAX_CONNECTIONS,
    pg_batch_to_record_batch,
    pg_columns_schema,
    postgres_location,
    postgres_query_binding,
    postgres_query_descriptor,
    postgres_query_identity_corpus,
    postgres_query_kind_id,
    postgres_scan_identity_corpus,
    postgres_table_descriptor,
    postgres_table_identity_corpus,
)
from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_split import (
    pg_split_worker_count,
    pg_table_split_count,
)
from db_source_postgres.postgres_sql import (
    pg_copy_partition_sql,
    pg_copy_query_sql,
    pg_copy_table_split_sql,
    pg_copy_table_sql,
    pg_probe_table_sql,
    pg_quote_identifier,
    pg_set_snapshot_sql,
)

assert_equal(
    postgres_location("db.example.com", 5432, "crm"),
    "postgres://db.example.com:5432/crm",
)
var query = postgres_query_binding(
    "db.example.com", 5432, "crm", "require", "SELECT id FROM orders",
    "uri.3f9a0c1d2b7e4a51", Schema(),
)
assert_equal(query.kind_id, postgres_query_kind_id())
assert_equal(postgres_query_descriptor().kind_name, "komira.postgres.query")
assert_equal(postgres_table_descriptor().kind_name, "komira.postgres.table")

# Identifiers are quoted, and a quote inside one is doubled.
assert_equal(pg_quote_identifier("my \"t\""), "\"my \"\"t\"\"\"")
assert_equal(
    pg_probe_table_sql("public", "orders"), "SELECT * FROM \"public\".\"orders\""
)
var columns: List[String] = ["id", "total"]
assert_equal(
    pg_copy_table_sql("public", "orders", columns, 10),
    "COPY (SELECT \"id\", \"total\" FROM \"public\".\"orders\" LIMIT 10)"
    " TO STDOUT (FORMAT binary)",
)
assert_equal(
    pg_copy_query_sql("SELECT 1"), "COPY (SELECT 1\n) TO STDOUT (FORMAT binary)"
)
assert_equal(
    pg_copy_query_sql("SELECT 1;"), "COPY (SELECT 1\n) TO STDOUT (FORMAT binary)"
)

# A table of more than 1000 pages is cut into ctid ranges; a query on an
# integer column into ranges of it; every split imports one snapshot.
assert_equal(pg_table_split_count("r", Int64(2500)), 3)
assert_equal(pg_table_split_count("v", Int64(2500)), 1)
assert_equal(
    pg_copy_table_split_sql("public", "orders", columns, 1000, 2000),
    "COPY (SELECT \"id\", \"total\" FROM \"public\".\"orders\" WHERE"
    " ctid >= '(1000,0)' AND ctid < '(2000,0)') TO STDOUT (FORMAT binary)",
)
assert_equal(
    pg_copy_partition_sql("SELECT id FROM orders", "id", 1, 9, 3, 2),
    "COPY (SELECT * FROM (SELECT id FROM orders\n) AS p WHERE \"id\" >= 7)"
    " TO STDOUT (FORMAT binary)",
)
assert_equal(
    pg_set_snapshot_sql("00000003-0000001B-1"),
    "SET TRANSACTION SNAPSHOT '00000003-0000001B-1'",
)
assert_equal(pg_split_worker_count(20, POSTGRES_SCAN_MAX_CONNECTIONS), 8)

# A server's own text never reaches a message: only its SQLSTATE does.
var site = PgSite.of("db.example.com", 5432, "crm", PgTlsMode.require())
var text = String("PgError[FATAL 28P01]: password authentication failed")
assert_equal(pg_sqlstate_of(text), "28P01")
assert_equal(
    String(pg_remap_error(text, site, "connect", "uri.3f9a0c1d2b7e4a51")),
    "DATABASE_AUTH_FAILED: connect postgres://db.example.com:5432/crm"
    " sqlstate=28P01 tls=require credential=uri.3f9a0c1d2b7e4a51",
)

# One COPY row of a bigint and a text column, as Arrow.
var copy_columns = List[PgCopyColumn]()
copy_columns.append(PgCopyColumn("id", 20, PG_COL_BIGINT))
copy_columns.append(PgCopyColumn("name", 25, PG_COL_VARCHAR))
var schema = pg_columns_schema(copy_columns)
assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
assert_true(schema.field_arrow_type(1) == ArrowType.STRING)
var rows = PgCopyBatch(2)
rows.push_int(7)
var name = String("ada")
rows.push_bytes(name.as_bytes())
var batch = pg_batch_to_record_batch(rows, copy_columns)
assert_equal(batch.num_rows(), 1)
assert_equal(batch.column_as_primitive[DType.int64](0).get(0), Int64(7))

# One corpus per kind, table first.
var corpora = postgres_scan_identity_corpus()
assert_equal(len(corpora), 2)
assert_equal(corpora[0].num_entries(), postgres_table_identity_corpus().num_entries())
assert_equal(corpora[1].num_entries(), postgres_query_identity_corpus().num_entries())
```

A write is refused before any connection when the frame or the names cannot be
written, and its login is asked for only after that. The type a CREATE gives a
column, and the tuples of a batch, come from the type plan:

```mojo module
from std.sys.info import CompilationTarget
from std.testing import assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db_postgres.wire.pg_config import PgTlsMode
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresTableWriter,
    PostgresWriteTarget,
)
from db_source_postgres.postgres_write_sql import (
    pg_copy_in_sql,
    pg_create_table_sql,
    pg_delete_rows_sql,
    pg_drop_table_sql,
)
from db_source_postgres.postgres_write_types import PgWriteColumn, pg_write_column
from plan_wire import DATABASE_WRITE_CREATE


struct NoLogins(DbLoginSource):
    """A login source that holds no value."""

    def __init__(out self):
        pass

    def login(self, credential: String, location: String) raises -> DbLogin:
        raise Error("CREDENTIAL_UNBOUND: credential=" + credential)


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def main() raises:
    var columns = List[PgWriteColumn]()
    columns.append(pg_write_column("id", ArrowType.INT64, False, 0, 0).value().copy())
    columns.append(pg_write_column("price", ArrowType.DECIMAL128, False, 12, 2).value().copy())
    assert_equal(
        pg_create_table_sql("public", "orders", columns),
        'CREATE TABLE "public"."orders" ("id" bigint, "price" numeric(12,2))',
    )
    assert_equal(
        Bool(pg_write_column("t", ArrowType.TIMESTAMP_NS, False, 0, 0)), False
    )
    assert_equal(pg_drop_table_sql("public", "orders"), 'DROP TABLE IF EXISTS "public"."orders"')
    assert_equal(pg_delete_rows_sql("", "orders"), 'DELETE FROM "orders"')
    assert_equal(
        pg_copy_in_sql("public", "orders", [String("id"), String("price")]),
        'COPY "public"."orders" ("id", "price") FROM STDIN (FORMAT binary)',
    )

    var target = PostgresWriteTarget(
        "db.example.com", UInt16(5432), "crm", PgTlsMode.verify_full(),
        "public", "orders", "uri.3f9a0c1d2b7e4a51",
    )
    assert_equal(
        target.location(), "postgres://db.example.com:5432/crm table=public.orders"
    )
    var frame = SchemaBuilder()
    frame.add_field(Field("id", ArrowType.INT64, True))
    frame.add_field(Field("id", ArrowType.STRING, True))
    var message = String("")
    try:
        _ = PostgresTableWriter[NoLogins, BlockingRuntime[NoopSink]].begin(
            NoLogins(),
            target,
            DATABASE_WRITE_CREATE,
            frame.build(),
            _reactor(),
        )
    except e:
        message = String(e)
    assert_equal(
        message,
        "DATABASE_LOCATION_REFUSED: write postgres://db.example.com:5432/crm"
        " table=public.orders column=id: the frame has two columns of this name",
    )
```

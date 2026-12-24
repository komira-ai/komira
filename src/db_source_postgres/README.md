# db_source_postgres

The two Postgres scan kinds: `komira.postgres.table` (every row of a table) and
`komira.postgres.query` (the result of one statement). A scan is a
`ScanBinding` whose params are typed, never a connection string: `host`,
`port` (an int64 from 1 to 65535), `database`, `tls` (`verify-full` or
`require`), then `schema` and `table`, or `query` (the database's own SQL,
read as written). A param no kind defines is refused by name, and so is an
`arg.<i>`: a Postgres query has no bound values. The kind ids are 2748951071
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
  credential, columns)` and `postgres_binding_from_params(kind_id, params,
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
- `postgres_table_resolver(logins)` and `postgres_query_resolver(logins)` are
  the erased resolvers an engine registers.
  - The probe (`PostgresScanResolver.learn_binding(params, credential)`;
    `build_binding(params)` is the same with no credential, because the trait
    passes the params alone) connects, logs in with SCRAM-SHA-256 over TLS and
    sends Parse and Describe of `SELECT * FROM "<schema>"."<table>"` (or the
    query as written). It sends no BEGIN and no COPY, and reads no row. It
    returns the binding with the columns the server has.
  - `open_scan(request)` connects, opens `BEGIN ISOLATION LEVEL REPEATABLE READ
    READ ONLY`, describes again and compares the columns with the binding's
    (`DATABASE_SCHEMA_CHANGED` otherwise), runs one binary
    `COPY (...) TO STDOUT (FORMAT binary)`, converts the rows to Arrow batches
    of `POSTGRES_SCAN_BATCH_ROWS`, COMMITs and closes. A table scan reads
    only the projected columns, in the projection's order, and stops at the
    request's row limit (`LIMIT n`); a query scan reads the query inside
    `COPY (<query>` and a newline `)` and ignores both, leaving out one
    final `;` (and the spaces after it), which Postgres refuses inside the
    parentheses. One open is one transaction and one split. A binding of the
    other kind is refused (`SCAN_RESOLVER_FOREIGN_KIND`).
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
- `postgres_scan_identity_corpus()` lists what makes two scans of a kind
  different, for core's identity audit.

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
    var resolver = postgres_table_resolver(
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(resolver.kind_id(), postgres_table_kind_id())
    assert_equal(resolver.kind_name(), "komira.postgres.table")
    var query = postgres_query_resolver(
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(query.kind_id(), postgres_query_kind_id())
    # The unerased resolver, for a caller that keeps the login source's type.
    var direct = PostgresScanResolver[SessionLogins](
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
from db_source_postgres.postgres_sql import (
    pg_copy_query_sql,
    pg_copy_table_sql,
    pg_probe_table_sql,
    pg_quote_identifier,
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

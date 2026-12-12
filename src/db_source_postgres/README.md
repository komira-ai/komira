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
- `PgLoginSource` is the seam to the sealed values: `login(credential,
  location)` returns a `PgLogin` (a `user` and a `password` as a `SecretValue`).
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
    `COPY (<query>` and a newline `)` and ignores both. One open is one
    transaction and one split. A binding of the other kind is refused
    (`SCAN_RESOLVER_FOREIGN_KIND`).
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
  timestamp[us] and timestamp[us, UTC], every column nullable.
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

from db_source_postgres import (
    PgLogin,
    PgLoginSource,
    postgres_table_kind_id,
    postgres_table_resolver,
)
from scan_source.scan_params import ScanParams
from secret_store import SecretValue


struct SessionLogins(PgLoginSource):
    var sealed: String
    var user: String
    var password: String

    def __init__(
        out self, var sealed: String, var user: String, var password: String
    ):
        self.sealed = sealed^
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> PgLogin:
        if credential != self.sealed:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return PgLogin(self.user.copy(), SecretValue.from_string(self.password))


def main() raises:
    var resolver = postgres_table_resolver(
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(resolver.kind_id(), postgres_table_kind_id())
    assert_equal(resolver.kind_name(), "komira.postgres.table")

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

# db_source_mysql

The two MySQL scan kinds, read over the MySQL client/server protocol: `komira.mysql.table` (every row of a table) and
`komira.mysql.query` (the result of one statement). A scan is a `ScanBinding`
whose params are typed, never a connection string: `host`, `port` (an int64
from 1 to 65535), `database`, `tls` (always `verify-full`: a MySQL read never
skips the certificate check), then `table`, or `query` (the database's own SQL,
read as written). A table is a table of the connection's own database, so
there is no schema param. A param no kind defines is refused by name, and so is
an `arg.<i>`: a MySQL query has no bound values. The four partition keys are
refused as `DATABASE_PARTITION_UNSUPPORTED`: a MySQL read is one split,
because MySQL cannot share one snapshot between connections. The kind ids are
380568586 (table) and 4052395834 (query).

The binding carries the NAME of the credential the session sealed the user and
password under (`ScanBinding.credential`, the plan's `access.credential`). It
never carries a user, a password or a connection string. The name moves the
binding's identity and is not in its fingerprint, which is
`db_source.db_binding_fingerprint` over the params.

The name is a digest of `mysql://<user>@<host>:<port>/<database>` (the Python
SDK's `uri.<16 hex>`), with no password in it. Two connection strings with the
same user, host, port and database but two passwords name one credential, and
the password sealed later is the session's value for both.

- `mysql_table_binding(host, port, database, tls, table, credential, columns)`,
  `mysql_query_binding(host, port, database, tls, query, credential, columns)`
  and `mysql_binding_from_params(kind_id, params, columns, credential)` build
  the binding. They validate (unknown key, partition key, wrong type, a host
  or database `check_server_location` refuses, a port outside 1 to 65535, a
  `tls` that is not `verify-full`, an empty `table` or `query`) and keep the
  params canonical. `columns` is the learned schema, empty only before the
  probe. A binding's name is `mysql://<host>:<port>/<database> table=<table>`
  or `mysql://<host>:<port>/<database> query`, an IPv6 host in brackets.
- `mysql_table_descriptor()` and `mysql_query_descriptor()` are the kinds as
  the optimizer sees it: the conjunctive-comparison gate, columnar, no
  snapshot token.
- `mysql_table_resolver(logins)` and `mysql_query_resolver(logins)` are the
  erased resolvers an engine registers (`DbLoginSource` is db_source's seam to
  the sealed values). `MysqlScanResolver[L](query, logins, trust_pem,
  pushdown)` is the unerased one; `trust_pem` names the only roots the server's
  certificate may chain to (the system's otherwise), and `pushdown=False`
  writes no WHERE and no LIMIT. Every connection is driven on the reactor
  the caller passes; the resolver starts no runtime of its own.
  - The probe (`learn_binding(params, credential, reactor)`) connects, logs
    in over verified TLS with caching_sha2_password, sets the session
    (`NO_BACKSLASH_ESCAPES` added to `sql_mode`, time zone `+00:00`) and
    learns the columns: a table's from `information_schema.TABLES` and
    `information_schema.COLUMNS`, a query's from COM_STMT_PREPARE of the text
    as written, which is closed and never executed. It opens no transaction and
    reads no row.
  - A table that is not there is `DATABASE_TABLE_NOT_FOUND`, a name that
    matches more than one table is `DATABASE_TABLE_AMBIGUOUS`, a table of an
    engine other than InnoDB is `DATABASE_SNAPSHOT_UNAVAILABLE` (a view is
    read), and a statement with no columns is `DATABASE_QUERY_NOT_ONE_RESULT`.
  - `build_binding(params)` has neither a credential nor a reactor: it checks
    the params, asks the login source for the login of no name (which a
    session's source refuses with its own message), and otherwise refuses
    with `CREDENTIAL_UNBOUND`; nothing connects.
  - `open_scan(request, reactor)` connects, runs `SET TRANSACTION ISOLATION
    LEVEL REPEATABLE READ` and `START TRANSACTION WITH CONSISTENT SNAPSHOT,
    READ ONLY`, learns a table's columns again and compares them with the binding's
    (`DATABASE_SCHEMA_CHANGED` otherwise; a query's own column definitions are
    compared the same way), reads, runs `COMMIT` and `COM_QUIT`. A table's
    FLOAT column is selected as `CAST(<column> AS DOUBLE)`: the text resultset
    writes a FLOAT rounded to 6 significant digits and a DOUBLE whole, so the
    value read is the column's. Rows come as
    Arrow batches of `MYSQL_SCAN_BATCH_ROWS`. One open is one connection, one
    transaction and one split. A table scan reads only the projected columns,
    in the projection's order; a query scan reads the query as written and
    uses neither the projection, the predicate nor the limit. A binding of
    the other kind is refused (`SCAN_RESOLVER_FOREIGN_KIND`).
  - Pushdown (`mysql_pushed_conditions`): a conjunct of the request's
    predicate that compares a plain column with a literal of the column's
    type (`=`, `<>`, `<`, `<=`, `>`, `>=`, either side) or tests it `IN` a
    list of such literals becomes a WHERE condition: integers, decimals,
    booleans (1 or 0), dates (`DATE '...'`), timestamps (`TIMESTAMP '...'`)
    and text. On a text column `=` and `IN` are written under every collation;
    `<>` and the ranges only when the column's collation is
    `utf8mb4_0900_bin`. Floats, binary columns, NULL and float literals, OR,
    NOT and arithmetic are not written. The request's row limit is written as
    `LIMIT n` only when the request has no predicate. The engine keeps its
    whole filter above the scan either way.
  - The query is trusted SQL. It runs as written in a read-only transaction
    that refuses writes to tables but is no sandbox: a function the login may
    call still runs, so a query belongs in a scan only when its author is
    trusted with the login.
  - One open reads the whole result into memory, as Arrow batches, before it
    returns them; a result larger than memory is not streamed.
  - The password is revealed only to the connect. Every refusal is raised
    without a password, a user name, the server's own text or a row value.
- `mysql_column_from_information_schema` and `mysql_column_from_definition`
  are the type table: boolean (`tinyint(1)`, `bit(1)`), int8 to int64 and
  uint8 to uint64 (MEDIUMINT is 32 bits), float32, float64, decimal128(p, s)
  with p up to 38, string, binary, date32, timestamp[us] (DATETIME, and
  TIMESTAMP, whose value is the UTC time: the session's zone is UTC) and int32
  (YEAR), every column nullable, as DuckDB's mysql extension types them. JSON,
  TIME, ENUM, SET, `bit(n)` above 1, a wider decimal, spatial and every other
  type is `DATABASE_TYPE_UNSUPPORTED`, by name, and so is a FLOAT in a query's
  result, which MySQL sends rounded (the query can cast it to DOUBLE).
- `MysqlRowReader` turns text rows into RecordBatches. A zero or incomplete
  date, or a BOOLEAN value that is not 0 or 1, is
  `DATABASE_VALUE_UNREPRESENTABLE`; a text that is not of its type's shape is
  `STORAGE_MALFORMED`; each names the column and the row.
- `db_source_mysql_integration` (`integration/`, not in the package) reads
  both kinds against the pinned MySQL server it starts, and holds the types
  and values to the pinned DuckDB's mysql extension over the same tables. It
  runs on the farm by `./buck2 test` of that target, never in the pull
  request's check.
- `mysql_scan_identity_corpus()` lists what makes two scans of a kind
  different, for core's identity audit.

## Examples

Bindings are typed and validated; the fingerprint of a table scan is a
function of its params alone, and the credential's name moves the identity but
not the fingerprint:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from arrow.schema import Schema
from db_source import db_binding_fingerprint
from db_source_mysql import (
    mysql_binding_from_params,
    mysql_table_binding,
    mysql_table_kind_id,
)
from scan_source.scan_params import ScanParams

var table = mysql_table_binding(
    "db.example.com", 3306, "crm", "verify-full", "orders",
    "uri.3f9a0c1d2b7e4a51", Schema(),
)
assert_equal(table.name, "mysql://db.example.com:3306/crm table=orders")
assert_equal(table.credential, "uri.3f9a0c1d2b7e4a51")

var params = ScanParams()
params.put_str("host", "db.example.com")
params.put_i64("port", 3306)
params.put_str("database", "crm")
params.put_str("tls", "verify-full")
params.put_str("table", "orders")
assert_equal(
    table.fingerprint, db_binding_fingerprint("komira.mysql.table", params)
)

var other = mysql_table_binding(
    "db.example.com", 3306, "crm", "verify-full", "orders",
    "uri.0000000000000000", Schema(),
)
assert_equal(table.fingerprint, other.fingerprint)
assert_true(table.identity_hash() != other.identity_hash())

# A partition key is refused: a MySQL read is one split.
params.put_str("partition_column", "id")
var message = String("")
try:
    _ = mysql_binding_from_params(mysql_table_kind_id(), params, Schema())
except e:
    message = String(e)
assert_equal(
    message,
    "DATABASE_PARTITION_UNSUPPORTED: decode komira.mysql.table: the param"
    " 'partition_column' splits a read, and a MySQL read is one split: MySQL"
    " cannot share one snapshot between connections",
)
```

An engine registers the erased resolvers with the login source of its session.
A credential the source holds no value for is refused before any connection
is made:

```mojo module
from std.testing import assert_equal

from db_source import DbLogin, DbLoginSource
from db_source_mysql import (
    MysqlScanResolver,
    mysql_query_kind_id,
    mysql_query_resolver,
    mysql_table_kind_id,
    mysql_table_resolver,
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
    var resolver = mysql_table_resolver(
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(resolver.kind_id(), mysql_table_kind_id())
    assert_equal(resolver.kind_name(), "komira.mysql.table")
    var query = mysql_query_resolver(
        SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(query.kind_id(), mysql_query_kind_id())
    # The unerased resolver, for a caller that keeps the login source's type.
    var direct = MysqlScanResolver[SessionLogins](
        True, SessionLogins("uri.3f9a0c1d2b7e4a51", "app", "secret")
    )
    assert_equal(direct.descriptor().kind_name, "komira.mysql.query")

    var params = ScanParams()
    params.put_str("host", "db.example.com")
    params.put_i64("port", 3306)
    params.put_str("database", "crm")
    params.put_str("tls", "verify-full")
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

The statements a scan sends, and what a request's filter becomes:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from arrow.arrow_types import ArrowType
from db_source_mysql import (
    MysqlColumnInfo,
    my_quote_identifier,
    my_quote_literal,
    my_select_sql,
    my_tables_sql,
    mysql_column_from_information_schema,
    mysql_columns_schema,
    mysql_location,
    mysql_pushed_conditions,
)
from db_source_mysql.mysql_types import MY_COL_STRING
from plan_expr.expr import BIN_GE, Expr
from plan_expr.scalar_value import ScalarValue

assert_equal(mysql_location("::1", 3306, "shop"), "mysql://[::1]:3306/shop")

# Names are in backticks and strings in single quotes, each doubled inside.
assert_equal(my_quote_identifier("my`t"), "`my``t`")
assert_equal(my_quote_literal("o'brien"), "'o''brien'")
assert_equal(
    my_tables_sql("orders"),
    "SELECT TABLE_NAME, TABLE_TYPE, ENGINE FROM information_schema.TABLES"
    " WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'orders'",
)

# A column from information_schema, and the Arrow schema of the columns.
var columns = List[MysqlColumnInfo]()
columns.append(
    mysql_column_from_information_schema(
        "mysql://db.example.com:3306/crm table=orders",
        "id", "bigint", "bigint unsigned", -1, -1, "",
    )
)
columns.append(MysqlColumnInfo("note", MY_COL_STRING, 0, 0, "utf8mb4_0900_ai_ci"))
var schema = mysql_columns_schema(columns)
assert_true(schema.field_arrow_type(0) == ArrowType.UINT64)
assert_true(schema.field_arrow_type(1) == ArrowType.STRING)

# A filter on `id` is written; the LIMIT goes with it only without a filter.
var predicate = Expr.binary(
    BIN_GE, Expr.col_ref("id"), Expr.literal(ScalarValue.from_int(10))
)
var conditions = mysql_pushed_conditions(columns, predicate)
assert_equal(len(conditions), 1)
assert_equal(conditions[0], "`id` >= 10")
var names: List[String] = ["id", "note"]
assert_equal(
    my_select_sql("orders", names, conditions, -1),
    "SELECT `id`, `note` FROM `orders` WHERE `id` >= 10",
)
assert_equal(
    my_select_sql("orders", names, List[String](), 5),
    "SELECT `id`, `note` FROM `orders` LIMIT 5",
)
```

Text rows become a RecordBatch over the columns; a value komira has no
value for is refused, naming the column and the row and never the value:

```mojo module
from std.testing import assert_equal, assert_false, assert_true

from db_source_mysql import MysqlColumnInfo, MysqlRowReader
from db_source_mysql.mysql_types import MY_COL_DATE, MY_COL_INT64
from mysql_wire import MysqlTextRow
from mysql_wire.packets import parse_text_row


def text_row(values: List[String]) raises -> MysqlTextRow:
    """A text row as the server sends it: each value a length-encoded
    string, and "NULL" the byte 0xFB."""
    var out = List[UInt8]()
    for i in range(len(values)):
        if values[i] == "NULL":
            out.append(UInt8(0xFB))
            continue
        var b = values[i].as_bytes()
        out.append(UInt8(len(b)))
        for k in range(len(b)):
            out.append(b[k])
    return parse_text_row(out^, len(values))


def main() raises:
    var where = String("mysql://db.example.com:3306/crm table=orders")
    var columns = List[MysqlColumnInfo]()
    columns.append(MysqlColumnInfo("id", MY_COL_INT64, 0, 0))
    columns.append(MysqlColumnInfo("placed", MY_COL_DATE, 0, 0))
    var reader = MysqlRowReader(where.copy(), columns.copy())
    var first: List[String] = ["7", "2026-10-01"]
    var second: List[String] = ["8", "NULL"]
    reader.append(text_row(first))
    reader.append(text_row(second))
    assert_equal(reader.rows(), 2)
    var batch = reader.take()
    assert_equal(batch.num_rows(), 2)
    assert_false(batch.column_at(1).is_null_at(0))
    assert_true(batch.column_at(1).is_null_at(1))
    assert_equal(reader.rows(), 0)

    var zero = MysqlRowReader(where.copy(), columns.copy())
    var message = String()
    try:
        var bad: List[String] = ["9", "0000-00-00"]
        zero.append(text_row(bad))
    except e:
        message = String(e)
    assert_equal(
        message,
        "DATABASE_VALUE_UNREPRESENTABLE: read mysql://db.example.com:3306/crm"
        " table=orders column=placed row=1: a zero or incomplete date, which"
        " komira has no value for",
    )
```

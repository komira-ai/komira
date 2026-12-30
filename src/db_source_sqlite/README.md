# db_source_sqlite

The two SQLite scan kinds: `komira.sqlite.table` (every row of a table) and
`komira.sqlite.query` (the result of one statement). A scan is a `ScanBinding`
whose params are typed, never a connection string: `path` (a file path, not a
`file:` URI), then `table`, or `query` and its bound values `arg.0`, `arg.1`,
... (an int64, float64, bool, string, or bytes as lowercase hex). A query read
split on an integer column (polars' `partition_on`) also carries
`partition_column` and `partition_num`, and `partition_lo` and `partition_hi`
when a range places the cut points: they come together or not at all, and the
table kind defines none of them. A param no kind defines is refused by name.
The kind ids are 238064540 (table) and 1131527260 (query).

- `sqlite_table_binding(path, table, schema)`,
  `sqlite_query_binding(path, query, args, schema, partition=None)` and
  `sqlite_binding_from_params(kind_id, params, schema)` build the binding.
  They validate (unknown key, wrong type, a `file:` or empty path, an empty
  table or query, a gap in the `arg.<i>` keys, a uint64 value, bytes that are
  not hex), keep the params canonical, and set the fingerprint to
  `db_source.db_binding_fingerprint`: every param is in it. The schema is the
  learned columns, empty only in the zero-row probe that learns them.
- `sqlite_table_descriptor()` and `sqlite_query_descriptor()` are the kinds as
  the optimizer sees them: the conjunctive-comparison gate (the engine keeps
  the whole filter above the scan), columnar, no snapshot token.
- `sqlite_table_resolver(busy_timeout_ms)` and
  `sqlite_query_resolver(busy_timeout_ms)` are the erased resolvers an engine
  registers (`SQLITE_BUSY_TIMEOUT_MS` is the product value, 5000).
  `build_binding(params)` opens the file read-only, prepares the statement
  without stepping it, and returns the binding with the columns the file has.
  `open_scan(request, reactor)` reads: a table scan reads only the projected columns,
  a query scan reads every column (in the ranges of its partition, through
  `db_sqlite.SqlitePartition`, when it has one), the request's row limit stops
  the read when it has no predicate (Pushdown), and the database's columns now
  must be the binding's (`DATABASE_SCHEMA_CHANGED` otherwise). One open is one statement, or one
  read transaction over the ranges' statements, so its batches show the
  database at one moment, and it holds no lock once it returns. A build of a
  partitioned query refuses a column that is not an integer column of the
  result (`DATABASE_PARTITION_UNSUPPORTED`). A binding of the other
  kind is refused (`SCAN_RESOLVER_FOREIGN_KIND`).
- Pushdown (docs/design/database_source.md, "Pushdown"):
  a table scan writes into its SELECT's WHERE each conjunct of the request's
  predicate that keeps exactly the rows komira's filter keeps (a column
  against a literal of its type, or an IN list, on an INTEGER or TEXT column;
  a text comparison under `COLLATE BINARY`, a text range only in a UTF-8
  file), with every value bound to a `?n`; the engine applies the whole filter
  again above the scan. A request with no predicate writes its row limit as
  `LIMIT n` (a query scan stops stepping there instead), and a request with a
  predicate reads past it, since the rows the database would stop at may be
  ones the filter drops. Nothing is pushed into a query scan's text. `SqliteScanResolver(query, busy_timeout_ms,
  pushdown=False)` pushes neither, and `remote_sql(request)` is the text of
  the statement `open_scan(request, reactor)` runs.
- `sqlite_scan_identity_corpus()` lists what makes two scans of a kind
  different, for core's identity audit.
- `SqliteTableSink(path, table, mode, busy_timeout_ms)` is the write side: a
  table of a SQLite file as a `scan_source.sink.Sink`. `init_sink(schema)`
  begins `db_sqlite.SqliteTableWriter` (its checks, then the file and one
  transaction), `accept_batch` appends every row of a batch, `finish` commits
  and `rows()` then gives the rows written. A sink dropped before `finish`, or
  after one of its calls refused, rolls the write back and removes a file the
  write created. Every refusal is the writer's own message.

## Examples

Bindings are typed and validated; the fingerprint of a table scan is a
function of its params alone:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from arrow.schema import Schema
from db_source import db_arg_key
from db_source_sqlite import (
    sqlite_binding_from_params,
    sqlite_query_binding,
    sqlite_table_binding,
    sqlite_table_kind_id,
)
from db_sqlite import SqlitePartition
from scan_source.scan_params import ParamValue, ScanParams

var table = sqlite_table_binding("/data/shop.db", "orders", Schema())
assert_equal(table.name, "sqlite:/data/shop.db table=orders")
assert_equal(table.fingerprint, UInt64(10332199026015634786))

var args = List[ParamValue]()
args.append(ParamValue.of_i64(1000))
args.append(ParamValue.of_bytes("00ff"))
var query = sqlite_query_binding(
    "/data/shop.db", "SELECT id FROM orders WHERE cents > ? AND tag = ?", args, Schema()
)
assert_equal(query.name, "sqlite:/data/shop.db query")
assert_equal(query.params.get_i64(db_arg_key(0)), Int64(1000))

# A query read in 4 ranges of its integer column `id`.
var split = sqlite_query_binding(
    "/data/shop.db", "SELECT id FROM orders", List[ParamValue](), Schema(),
    Optional(SqlitePartition("id", 4)),
)
assert_equal(split.params.get_str("partition_column"), "id")
assert_equal(split.fingerprint, UInt64(14423190457570933521))

# A free-form key such as a connection string is refused by name.
var params = ScanParams()
params.put_str("path", "/data/shop.db")
params.put_str("table", "orders")
params.put_str("dsn", "sqlite:///shop.db")
var message = String("")
try:
    _ = sqlite_binding_from_params(sqlite_table_kind_id(), params, Schema())
except e:
    message = String(e)
assert_equal(
    message,
    "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param 'dsn' is"
    " not defined by this kind",
)
```

Learn a table's columns, then read it with a projection and a row limit, the way
an engine does:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import sqlite_table_resolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.scan_params import ScanParams

comptime RT = BlockingRuntime[NoopSink]

var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var path = mkdtemp() + "/shop.db"
var db = SqliteDatabase(path)
_ = db.execute[RT](
    reactor, "CREATE TABLE orders (id INTEGER, region TEXT, cents REAL)", List[DbValue]()
)
_ = db.execute[RT](
    reactor,
    "INSERT INTO orders VALUES (1, 'eu', 10.5), (2, 'us', 20.5), (3, 'eu', 30.5)",
    List[DbValue](),
)

var resolver = sqlite_table_resolver(5000)
var params = ScanParams()
params.put_str("path", path)
params.put_str("table", "orders")
var binding = resolver.build_binding(params)
assert_equal(binding.schema.num_columns(), 3)
assert_true(binding.schema.field_arrow_type(2) == ArrowType.FLOAT64)

var projection: List[String] = ["cents", "id"]
var opened = resolver.open_scan(
    ScanRequest(binding^, Optional(projection^), None, Int64(2)), reactor
)
assert_equal(opened.num_rows(), 2)
ref batch = opened.batches[][0]
assert_equal(batch.schema.field_name(0), "cents")
assert_equal(batch.column_at(1).as_primitive[DType.int64]().get(1), Int64(2))
```

A query binds its values in order; here an int64 and a string:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source import db_arg_key
from db_source_sqlite import sqlite_query_resolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.scan_params import ParamValue, ScanParams

comptime RT = BlockingRuntime[NoopSink]

var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var path = mkdtemp() + "/shop.db"
var db = SqliteDatabase(path)
_ = db.execute[RT](
    reactor, "CREATE TABLE orders (id INTEGER, region TEXT, cents INTEGER)", List[DbValue]()
)
_ = db.execute[RT](
    reactor,
    "INSERT INTO orders VALUES (1, 'eu', 500), (2, 'us', 1500), (3, 'eu', 2500)",
    List[DbValue](),
)

var params = ScanParams()
params.put_str("path", path)
params.put_str("query", "SELECT id FROM orders WHERE cents > ? AND region = ?")
params.put_i64(db_arg_key(0), Int64(1000))
params.put_str(db_arg_key(1), "eu")
var resolver = sqlite_query_resolver(5000)
var opened = resolver.open_scan(
    ScanRequest(resolver.build_binding(params)), reactor
)
assert_equal(opened.num_rows(), 1)
assert_equal(opened.batches[][0].column_at(0).as_primitive[DType.int64]().get(0), Int64(3))
```

A filter on a table scan is written into the SELECT the database runs; the
float conjunct is left to komira, which applies the whole filter again:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import SqliteScanResolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ScanRequest
from plan_expr.expr import BIN_AND, BIN_EQ, BIN_GT, Expr
from plan_expr.scalar_value import ScalarValue
from scan_source.scan_params import ScanParams

comptime RT = BlockingRuntime[NoopSink]

var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var path = mkdtemp() + "/shop.db"
var db = SqliteDatabase(path)
_ = db.execute[RT](
    reactor, "CREATE TABLE orders (id INTEGER, region TEXT, cents REAL)", List[DbValue]()
)
_ = db.execute[RT](
    reactor,
    "INSERT INTO orders VALUES (1, 'eu', 10.5), (2, 'us', 20.5), (3, 'eu', 30.5)",
    List[DbValue](),
)

var resolver = SqliteScanResolver(False, 5000)
var params = ScanParams()
params.put_str("path", path)
params.put_str("table", "orders")
var binding = resolver.build_binding(params)
var predicate = Expr.binary(
    BIN_AND,
    Expr.binary(BIN_EQ, Expr.col_ref("region"), Expr.literal(ScalarValue.from_string("eu"))),
    Expr.binary(BIN_GT, Expr.col_ref("cents"), Expr.literal(ScalarValue.from_float(20.0))),
)
var request = ScanRequest(binding^, None, Optional(predicate^))
assert_equal(
    resolver.remote_sql(request),
    'SELECT * FROM "orders" WHERE "region" COLLATE BINARY = ?1',
)
assert_equal(resolver.open_scan(request, reactor).num_rows(), 2)
```

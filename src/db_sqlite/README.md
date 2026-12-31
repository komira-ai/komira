# db_sqlite

The SQLite driver for `db`. `SqliteDatabase` opens one connection to a
database file, or to an in-process `":memory:"` database, over libsqlite3,
which is built from source and linked statically. It conforms to
`db`'s `SqlDatabase` trait: `execute` (returns the number of rows
changed), `query` / `query_opt` / `query_one` (return `DbRows` / `DbRow`), the
nine structured operations (`get_by_key`, `put`, `delete_by_key`,
`query_rows`, `query_rows_locked`, `conditional_update`, `delete_where`,
`create_if_absent`, `create_if_absent_composite`, `claim_rows`), and
transactions (`begin` issues `BEGIN IMMEDIATE`, then `commit` or `rollback`).
`arm_for_concurrent_use` sets the busy timeout for connections that share a
file.

Placeholders are `?1`, `?2`, ... (`SqliteDatabase.placeholder(i)`); the
structured operations render their SQL through `db`'s shared
`render_*`. Calls are synchronous FFI: the reactor argument every method takes
is there for the trait's sake and is not used. A result cell's logical type
follows SQLite's storage class: an INTEGER reads back as int8, a 16-byte BLOB
as a UUID, any other BLOB as bytes, and TEXT and REAL as text.

`SqliteTableReader` reads a table, or one query's result, into Arrow record
batches. It opens the file read-only: never `CREATE`, so a missing file is
`STORAGE_NOT_FOUND` and is not created, and never as a URI, so a path that
starts with `file:` is refused (`DATABASE_LOCATION_REFUSED`). Each column's
type comes from its declared type: one containing `INT` reads as int64; `CHAR`,
`CLOB` or `TEXT` as utf8; `BLOB` or none as binary; `REAL`, `FLOA`, `DOUB`,
`DEC` or `NUM` as float64; `DATE` (and not `TIME`) as date32; `TIME` as
timestamp[us]; `BOOL` as bool; anything else as utf8. The first match wins. A
value whose storage class its column does not take is refused by name
(`DATABASE_VALUE_TYPE_MISMATCH`), and so is a DATE or TIMESTAMP text it cannot
read (`DATABASE_VALUE_UNREPRESENTABLE`). SQLite stores a boolean as the integer
0 or 1, so a BOOLEAN column reads 0 as false and 1 as true; any other integer
is `DATABASE_VALUE_UNREPRESENTABLE` and any other storage class (a text such as
`'true'`) `DATABASE_VALUE_TYPE_MISMATCH`, each naming the column and the row.
`SqliteDatabase` binds a bool as the text `'true'` or `'false'`, so a BOOLEAN
column it wrote is refused by this reader. Unlike `SqliteDatabase`, it reads a
16-byte BLOB as bytes, not as a UUID. `columns=` (a table only) reads just the
listed columns, in the given order; a name that is not a column of the table is
`DATABASE_SCHEMA_CHANGED`. `args=` binds a list of `SqliteArg` values
(`integer`, `real`, `text`, `blob`) to `?1`, `?2`, ... of a query, and a count
that is not the statement's parameter count is `DATABASE_SERVER_ERROR`.
`limit=` reads at most that many rows, written into a table read's SELECT as
`LIMIT n`; 0 never steps the statement. `where=` (a table only) is a list of
`SqliteCondition`s (`compare(column, SQLITE_OP_*, value)` or
`one_of(column, values)`); the read writes into its WHERE the ones that keep
exactly the rows komira's own filter keeps, each value bound to a `?n`, and
leaves out the rest: an INTEGER value on a column with INTEGER affinity, or a
TEXT value on a column with TEXT affinity compared under `COLLATE BINARY`
(byte order, whatever the column's own collation), a text range only in a
UTF-8 file, and nothing into a view or a virtual table. `sql()` is a table
read's SELECT, or the query as given (sqlite_condition.mojo has the whole
rule).
`partition=` (a query only) takes a `SqlitePartition(column, num, lo=, hi=)`
and reads the query in ranges of that integer column, `SELECT * FROM (<query>)
AS p WHERE <range>` one after another on the reader's one connection, inside
one read transaction; without `lo` and `hi` the column's MIN and MAX, read
first in that transaction, place the cuts. The first range also reads NULLs,
and the first and last are open-ended, so the ranges are exactly the query's
rows; they come range by range, so the query's own `ORDER BY` holds within a
range only. A column that is not in the result or does not read as int64, and a
query that cannot be a subquery (a `;` at its end), are
`DATABASE_PARTITION_UNSUPPORTED` when the reader is made.
`schema()` is the columns read, and `source_schema()` is every column of the
table (learned without stepping a row). A read runs one statement, so all its
batches show the table at one moment. A WAL database whose `-shm` file is
missing, in a directory the reader may not write, is refused
(`STORAGE_ACCESS_DENIED`) rather than read as immutable.

`SqliteTableWriter` writes Arrow record batches into one table in one
transaction. `begin(path, table, mode, schema, busy_timeout_ms)` checks
everything that needs no row before it touches the file (a `file:` path or a
URL, a type SQLite cannot hold, an existing table the frame does not fit), then
opens the file read-write (creating it only when it is missing), starts
`BEGIN IMMEDIATE`, makes or empties the table as `mode` says and prepares one
`INSERT`; `append` (or `append_range(batch, start, count)`) binds every column
of every row to that one statement, with NULL bound as NULL; `commit` commits
and returns the rows written. The modes are `TABLE_WRITE_CREATE` (an existing
table is `DATABASE_TABLE_EXISTS`), `TABLE_WRITE_REPLACE` (drop, then create),
`TABLE_WRITE_APPEND_OR_CREATE` and `TABLE_WRITE_DELETE_ROWS_OR_CREATE` (the
table's rows are deleted first). A writer that is dropped before `commit`, or
whose row or `COMMIT` failed, rolls back, and removes the file if it created
it. The file stays only after a `COMMIT` that failed with an I/O error
(`DATABASE_COMMIT_UNKNOWN`), which may have reached the disk; a `COMMIT`
refused as busy did not happen, so its file goes. A new
table's declared types are those the pinned DuckDB's `sqlite` extension writes:
BOOLEAN and every integer up to UINTEGER as `BIGINT` (INTEGER), FLOAT and
DOUBLE as `DOUBLE` (REAL), BLOB as `BLOB`, and VARCHAR, DECIMAL, DATE, TIME,
TIMESTAMP and TIMESTAMPTZ as `VARCHAR`, in DuckDB's cast-to-VARCHAR text. UINT64,
128-bit integers, intervals and nested types are `DATABASE_TYPE_UNSUPPORTED`,
naming the column and the type. A row the table refuses is
`DATABASE_CONSTRAINT_VIOLATED` (naming the kind, the table and the 1-based row
of the write) or, for a STRICT table's cast, `DATABASE_CAST_FAILED`; a frame
column the table lacks, or a NOT NULL column without a default that the frame
omits, is `DATABASE_COLUMN_MISMATCH`. Every message is
`<CODE>: write sqlite:<path> table=<t>[ column=<c>]: <reason>` and holds no value
of a row.

## Examples

Create a table, insert through the structured `put`, read back with a filter,
an order and a limit, and update under a guard, all in an in-memory database:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbColVal, DbValue, Filter, Order, Pred
from db_sqlite import SqliteDatabase

comptime RT = BlockingRuntime[NoopSink]


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(":memory:")

    _ = db.execute[RT](
        reactor,
        "CREATE TABLE items (name TEXT PRIMARY KEY, qty INTEGER NOT NULL, state TEXT)",
        List[DbValue](),
    )
    var cols: List[String] = ["name", "qty", "state"]
    var names: List[String] = ["bolt", "nut", "washer"]
    var qtys: List[Int] = [40, 7, 12]
    for i in range(3):
        var vals = List[DbValue]()
        vals.append(DbValue.text(names[i]))
        vals.append(DbValue.int8(Int64(qtys[i])))
        vals.append(DbValue.text("new"))
        assert_equal(db.put[RT](reactor, "items", cols, vals), UInt64(1))

    # qty >= 10, largest first, at most one row.
    var order = List[Order]()
    order.append(Order.descending("qty"))
    var rows = db.query_rows[RT](
        reactor,
        "items",
        cols,
        Filter.just(Pred.gte("qty", DbValue.int8(Int64(10)))),
        order,
        Optional[UInt32](UInt32(1)),
    )
    assert_equal(rows.__len__(), 1)
    assert_equal(rows.row(0).get_text(0), "bolt")
    assert_equal(rows.row(0).get_int8(1), Int64(40))

    # Move "nut" from new to done only if it is still new: the guard is the filter.
    var `guard` = List[Pred]()
    `guard`.append(Pred.eq("name", DbValue.text("nut")))
    `guard`.append(Pred.eq("state", DbValue.text("new")))
    var updates = List[DbColVal]()
    updates.append(DbColVal.bind("state", DbValue.text("done")))
    var changed = db.conditional_update[RT](
        reactor, "items", Filter.all_of(`guard`.copy()), updates.copy(),
        False, Optional[String](), List[String](),
    )
    assert_equal(changed, UInt64(1))
    var again = db.conditional_update[RT](
        reactor, "items", Filter.all_of(`guard`^), updates^,
        False, Optional[String](), List[String](),
    )
    assert_equal(again, UInt64(0))  # the guard no longer matches

    var nut = db.get_by_key[RT](reactor, "items", cols, "name", DbValue.text("nut"))
    assert_true(Bool(nut))
    assert_equal(nut.value().get_text(2), "done")
    assert_false(Bool(db.get_by_key[RT](reactor, "items", cols, "name", DbValue.text("gear"))))
```

A rolled-back transaction leaves nothing behind, and the SQL the structured
operations issue uses SQLite's placeholders:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Filter, Order, Pred, render_query_rows
from db_sqlite import SqliteDatabase

comptime R = BlockingRuntime[NoopSink]


def main() raises:
    var rt = R.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(":memory:")
    _ = db.execute[R](reactor, "CREATE TABLE t (k TEXT)", List[DbValue]())

    db.begin[R](reactor)
    var params = List[DbValue]()
    params.append(DbValue.text("draft"))
    assert_equal(db.execute[R](reactor, "INSERT INTO t (k) VALUES (?1)", params), UInt64(1))
    db.rollback[R](reactor)
    var count = db.query_one[R](reactor, "SELECT COUNT(*) FROM t", List[DbValue]())
    assert_equal(count.get_int8(0), Int64(0))

    var next_bind = 0
    var sql = render_query_rows[SqliteDatabase](
        "t", ["k"], Filter.just(Pred.eq("k", DbValue.text("x"))), List[Order](), True, next_bind
    )
    assert_equal(sql, "SELECT k FROM t WHERE k = ?1 LIMIT ?2")
    assert_equal(next_bind, 2)
```

Read a table back in batches of two rows through a read-only connection; the
column types come from the declared types:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase, SqliteTableReader

comptime RT = BlockingRuntime[NoopSink]


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var path = mkdtemp() + "/shop.db"
    var db = SqliteDatabase(path)
    _ = db.execute[RT](
        reactor,
        "CREATE TABLE orders (id INTEGER, region TEXT, placed DATE, paid BOOLEAN)",
        List[DbValue](),
    )
    _ = db.execute[RT](
        reactor,
        "INSERT INTO orders VALUES (1, 'eu', '2026-12-01', 1),"
        + " (2, 'us', '2026-12-02', 0), (3, 'eu', NULL, NULL)",
        List[DbValue](),
    )

    var reader = SqliteTableReader(
        path, table=String("orders"), batch_rows=2, busy_timeout_ms=5000
    )
    var schema = reader.schema()
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(schema.field_arrow_type(2) == ArrowType.DATE32)
    assert_true(schema.field_arrow_type(3) == ArrowType.BOOL)  # stored 0 and 1

    var b1 = reader.next_batch()
    var first = b1.take()
    assert_equal(first.num_rows(), 2)
    assert_equal(first.column_at(1).as_string().get(1), "us")
    assert_true(first.column_at(3).as_boolean().get(0))
    assert_false(first.column_at(3).as_boolean().get(1))
    var b2 = reader.next_batch()
    var second = b2.take()
    assert_equal(second.num_rows(), 1)
    assert_true(second.column_at(2).is_null_at(0))
    assert_false(Bool(reader.next_batch()))  # every row has been read

    # A query reads the same way; a second statement in the text is refused.
    var eu = SqliteTableReader(
        path,
        query=String("SELECT id FROM orders WHERE region = 'eu'"),
        batch_rows=10,
        busy_timeout_ms=5000,
    )
    var b3 = eu.next_batch()
    assert_equal(b3.take().num_rows(), 2)
```

Read two columns of a table in the order asked, then a query with bound
arguments and a limit; the table's own schema stays available:

```mojo module
from std.testing import assert_equal, assert_false
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteArg, SqliteDatabase, SqliteTableReader

comptime RT = BlockingRuntime[NoopSink]


def main() raises:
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

    var wanted: List[String] = ["cents", "id"]
    var projected = SqliteTableReader(
        path,
        table=String("orders"),
        columns=Optional[List[String]](wanted^),
        batch_rows=10,
        busy_timeout_ms=5000,
    )
    assert_equal(projected.schema().num_columns(), 2)
    assert_equal(projected.schema().field_name(0), "cents")
    assert_equal(projected.source_schema().num_columns(), 3)  # id, region, cents
    var first = projected.next_batch()
    var all_rows = first.take()
    assert_equal(all_rows.column_at(1).as_primitive[DType.int64]().get(2), Int64(3))

    # Parameters are bound in order; at most one row is read.
    var args = List[SqliteArg]()
    args.append(SqliteArg.text(String("eu")))
    args.append(SqliteArg.integer(Int64(1000)))
    var big_eu = SqliteTableReader(
        path,
        query=String("SELECT id FROM orders WHERE region = ?1 AND cents > ?2"),
        args=args^,
        limit=1,
        batch_rows=10,
        busy_timeout_ms=5000,
    )
    var next = big_eu.next_batch()
    var batch = next.take()
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(3))
    assert_false(Bool(big_eu.next_batch()))
```

Write a frame into a new table in one transaction, then append to it; a writer
that is dropped before its commit leaves nothing behind:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from std.os.path import exists
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from db_sqlite import (
    SqliteTableReader,
    SqliteTableWriter,
    TABLE_WRITE_APPEND_OR_CREATE,
    TABLE_WRITE_CREATE,
)

var sb = SchemaBuilder()
sb.add_field(Field("id", ArrowType.INT64, True))
sb.add_field(Field("region", ArrowType.STRING, True))
var schema = sb.build()

var ids = ColumnBuilder[DType.int64].with_capacity(2)
ids.append(Int64(1))
ids.append(Int64(2))
var regions = ArrowStringBuilder()
regions.push_bytes(Span(String("eu").as_bytes()))
regions.push_null()
var rbb = RecordBatchBuilder()
rbb.add_column(ids^.materialize())
rbb.add_column(regions^.build())
var batch = rbb.build(schema.copy())

var path = mkdtemp() + "/shop.db"
var writer = SqliteTableWriter.begin(path, "orders", TABLE_WRITE_CREATE, schema.copy(), 5000)
writer.append(batch)
assert_equal(writer.commit(), 2)

# The file holds the table: BIGINT and VARCHAR columns, a NULL kept as NULL.
var reader = SqliteTableReader(path, table=String("orders"), batch_rows=10, busy_timeout_ms=5000)
var next_read = reader.next_batch()
var read = next_read.take()
assert_equal(read.num_rows(), 2)
assert_true(read.schema.field_arrow_type(0) == ArrowType.INT64)
assert_true(read.column_at(1).is_null_at(1))

# A writer dropped before its commit rolls back; the file it created goes too.
var other = mkdtemp() + "/draft.db"
var draft = SqliteTableWriter.begin(other, "t", TABLE_WRITE_APPEND_OR_CREATE, schema.copy(), 5000)
draft.append(batch)
_ = draft^
assert_false(exists(other))
```

Read a query in three ranges of its integer column: the ranges, read in one
read transaction, hold every row once, NULLs and values outside the range
included:

```mojo module
from std.testing import assert_equal, assert_false
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase, SqlitePartition, SqliteTableReader

comptime RT = BlockingRuntime[NoopSink]


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var path = mkdtemp() + "/events.db"
    var db = SqliteDatabase(path)
    _ = db.execute[RT](reactor, "CREATE TABLE events (id INTEGER)", List[DbValue]())
    _ = db.execute[RT](
        reactor,
        "INSERT INTO events VALUES (7), (NULL), (-5), (3), (100), (0)",
        List[DbValue](),
    )

    # Cut points at 3 and 6 between 0 and 9; -5, 100 and the NULL are read too.
    var reader = SqliteTableReader(
        path,
        query=String("SELECT id FROM events"),
        partition=Optional(SqlitePartition("id", 3, lo=Int64(0), hi=Int64(9))),
        batch_rows=10,
        busy_timeout_ms=5000,
    )
    var next = reader.next_batch()
    var batch = next.take()
    assert_equal(batch.num_rows(), 6)
    # The first range: below 3, and the NULL; the last range: 6 and above.
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(1), Int64(-5))
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(5), Int64(100))
    assert_false(Bool(reader.next_batch()))
```

A table read writes the exact conditions and the limit into its SELECT; a
condition it cannot write exactly (an integer value on the TEXT column here)
is left out, for the caller to apply:

```mojo module
from std.testing import assert_equal
from std.tempfile import mkdtemp
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import (
    SQLITE_OP_EQ,
    SQLITE_OP_GT,
    SqliteArg,
    SqliteCondition,
    SqliteDatabase,
    SqliteTableReader,
)

comptime RT = BlockingRuntime[NoopSink]


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var path = mkdtemp() + "/shop.db"
    var db = SqliteDatabase(path)
    _ = db.execute[RT](
        reactor, "CREATE TABLE orders (id INTEGER, region TEXT)", List[DbValue]()
    )
    _ = db.execute[RT](
        reactor,
        "INSERT INTO orders VALUES (1, 'eu'), (2, 'us'), (3, 'eu'), (4, 'eu')",
        List[DbValue](),
    )

    var where = List[SqliteCondition]()
    where.append(SqliteCondition.compare("id", SQLITE_OP_GT, SqliteArg.integer(1)))
    where.append(SqliteCondition.compare("region", SQLITE_OP_EQ, SqliteArg.text("eu")))
    where.append(SqliteCondition.compare("region", SQLITE_OP_EQ, SqliteArg.integer(7)))
    var reader = SqliteTableReader(
        path,
        table=String("orders"),
        where=where^,
        limit=1,
        batch_rows=10,
        busy_timeout_ms=5000,
    )
    assert_equal(
        reader.sql(),
        'SELECT * FROM "orders" WHERE "id" > ?1 AND "region" COLLATE BINARY = ?2 LIMIT 1',
    )
    var next = reader.next_batch()
    var batch = next.take()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(3))
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/db_sqlite`, version 0.1.0 (`mopm.toml`). The library is `src/db_sqlite/`, its tests are `tests/`. It depends on arrow, async_rt, byte_buffer, datetime and db, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.arrow >=0.1,<0.2`, `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.byte_buffer >=0.1,<0.2`, `mojo-komira-ai.datetime >=0.1,<0.2` and `mojo-komira-ai.db >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `db_sqlite` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/db_sqlite:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.db_sqlite-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:db_sqlite` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.

# A SQLite column declared BOOLEAN (any declared type containing BOOL, the
# row of the declared-type table in docs/design/database_source.md) read by
# SqliteTableReader: SQLite stores a boolean as the integer 0 or 1, so 0 reads
# as false, 1 as true and NULL as null, into an Arrow bool column. Every other
# stored value is refused by its full message, which names the column and the
# row and never the value. Each database file is built in this run's scratch
# directory through SqliteDatabase; no fixture file is committed.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase, SqliteTableReader

comptime RT = BlockingRuntime[NoopSink]


def _db_file(name: String) raises -> String:
    return mkdtemp() + "/" + name


def _exec_all(path: String, stmts: List[String]) raises:
    """Run each statement on a fresh read-write connection, then close it."""
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _cells(mut r: SqliteTableReader, col: Int) raises -> String:
    """Every value of column `col` over every batch, `true`, `false` or
    `null`, one per line, with `--` between batches."""
    var out = String("")
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        ref c = batch.column_at(col)
        assert_true(c.arrow_type == ArrowType.BOOL, "the batch column is bool")
        var arr = c.as_boolean()
        for i in range(batch.num_rows()):
            if c.is_null_at(i):
                out += "null\n"
            elif arr.get(i):
                out += "true\n"
            else:
                out += "false\n"
        out += "--\n"
    return out^


def _read_error(path: String, table: String, batch_rows: Int) raises -> String:
    """The message the read of `table` fails with, or "<no error>"."""
    try:
        var r = SqliteTableReader(
            path, table=table, batch_rows=batch_rows, busy_timeout_ms=0
        )
        while True:
            var b = r.next_batch()
            if not b:
                break
    except e:
        return String(e)
    return String("<no error>")


def _refusal(
    code: String, path: String, table: String, row: Int, reason: String
) -> String:
    return (
        code
        + ": read sqlite:"
        + path
        + " table="
        + table
        + " column=c row="
        + String(row)
        + ": "
        + reason
    )


def _class_reason(found: String) -> String:
    return (
        String("declared as 'BOOLEAN' (BOOLEAN), found a value of storage class ")
        + found
    )


def test_zero_one_and_null_read_as_false_true_and_null() raises:
    """0, 1 and NULL in a BOOLEAN column, over two batches, and every
    declared type that contains BOOL, with any case, is a bool column. A 1.0
    is stored as the integer 1 (the column's NUMERIC affinity), so it reads
    as true."""
    var path = _db_file("flags.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, c BOOLEAN, d bool, e Boolean NOT NULL)"),
        String("INSERT INTO t VALUES (1, 0, 1, 1)"),
        String("INSERT INTO t VALUES (2, 1, 0, 0)"),
        String("INSERT INTO t VALUES (3, NULL, NULL, 1.0)"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=2, busy_timeout_ms=0)
    var s = r.schema()
    assert_true(s.field_arrow_type(0) == ArrowType.INT64)
    for i in range(1, 4):
        assert_true(
            s.field_arrow_type(i) == ArrowType.BOOL,
            String("column ") + s.field_name(i) + " is bool",
        )
        assert_true(s.field_nullable(i), "every column is nullable")
    assert_equal(_cells(r, 1), "false\ntrue\n--\nnull\n--\n")
    var d = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    assert_equal(_cells(d, 2), "true\nfalse\nnull\n--\n")
    var e = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    assert_equal(_cells(e, 3), "true\nfalse\ntrue\n--\n")


def test_bool_is_matched_after_every_other_row_of_the_table() raises:
    """BOOL is the last row before "anything else": a declared type that also
    holds INT, CHAR, BLOB, REAL, DATE or TIME has that row's type."""
    var path = _db_file("order.db")
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (a BOOLEAN TINYINT(1), b BOOL TEXT, c BOOLBLOB, d"
            " BOOL REAL, e BOOLEAN DATE, f BOOL TIME)"
        ),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    var s = r.schema()
    var want: List[ArrowType] = [
        ArrowType.INT64,
        ArrowType.STRING,
        ArrowType.BINARY,
        ArrowType.FLOAT64,
        ArrowType.DATE32,
        ArrowType.TIMESTAMP_US,
    ]
    assert_equal(s.num_columns(), len(want))
    for i in range(len(want)):
        assert_true(
            s.field_arrow_type(i) == want[i],
            String("column ") + s.field_name(i) + " has the type of the earlier row",
        )


def test_a_refusal_names_the_boolean_column_of_a_projected_read_and_its_row() raises:
    """In a table of several columns read through `columns=` (reordered) with
    a limit, the refusal names the BOOLEAN column, not the column at its index
    in the table, and the row's number in the read."""
    var path = _db_file("mixed.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, name TEXT, paid BOOLEAN)"),
        String("INSERT INTO t VALUES (1, 'a', 1)"),
        String("INSERT INTO t VALUES (2, 'b', 0)"),
        String("INSERT INTO t VALUES (3, 'c', 'yes')"),
        String("INSERT INTO t VALUES (4, 'd', 'no')"),
    ]
    _exec_all(path, ddl)
    var wanted: List[String] = ["paid", "id"]
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=Optional[List[String]](wanted^),
        limit=3,
        batch_rows=2,
        busy_timeout_ms=0,
    )
    var first = r.next_batch()
    assert_equal(first.take().num_rows(), 2)
    var refused = String("<no error>")
    try:
        _ = r.next_batch()
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " table=t column=paid row=3: "
        + _class_reason("text"),
    )


def test_a_query_reads_a_boolean_column_of_its_table_as_bool() raises:
    """A query's column that is a BOOLEAN table column keeps its declared
    type; a refusal there names no table."""
    var path = _db_file("query.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (c BOOLEAN)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES ('true')"),
    ]
    _exec_all(path, ddl)
    var ok = SqliteTableReader(
        path,
        query=String("SELECT c FROM t WHERE rowid = 1"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    assert_true(ok.schema().field_arrow_type(0) == ArrowType.BOOL)
    assert_equal(_cells(ok, 0), "true\n--\n")
    var bad = SqliteTableReader(
        path, query=String("SELECT c FROM t"), batch_rows=10, busy_timeout_ms=0
    )
    var refused = String("<no error>")
    try:
        _ = _cells(bad, 0)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " column=c row=2: "
        + _class_reason("text"),
    )


def test_a_text_in_a_boolean_column_is_refused_with_its_column_and_row() raises:
    """A text such as 'true', 'false' or '' is never guessed at:
    DATABASE_VALUE_TYPE_MISMATCH, naming the row it is on. (A numeric text
    such as '1' is stored as an integer by the column's NUMERIC affinity, so
    no text of a digit reaches the reader.)"""
    var path = _db_file("text.db")
    var ddl: List[String] = [
        String("CREATE TABLE t_true (c BOOLEAN)"),
        String("INSERT INTO t_true VALUES (0)"),
        String("INSERT INTO t_true VALUES ('true')"),
        String("CREATE TABLE t_false (c BOOLEAN)"),
        String("INSERT INTO t_false VALUES ('false')"),
        String("CREATE TABLE t_empty (c BOOL)"),
        String("INSERT INTO t_empty VALUES (1)"),
        String("INSERT INTO t_empty VALUES (NULL)"),
        String("INSERT INTO t_empty VALUES ('')"),
    ]
    _exec_all(path, ddl)
    var mismatch = String("DATABASE_VALUE_TYPE_MISMATCH")
    assert_equal(
        _read_error(path, "t_true", 10),
        _refusal(mismatch, path, "t_true", 2, _class_reason("text")),
    )
    assert_equal(
        _read_error(path, "t_false", 10),
        _refusal(mismatch, path, "t_false", 1, _class_reason("text")),
    )
    # The row is counted over the whole read, not within its batch.
    assert_equal(
        _read_error(path, "t_empty", 1),
        _refusal(
            mismatch,
            path,
            "t_empty",
            3,
            String("declared as 'BOOL' (BOOLEAN), found a value of storage class text"),
        ),
    )


def test_a_real_or_a_blob_in_a_boolean_column_is_refused() raises:
    var path = _db_file("classes.db")
    var ddl: List[String] = [
        String("CREATE TABLE t_real (c BOOLEAN)"),
        String("INSERT INTO t_real VALUES (0.5)"),
        String("CREATE TABLE t_blob (c BOOLEAN)"),
        String("INSERT INTO t_blob VALUES (x'01')"),
    ]
    _exec_all(path, ddl)
    var mismatch = String("DATABASE_VALUE_TYPE_MISMATCH")
    assert_equal(
        _read_error(path, "t_real", 10),
        _refusal(mismatch, path, "t_real", 1, _class_reason("real")),
    )
    assert_equal(
        _read_error(path, "t_blob", 10),
        _refusal(mismatch, path, "t_blob", 1, _class_reason("blob")),
    )


def test_an_integer_other_than_zero_or_one_is_refused() raises:
    """2, -1 and the int64 limits are not booleans: never read as true."""
    var path = _db_file("ints.db")
    var values: List[String] = [
        "2", "-1", "9223372036854775807", "-9223372036854775808",
    ]
    var ddl = List[String]()
    for i in range(len(values)):
        ddl.append(String("CREATE TABLE i") + String(i) + " (c BOOLEAN)")
        ddl.append(String("INSERT INTO i") + String(i) + " VALUES (1)")
        ddl.append(
            String("INSERT INTO i") + String(i) + " VALUES (" + values[i] + ")"
        )
    _exec_all(path, ddl)
    for i in range(len(values)):
        var t = String("i") + String(i)
        assert_equal(
            _read_error(path, t, 10),
            _refusal(
                String("DATABASE_VALUE_UNREPRESENTABLE"),
                path,
                t,
                2,
                String("a BOOLEAN value is an integer other than 0 and 1"),
            ),
        )


def test_a_refused_boolean_ends_the_read() raises:
    """The batch before the bad row is returned; the bad row's batch raises,
    and no later call resumes past it."""
    var path = _db_file("ends.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (c BOOLEAN)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES (7)"),
        String("INSERT INTO t VALUES (0)"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=1, busy_timeout_ms=0)
    var first = r.next_batch()
    assert_equal(first.take().num_rows(), 1)
    var refused = String("<no error>")
    try:
        _ = r.next_batch()
    except e:
        refused = String(e)
    assert_equal(
        refused,
        _refusal(
            String("DATABASE_VALUE_UNREPRESENTABLE"),
            path,
            "t",
            2,
            String("a BOOLEAN value is an integer other than 0 and 1"),
        ),
    )
    assert_false(Bool(r.next_batch()), "the read stays ended")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

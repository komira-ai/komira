# The declared-type table of SqliteTableReader (docs/design/database_source.md,
# "Column types", SQLite): every row, the first-match order between rows, every
# storage class a column refuses, and the value boundaries. Each database file
# is built in this run's scratch directory through SqliteDatabase; no fixture
# file is committed.

from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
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


def _read_all(path: String, table: String) raises -> RecordBatch:
    """Read the whole table in one batch; the table must hold a row."""
    var r = SqliteTableReader(
        path, table=table, batch_rows=1000, busy_timeout_ms=0
    )
    var b = r.next_batch()
    assert_true(Bool(b), "the table holds at least one row")
    var batch = b.take()
    assert_false(Bool(r.next_batch()), "one batch holds every row")
    return batch^


def _read_error(path: String, table: String) raises -> String:
    """The message the read of `table` fails with, or "<no error>"."""
    try:
        var r = SqliteTableReader(
            path, table=table, batch_rows=1000, busy_timeout_ms=0
        )
        while True:
            var b = r.next_batch()
            if not b:
                break
    except e:
        return String(e)
    return String("<no error>")


def test_declared_type_table_maps_every_row() raises:
    """Each row of the table, and the first-match order between rows."""
    var path = _db_file("types.db")
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (a INTEGER, b BIGINT, c VARCHAR(10), d CLOB, e"
            " TEXT, f BLOB, g, h REAL, i FLOAT, j DOUBLE PRECISION, k"
            " DECIMAL(10,2), l NUMERIC, m DATE, n DATETIME, o TIMESTAMP, p"
            " TIME, q BOOLEAN, r FLOATING POINT, s CHARINT, t JSON)"
        ),
        String(
            "INSERT INTO t VALUES (NULL, NULL, NULL, NULL, NULL, NULL, NULL,"
            " NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,"
            " NULL, NULL, NULL)"
        ),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    var s = r.schema()
    assert_equal(s.num_columns(), 20)
    var names: List[String] = [
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j",
        "k", "l", "m", "n", "o", "p", "q", "r", "s", "t",
    ]
    var want: List[ArrowType] = [
        ArrowType.INT64,  # INTEGER: contains INT
        ArrowType.INT64,  # BIGINT: contains INT
        ArrowType.STRING,  # VARCHAR(10): contains CHAR
        ArrowType.STRING,  # CLOB
        ArrowType.STRING,  # TEXT
        ArrowType.BINARY,  # BLOB
        ArrowType.BINARY,  # no declared type
        ArrowType.FLOAT64,  # REAL
        ArrowType.FLOAT64,  # FLOAT: contains FLOA
        ArrowType.FLOAT64,  # DOUBLE PRECISION: contains DOUB
        ArrowType.FLOAT64,  # DECIMAL(10,2): contains DEC
        ArrowType.FLOAT64,  # NUMERIC: contains NUM
        ArrowType.DATE32,  # DATE, and not TIME
        ArrowType.TIMESTAMP_US,  # DATETIME: contains TIME
        ArrowType.TIMESTAMP_US,  # TIMESTAMP: contains TIME
        ArrowType.TIMESTAMP_US,  # TIME
        ArrowType.INT64,  # BOOLEAN: contains BOOL, as DuckDB 1.5.6 reads it
        ArrowType.INT64,  # FLOATING POINT: contains INT before FLOA
        ArrowType.INT64,  # CHARINT: INT is matched before CHAR
        ArrowType.STRING,  # JSON: anything else
    ]
    for i in range(20):
        assert_equal(s.field_name(i), names[i])
        assert_true(
            s.field_arrow_type(i) == want[i],
            String("column ") + names[i] + " has the type of its row",
        )
        assert_true(s.field_nullable(i), "every column is nullable")
        assert_equal(s.field_tz(i), String(""))
    var b = r.next_batch()
    assert_true(Bool(b))
    var batch = b.take()
    assert_equal(batch.num_rows(), 1)
    for i in range(20):
        assert_true(batch.column_at(i).is_null_at(0), "a NULL reads as null")


def test_declared_type_is_matched_without_case() raises:
    var path = _db_file("case.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a int, b Text, c dAtE, d bLoB)"),
        String("INSERT INTO t VALUES (7, 'x', '2026-12-04', x'00ff')"),
    ]
    _exec_all(path, ddl)
    var batch = _read_all(path, "t")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(batch.schema.field_arrow_type(2) == ArrowType.DATE32)
    assert_true(batch.schema.field_arrow_type(3) == ArrowType.BINARY)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(7))
    assert_equal(batch.column_at(1).as_string().get(0), "x")
    assert_equal(
        batch.column_at(2).as_primitive[DType.int32]().get(0), Int32(20791)
    )
    var bytes = batch.column_at(3).as_binary().get(0)
    assert_equal(len(bytes), 2)
    assert_equal(bytes[0], UInt8(0))
    assert_equal(bytes[1], UInt8(255))


def test_values_of_every_type_read_back() raises:
    var path = _db_file("values.db")
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (i INTEGER, d DOUBLE, s TEXT, b BLOB, dt DATE, ts"
            " TIMESTAMP)"
        ),
        String(
            "INSERT INTO t VALUES (-3, 2.5, 'héllo ⛔', x'0102', '1969-12-31',"
            " '2026-12-04 10:11:12.345678')"
        ),
        String(
            "INSERT INTO t VALUES (9223372036854775807, 7, '', x'', '0001-01-01',"
            " '1970-01-01T00:00:01')"
        ),
        String(
            "INSERT INTO t VALUES (-9223372036854775808, -0.0, NULL, NULL,"
            " '9999-12-31', '2026-12-04')"
        ),
        String(
            "INSERT INTO t VALUES (NULL, NULL, 'z', x'ff', NULL,"
            " '2026-12-04 10:11')"
        ),
        String("INSERT INTO t VALUES (0, 1e308, 'a', 'text in blob', NULL, '2026-12-04 10:11:12.5')"),
    ]
    _exec_all(path, ddl)
    var batch = _read_all(path, "t")
    assert_equal(batch.num_rows(), 5)
    assert_equal(batch.num_columns(), 6)

    var ints = batch.column_at(0).as_primitive[DType.int64]()
    assert_equal(ints.get(0), Int64(-3))
    assert_equal(ints.get(1), Int64(9223372036854775807))
    assert_equal(ints.get(2), Int64(-9223372036854775807) - 1)
    assert_true(ints.is_null(3))
    assert_equal(ints.get(4), Int64(0))

    var dbl = batch.column_at(1).as_primitive[DType.float64]()
    assert_equal(dbl.get(0), Float64(2.5))
    # A REAL-affinity column stored the 7 as REAL 7.0.
    assert_equal(dbl.get(1), Float64(7))
    assert_equal(dbl.get(2), Float64(0))
    assert_true(dbl.is_null(3))
    assert_equal(dbl.get(4), Float64(1e308))

    var txt = batch.column_at(2).as_string()
    assert_equal(txt.get(0), "héllo ⛔")
    assert_equal(txt.get(1), "")
    assert_true(txt.is_null(2))
    assert_equal(txt.get(3), "z")

    var blobs = batch.column_at(3).as_binary()
    assert_equal(len(blobs.get(0)), 2)
    assert_equal(len(blobs.get(1)), 0)
    assert_false(blobs.is_null(1), "an empty BLOB is not null")
    assert_true(blobs.is_null(2))
    # A BLOB column reads a value of any storage class as its bytes.
    var t = blobs.get(4)
    assert_equal(String(unsafe_from_utf8=Span(t)), "text in blob")

    var dates = batch.column_at(4).as_primitive[DType.int32]()
    assert_equal(dates.get(0), Int32(-1))
    assert_equal(dates.get(1), Int32(-719162))
    assert_equal(dates.get(2), Int32(2932896))
    assert_true(dates.is_null(3))

    var ts = batch.column_at(5).as_primitive[DType.int64]()
    assert_equal(ts.get(0), Int64(1796379072345678))
    assert_equal(ts.get(1), Int64(1000000))
    # A date alone in a TIMESTAMP column is its midnight.
    assert_equal(ts.get(2), Int64(1796342400000000))
    assert_equal(ts.get(3), Int64(1796379060000000))
    assert_equal(ts.get(4), Int64(1796379072500000))


def test_sixteen_byte_blob_is_bytes_not_a_uuid() raises:
    """SqliteDatabase reads a 16-byte BLOB as a UUID; the reader does not."""
    var path = _db_file("blob16.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (b BLOB)"),
        String("INSERT INTO t VALUES (x'000102030405060708090a0b0c0d0eff')"),
    ]
    _exec_all(path, ddl)
    var batch = _read_all(path, "t")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.BINARY)
    var v = batch.column_at(0).as_binary().get(0)
    assert_equal(len(v), 16)
    for i in range(15):
        assert_equal(v[i], UInt8(i))
    assert_equal(v[15], UInt8(255))


def test_empty_table_has_a_schema_and_no_batch() raises:
    var path = _db_file("empty.db")
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER, b TEXT)")]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=4, busy_timeout_ms=0)
    assert_equal(r.schema().num_columns(), 2)
    assert_false(Bool(r.next_batch()), "an empty table yields no batch")
    assert_false(Bool(r.next_batch()), "and stays ended")


def test_table_of_only_nulls() raises:
    var path = _db_file("nulls.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT, c BLOB, d REAL, e DATE, f TIME)"),
        String("INSERT INTO t VALUES (NULL, NULL, NULL, NULL, NULL, NULL)"),
        String("INSERT INTO t VALUES (NULL, NULL, NULL, NULL, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    var batch = _read_all(path, "t")
    assert_equal(batch.num_rows(), 2)
    for c in range(6):
        assert_equal(batch.column_at(c).null_count(), 2)


def test_rows_are_cut_into_batches_of_the_asked_size() raises:
    var path = _db_file("batches.db")
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER, s TEXT)")]
    for i in range(7):
        ddl.append(
            String("INSERT INTO t VALUES (")
            + String(i)
            + ", 'r"
            + String(i)
            + "')"
        )
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=3, busy_timeout_ms=0)
    var sizes = List[Int]()
    var seen = List[Int64]()
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        sizes.append(batch.num_rows())
        var col = batch.column_at(0).as_primitive[DType.int64]()
        var s = batch.column_at(1).as_string()
        for i in range(batch.num_rows()):
            seen.append(col.get(i))
            assert_equal(s.get(i), String("r") + String(col.get(i)))
    assert_equal(len(sizes), 3)
    assert_equal(sizes[0], 3)
    assert_equal(sizes[1], 3)
    assert_equal(sizes[2], 1)
    assert_equal(len(seen), 7)


def test_batch_of_exactly_the_row_count() raises:
    """The last full batch is followed by no empty batch."""
    var path = _db_file("exact.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES (2)"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=2, busy_timeout_ms=0)
    var b = r.next_batch()
    assert_equal(b.take().num_rows(), 2)
    assert_false(Bool(r.next_batch()))


def _mismatch_message(
    loc: String, t: String, decl: String, mapped: String, found: String
) -> String:
    """The full DATABASE_VALUE_TYPE_MISMATCH message for column c of `t`."""
    return (
        String("DATABASE_VALUE_TYPE_MISMATCH: read ")
        + loc
        + " table="
        + t
        + " column=c: declared as '"
        + decl
        + "' ("
        + mapped
        + "), found a value of storage class "
        + found
    )


def test_storage_class_mismatch_is_refused_per_type() raises:
    """Each declared type and each storage class it refuses, by full message.
    The message names the column, the declared type and the storage class,
    never the value."""
    var path = _db_file("mismatch.db")
    var loc = String("sqlite:") + path
    var ddl: List[String] = [
        String("CREATE TABLE i_txt (c INTEGER)"),
        String("INSERT INTO i_txt VALUES ('hello')"),
        String("CREATE TABLE i_real (c INTEGER)"),
        String("INSERT INTO i_real VALUES (1.5)"),
        String("CREATE TABLE i_blob (c BIGINT)"),
        String("INSERT INTO i_blob VALUES (x'01')"),
        String("CREATE TABLE d_txt (c DOUBLE)"),
        String("INSERT INTO d_txt VALUES ('secret')"),
        String("CREATE TABLE d_blob (c REAL)"),
        String("INSERT INTO d_blob VALUES (x'01')"),
        # A CHAR column would store 42 as text; JSON has NUMERIC affinity, so
        # the 42 stays an integer, and JSON reads as VARCHAR.
        String("CREATE TABLE v_int (c JSON)"),
        String("INSERT INTO v_int VALUES (42)"),
        String("CREATE TABLE b_txt (c BOOLEAN)"),
        String("INSERT INTO b_txt VALUES ('true')"),
        String("CREATE TABLE b_real (c BOOLEAN)"),
        String("INSERT INTO b_real VALUES (0.5)"),
        String("CREATE TABLE v_real (c JSON)"),
        String("INSERT INTO v_real VALUES (0.5)"),
        String("CREATE TABLE v_blob (c TEXT)"),
        String("INSERT INTO v_blob VALUES (x'01')"),
        String("CREATE TABLE dt_int (c DATE)"),
        String("INSERT INTO dt_int VALUES (20261204)"),
        String("CREATE TABLE dt_real (c DATE)"),
        String("INSERT INTO dt_real VALUES (2026.5)"),
        String("CREATE TABLE dt_blob (c DATE)"),
        String("INSERT INTO dt_blob VALUES (x'01')"),
        String("CREATE TABLE ts_int (c TIME)"),
        String("INSERT INTO ts_int VALUES (5)"),
        String("CREATE TABLE ts_real (c TIMESTAMP)"),
        String("INSERT INTO ts_real VALUES (1.5)"),
        String("CREATE TABLE ts_blob (c DATETIME)"),
        String("INSERT INTO ts_blob VALUES (x'01')"),
    ]
    _exec_all(path, ddl)

    assert_equal(_read_error(path, "i_txt"), _mismatch_message(loc, "i_txt", "INTEGER", "BIGINT", "text"))
    assert_equal(_read_error(path, "i_real"), _mismatch_message(loc, "i_real", "INTEGER", "BIGINT", "real"))
    assert_equal(_read_error(path, "i_blob"), _mismatch_message(loc, "i_blob", "BIGINT", "BIGINT", "blob"))
    assert_equal(_read_error(path, "d_txt"), _mismatch_message(loc, "d_txt", "DOUBLE", "DOUBLE", "text"))
    assert_equal(_read_error(path, "d_blob"), _mismatch_message(loc, "d_blob", "REAL", "DOUBLE", "blob"))
    assert_equal(_read_error(path, "v_int"), _mismatch_message(loc, "v_int", "JSON", "VARCHAR", "integer"))
    assert_equal(_read_error(path, "v_real"), _mismatch_message(loc, "v_real", "JSON", "VARCHAR", "real"))
    assert_equal(_read_error(path, "b_txt"), _mismatch_message(loc, "b_txt", "BOOLEAN", "BIGINT", "text"))
    assert_equal(_read_error(path, "b_real"), _mismatch_message(loc, "b_real", "BOOLEAN", "BIGINT", "real"))
    assert_equal(_read_error(path, "v_blob"), _mismatch_message(loc, "v_blob", "TEXT", "VARCHAR", "blob"))
    assert_equal(_read_error(path, "dt_int"), _mismatch_message(loc, "dt_int", "DATE", "DATE", "integer"))
    assert_equal(_read_error(path, "dt_real"), _mismatch_message(loc, "dt_real", "DATE", "DATE", "real"))
    assert_equal(_read_error(path, "dt_blob"), _mismatch_message(loc, "dt_blob", "DATE", "DATE", "blob"))
    assert_equal(_read_error(path, "ts_int"), _mismatch_message(loc, "ts_int", "TIME", "TIMESTAMP", "integer"))
    assert_equal(_read_error(path, "ts_real"), _mismatch_message(loc, "ts_real", "TIMESTAMP", "TIMESTAMP", "real"))
    assert_equal(_read_error(path, "ts_blob"), _mismatch_message(loc, "ts_blob", "DATETIME", "TIMESTAMP", "blob"))


def test_unrepresentable_text_is_refused_without_the_value() raises:
    var path = _db_file("unrep.db")
    var loc = String("sqlite:") + path
    var ddl: List[String] = [
        String("CREATE TABLE bad_utf8 (c TEXT)"),
        String("INSERT INTO bad_utf8 VALUES (CAST(x'61ff62' AS TEXT))"),
    ]
    var dates: List[String] = [
        "2027-02-30", "2026-13-01", "2027-1-01", "2026/12/04", "2026-12-04x",
        "x026-12-04", "2026-12-04 10:00:00",
    ]
    for i in range(len(dates)):
        ddl.append(String("CREATE TABLE d") + String(i) + " (c DATE)")
        ddl.append(
            String("INSERT INTO d") + String(i) + " VALUES ('" + dates[i] + "')"
        )
    var stamps: List[String] = [
        "2026-12-04 24:00:00", "2026-12-04 10:60:00", "2026-12-04 10:00:60",
        "2026-12-04 10:00:00.1234567", "2026-12-04 10:00:00.", "2026-12-04X10:00",
        "2026-12-04 10", "2026-12-04 10:00:00Z", "2026-12-04 1a:00",
        "2026-12-04 10:00:0", "2027-02-29 00:00", "",
    ]
    for i in range(len(stamps)):
        ddl.append(String("CREATE TABLE s") + String(i) + " (c TIMESTAMP)")
        ddl.append(
            String("INSERT INTO s") + String(i) + " VALUES ('" + stamps[i] + "')"
        )
    _exec_all(path, ddl)
    assert_equal(
        _read_error(path, "bad_utf8"),
        String("DATABASE_VALUE_UNREPRESENTABLE: read ")
        + loc
        + " table=bad_utf8 column=c: a TEXT value is not valid UTF-8",
    )
    for i in range(len(dates)):
        var t = String("d") + String(i)
        assert_equal(
            _read_error(path, t),
            String("DATABASE_VALUE_UNREPRESENTABLE: read ")
            + loc
            + " table="
            + t
            + " column=c: a DATE value is not a date written YYYY-MM-DD",
        )
    for i in range(len(stamps)):
        var t = String("s") + String(i)
        assert_equal(
            _read_error(path, t),
            String("DATABASE_VALUE_UNREPRESENTABLE: read ")
            + loc
            + " table="
            + t
            + " column=c: a TIMESTAMP value is not a timestamp written"
            + " YYYY-MM-DD[ HH:MM[:SS[.ffffff]]]",
        )


def test_integer_in_a_numeric_column_reads_as_double() raises:
    """NUMERIC and DECIMAL columns keep an integer as INTEGER; DOUBLE takes
    it and reads the number."""
    var path = _db_file("numeric.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (n NUMERIC, d DECIMAL(10,2))"),
        String("INSERT INTO t VALUES (3, -9007199254740993)"),
        String("INSERT INTO t VALUES (0.25, 1.5)"),
    ]
    _exec_all(path, ddl)
    var batch = _read_all(path, "t")
    var n = batch.column_at(0).as_primitive[DType.float64]()
    var d = batch.column_at(1).as_primitive[DType.float64]()
    assert_equal(n.get(0), Float64(3))
    # Past 2^53 the conversion rounds, as SQLite's own does.
    assert_equal(d.get(0), Float64(-9007199254740992))
    assert_equal(n.get(1), Float64(0.25))
    assert_equal(d.get(1), Float64(1.5))


def test_a_refused_value_ends_the_read() raises:
    """After a refusal the statement is finalized: no later call resumes past
    the bad row."""
    var path = _db_file("ends.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (c INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES ('two')"),
        String("INSERT INTO t VALUES (3)"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    var refused = String("<no error>")
    try:
        _ = r.next_batch()
    except e:
        refused = String(e)
    assert_equal(
        refused,
        _mismatch_message(String("sqlite:") + path, "t", "INTEGER", "BIGINT", "text"),
    )
    assert_false(Bool(r.next_batch()), "the read stays ended")


def test_query_columns_without_a_declared_type_read_as_blob() raises:
    """An expression has no declared type, so it reads as BLOB, by the same
    rule as a table column declared with none."""
    var path = _db_file("expr.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT)"),
        String("INSERT INTO t VALUES (5, 'x')"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path,
        query=String("SELECT a, b, a + 1 AS c FROM t"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var s = r.schema()
    assert_equal(s.field_name(2), "c")
    assert_true(s.field_arrow_type(0) == ArrowType.INT64)
    assert_true(s.field_arrow_type(1) == ArrowType.STRING)
    assert_true(s.field_arrow_type(2) == ArrowType.BINARY)
    var b = r.next_batch()
    var batch = b.take()
    var v = batch.column_at(2).as_binary().get(0)
    assert_equal(String(unsafe_from_utf8=Span(v)), "6")
    assert_true(exists(path))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

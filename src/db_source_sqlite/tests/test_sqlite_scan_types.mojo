# Every row of SQLite's declared-type table through the table kind: a table
# with one column of each declared type is built, its binding learns the
# Arrow types, and an open reads a row of values in those types (so the
# learned schema and the batch agree, which the schema check also requires).
# Includes the first-match order between rows: FLOATING POINT is a BIGINT, and
# CHARINT is a BIGINT, because INT is matched before FLOA and CHAR.

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import sqlite_table_resolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.scan_params import ScanParams

comptime RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def test_every_declared_type_row_is_learned_and_read() raises:
    var reactor = _reactor()
    var path = mkdtemp() + "/types.db"
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (a INTEGER, b BIGINT, c VARCHAR(10), d CLOB, e"
            " TEXT, f BLOB, g, h REAL, i FLOAT, j DOUBLE PRECISION, k"
            " DECIMAL(10,2), l NUMERIC, m DATE, n DATETIME, o TIMESTAMP, p"
            " TIME, q BOOLEAN, r FLOATING POINT, s CHARINT, t JSON)"
        ),
        String(
            "INSERT INTO t VALUES (7, 8, 'v', 'c', 't', x'0102', x'03', 1.5,"
            " 2.5, 3.5, 4.25, 5.5, '2026-12-01', '2026-12-01 10:00:00',"
            " '2026-12-01 10:00:00', '2026-12-01 10:00:00', 1, 9, 10,"
            " '{\"a\":1}')"
        ),
    ]
    _exec_all(path, ddl)
    var r = sqlite_table_resolver(0)
    var params = ScanParams()
    params.put_str("path", String(path))
    params.put_str("table", "t")
    var b = r.build_binding(params)
    var names: List[String] = [
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j",
        "k", "l", "m", "n", "o", "p", "q", "r", "s", "t",
    ]
    var want: List[ArrowType] = [
        ArrowType.INT64,  # INTEGER
        ArrowType.INT64,  # BIGINT
        ArrowType.STRING,  # VARCHAR(10)
        ArrowType.STRING,  # CLOB
        ArrowType.STRING,  # TEXT
        ArrowType.BINARY,  # BLOB
        ArrowType.BINARY,  # no declared type
        ArrowType.FLOAT64,  # REAL
        ArrowType.FLOAT64,  # FLOAT
        ArrowType.FLOAT64,  # DOUBLE PRECISION
        ArrowType.FLOAT64,  # DECIMAL(10,2)
        ArrowType.FLOAT64,  # NUMERIC
        ArrowType.DATE32,  # DATE
        ArrowType.TIMESTAMP_US,  # DATETIME
        ArrowType.TIMESTAMP_US,  # TIMESTAMP
        ArrowType.TIMESTAMP_US,  # TIME
        ArrowType.BOOL,  # BOOLEAN: contains BOOL
        ArrowType.INT64,  # FLOATING POINT: INT is matched before FLOA
        ArrowType.INT64,  # CHARINT: INT is matched before CHAR
        ArrowType.STRING,  # JSON: anything else
    ]
    assert_equal(b.schema.num_columns(), 20)
    for i in range(20):
        assert_equal(b.schema.field_name(i), names[i])
        assert_true(
            b.schema.field_arrow_type(i) == want[i],
            String("column ") + names[i] + " has the type of its row",
        )

    var opened = r.open_scan(ScanRequest(b^), reactor)
    assert_equal(opened.num_rows(), 1)
    ref batch = opened.batches[][0]
    for i in range(20):
        assert_true(
            batch.schema.field_arrow_type(i) == want[i],
            String("the batch column ") + names[i] + " has the learned type",
        )
        assert_equal(batch.column_at(i).null_count(), 0)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(7))
    assert_equal(batch.column_at(1).as_primitive[DType.int64]().get(0), Int64(8))
    assert_equal(batch.column_at(2).as_string().get(0), "v")
    assert_equal(batch.column_at(4).as_string().get(0), "t")
    assert_equal(len(batch.column_at(5).as_binary().get(0)), 2)
    assert_equal(len(batch.column_at(6).as_binary().get(0)), 1)
    assert_equal(
        batch.column_at(7).as_primitive[DType.float64]().get(0), Float64(1.5)
    )
    assert_equal(
        batch.column_at(10).as_primitive[DType.float64]().get(0), Float64(4.25)
    )
    assert_equal(
        batch.column_at(12).as_primitive[DType.int32]().get(0), Int32(20788)
    )
    assert_equal(
        batch.column_at(13).as_primitive[DType.int64]().get(0),
        Int64(1796119200000000),
    )
    assert_equal(
        batch.column_at(15).as_primitive[DType.int64]().get(0),
        Int64(1796119200000000),
    )
    assert_true(batch.column_at(16).as_boolean().get(0))
    assert_equal(batch.column_at(17).as_primitive[DType.int64]().get(0), Int64(9))
    assert_equal(batch.column_at(18).as_primitive[DType.int64]().get(0), Int64(10))
    assert_equal(batch.column_at(19).as_string().get(0), '{"a":1}')


def test_a_null_in_every_declared_type_reads_as_null() raises:
    var reactor = _reactor()
    var path = mkdtemp() + "/nulls.db"
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (a INTEGER, c VARCHAR(10), f BLOB, h REAL, m DATE,"
            " n DATETIME, r FLOATING POINT)"
        ),
        String("INSERT INTO t VALUES (NULL, NULL, NULL, NULL, NULL, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    var r = sqlite_table_resolver(0)
    var params = ScanParams()
    params.put_str("path", String(path))
    params.put_str("table", "t")
    var opened = r.open_scan(ScanRequest(r.build_binding(params)), reactor)
    assert_equal(opened.num_rows(), 1)
    for i in range(7):
        assert_true(opened.batches[][0].column_at(i).is_null_at(0))


def test_a_boolean_value_other_than_0_or_1_is_refused_at_open() raises:
    """The reader's refusal of a BOOLEAN column's value reaches the open
    unchanged, naming the column and the row."""
    var reactor = _reactor()
    var path = mkdtemp() + "/flags.db"
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, paid BOOLEAN)"),
        String("INSERT INTO t VALUES (1, 1)"),
        String("INSERT INTO t VALUES (2, 'true')"),
        String("CREATE TABLE u (id INTEGER, paid BOOLEAN)"),
        String("INSERT INTO u VALUES (1, 2)"),
    ]
    _exec_all(path, ddl)
    var r = sqlite_table_resolver(0)
    var expected: List[String] = [
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " table=t column=paid row=2: declared as 'BOOLEAN' (BOOLEAN), found"
        " a value of storage class text",
        String("DATABASE_VALUE_UNREPRESENTABLE: read sqlite:")
        + path
        + " table=u column=paid row=1: a BOOLEAN value is an integer other"
        " than 0 and 1",
    ]
    var tables: List[String] = ["t", "u"]
    for i in range(len(tables)):
        var params = ScanParams()
        params.put_str("path", String(path))
        params.put_str("table", tables[i])
        var b = r.build_binding(params)
        assert_true(b.schema.field_arrow_type(1) == ArrowType.BOOL)
        var got = String("<no error>")
        try:
            _ = r.open_scan(ScanRequest(b^), reactor)
        except e:
            got = String(e)
        assert_equal(got, expected[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

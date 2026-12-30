# The query kind through its erased resolver: the schema a build learns from
# the statement (never stepped), every bound value type reaching the statement
# (int64, bool, float64, string, bytes, a date and a datetime as text), the
# projection the kind does not apply, the row limit, and the refusals of a
# statement with the wrong number of values, with two statements, and of a
# bad path. Database files are built in this run's scratch directory.

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source import db_arg_key
from db_source_sqlite import sqlite_query_binding, sqlite_query_resolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ErasedScanMorselResolver, ScanRequest
from scan_source.scan_params import ParamValue, ScanParams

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


def _shop() raises -> String:
    var path = mkdtemp() + "/shop.db"
    var ddl: List[String] = [
        String(
            "CREATE TABLE orders (id INTEGER, cents INTEGER, paid INTEGER,"
            " weight REAL, tag BLOB, placed TEXT, stamp TEXT)"
        ),
        String(
            "INSERT INTO orders VALUES (1, 500, 0, 1.5, x'00ff',"
            " '2026-11-30', '2026-12-01 10:00:00')"
        ),
        String(
            "INSERT INTO orders VALUES (2, 1500, 1, 2.5, x'00ff',"
            " '2026-12-01', '2026-12-01 10:00:00')"
        ),
        String(
            "INSERT INTO orders VALUES (3, 2500, 1, 3.5, x'0a0b',"
            " '2026-12-02', '2026-12-02 11:30:00.5')"
        ),
        String(
            "INSERT INTO orders VALUES (4, 3500, 0, 2.5, x'00ff',"
            " '2026-12-01', '2026-12-01 10:00:00')"
        ),
    ]
    _exec_all(path, ddl)
    return path^


def _params(path: String, query: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("query", String(query))
    return p^


def _with_args(var p: ScanParams, args: List[ParamValue]) -> ScanParams:
    for i in range(len(args)):
        p.put(db_arg_key(i), args[i].copy())
    return p^


def _one(v: ParamValue) -> List[ParamValue]:
    var out = List[ParamValue]()
    out.append(v.copy())
    return out^


def _ids(r: ErasedScanMorselResolver, params: ScanParams) raises -> String:
    """The `id` column of the query's rows, comma-separated."""
    var reactor = _reactor()
    var b = r.build_binding(params)
    var opened = r.open_scan(ScanRequest(b^), reactor)
    var out = String()
    for k in range(opened.num_batches()):
        ref batch = opened.batches[][k]
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += String(col.get(i))
    return out^


def _build_error(r: ErasedScanMorselResolver, params: ScanParams) -> String:
    try:
        _ = r.build_binding(params)
    except e:
        return String(e)
    return String("<no error>")


def test_build_binding_learns_the_statements_columns() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var b = r.build_binding(
        _params(path, "SELECT id, weight, tag, placed FROM orders")
    )
    assert_equal(b.kind_id, UInt32(1131527260))
    assert_equal(b.name, String("sqlite:") + path + " query")
    assert_equal(b.schema.num_columns(), 4)
    assert_equal(b.schema.field_name(0), "id")
    assert_true(b.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(b.schema.field_arrow_type(1) == ArrowType.FLOAT64)
    assert_true(b.schema.field_arrow_type(2) == ArrowType.BINARY)
    assert_true(b.schema.field_arrow_type(3) == ArrowType.STRING)
    var typed = sqlite_query_binding(
        path,
        "SELECT id, weight, tag, placed FROM orders",
        List[ParamValue](),
        b.schema,
    )
    assert_equal(b.fingerprint, typed.fingerprint)


def test_a_query_with_no_values_reads_its_rows() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    assert_equal(
        _ids(r, _params(path, "SELECT id FROM orders ORDER BY id")),
        "1,2,3,4",
    )


def test_an_int64_value_is_bound() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = _with_args(
        _params(path, "SELECT id FROM orders WHERE cents > ? ORDER BY id"),
        _one(ParamValue.of_i64(2000)),
    )
    assert_equal(_ids(r, p), "3,4")


def test_a_bool_is_bound_as_zero_or_one() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var sql = "SELECT id FROM orders WHERE paid = ? ORDER BY id"
    assert_equal(
        _ids(r, _with_args(_params(path, sql), _one(ParamValue.of_bool(True)))),
        "2,3",
    )
    assert_equal(
        _ids(r, _with_args(_params(path, sql), _one(ParamValue.of_bool(False)))),
        "1,4",
    )


def test_a_float64_value_is_bound() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = _with_args(
        _params(path, "SELECT id FROM orders WHERE weight = ? ORDER BY id"),
        _one(ParamValue.of_f64(2.5)),
    )
    assert_equal(_ids(r, p), "2,4")


def test_a_string_value_is_bound_as_text() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = _with_args(
        _params(path, "SELECT id FROM orders WHERE placed = ? ORDER BY id"),
        _one(ParamValue.of_str("2026-12-01")),
    )
    assert_equal(_ids(r, p), "2,4")


def test_a_bytes_value_is_decoded_from_hex_and_bound_as_a_blob() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var sql = "SELECT id FROM orders WHERE tag = ? ORDER BY id"
    assert_equal(
        _ids(r, _with_args(_params(path, sql), _one(ParamValue.of_bytes("00ff")))),
        "1,2,4",
    )
    assert_equal(
        _ids(r, _with_args(_params(path, sql), _one(ParamValue.of_bytes("0a0b")))),
        "3",
    )
    # The same hex as a string is text, which no blob equals.
    assert_equal(
        _ids(r, _with_args(_params(path, sql), _one(ParamValue.of_str("00ff")))),
        "",
    )


def test_a_date_and_a_datetime_text_are_bound_as_text() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = _with_args(
        _params(
            path, "SELECT id FROM orders WHERE stamp = ? ORDER BY id"
        ),
        _one(ParamValue.of_str("2026-12-01 10:00:00")),
    )
    assert_equal(_ids(r, p), "1,2,4")


def test_every_value_type_binds_in_one_statement() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var args = List[ParamValue]()
    args.append(ParamValue.of_i64(1000))
    args.append(ParamValue.of_bool(True))
    args.append(ParamValue.of_f64(2.5))
    args.append(ParamValue.of_bytes("00ff"))
    args.append(ParamValue.of_str("2026-12-01"))
    var sql = (
        "SELECT id FROM orders WHERE cents > ? AND paid = ? AND weight = ?"
        " AND tag = ? AND placed = ? ORDER BY id"
    )
    assert_equal(_ids(r, _with_args(_params(path, sql), args)), "2")


def test_the_binding_a_build_returns_is_the_one_the_builder_makes() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var args = List[ParamValue]()
    for i in range(2):
        args.append(ParamValue.of_i64(Int64(i)))
    var sql = "SELECT id FROM orders WHERE cents > ? AND cents > ?"
    var built = r.build_binding(_with_args(_params(path, sql), args))
    var typed = sqlite_query_binding(path, sql, args, built.schema)
    assert_equal(built.fingerprint, typed.fingerprint)
    assert_equal(built.params.render(), typed.params.render())


def test_the_query_kind_reads_every_column_whatever_the_projection() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var b = r.build_binding(_params(path, "SELECT id, cents FROM orders"))
    var proj: List[String] = ["cents"]
    var opened = r.open_scan(ScanRequest(b^, Optional(proj^)), reactor)
    assert_equal(opened.num_rows(), 4)
    assert_equal(opened.batches[][0].num_columns(), 2)


def test_the_row_limit_stops_a_query() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var b = r.build_binding(_params(path, "SELECT id FROM orders ORDER BY id"))
    var opened = r.open_scan(ScanRequest(b.copy(), None, None, Int64(3)), reactor)
    assert_equal(opened.num_rows(), 3)
    var none = r.open_scan(ScanRequest(b.copy(), None, None, Int64(0)), reactor)
    assert_equal(none.num_rows(), 0)


def test_a_wrong_number_of_values_is_refused_with_the_counts() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    assert_equal(
        _build_error(r, _params(path, "SELECT id FROM orders WHERE cents > ?")),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 1 parameters and 0 values were given",
    )
    var two = List[ParamValue]()
    two.append(ParamValue.of_i64(1))
    two.append(ParamValue.of_i64(2))
    assert_equal(
        _build_error(
            r,
            _with_args(
                _params(path, "SELECT id FROM orders WHERE cents > ?"), two
            ),
        ),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 1 parameters and 2 values were given",
    )


def test_two_statements_are_refused() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    assert_equal(
        _build_error(r, _params(path, "SELECT id FROM orders; SELECT 1")),
        String("DATABASE_QUERY_NOT_ONE_RESULT: read sqlite:")
        + path
        + ": the query text holds more than one statement",
    )


def test_a_file_path_and_a_missing_file_are_refused() raises:
    var r = sqlite_query_resolver(0)
    var file_path = ScanParams()
    file_path.put_str("path", "file:shop.db")
    file_path.put_str("query", "SELECT 1")
    assert_equal(
        _build_error(r, file_path),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db: a path that"
        " starts with 'file:' is a SQLite URI, which komira does not read",
    )
    var missing = mkdtemp() + "/absent.db"
    assert_equal(
        _build_error(r, _params(missing, "SELECT 1")),
        String("STORAGE_NOT_FOUND: open sqlite:")
        + missing
        + ": the file does not exist",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

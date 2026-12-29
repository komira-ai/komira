# DATABASE_SCHEMA_CHANGED through the kinds: a binding learns the columns of
# a table or a query, the file is altered through a second connection, and the
# open refuses the first column that differs (retyped, dropped, added), by its
# full message. A binding with no learned columns is refused the same way, so
# an unlearned leaf never reads. An unaltered file still opens, and a
# projection does not hide a change in a column it leaves out.

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import (
    sqlite_query_resolver,
    sqlite_table_binding,
    sqlite_table_resolver,
)
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ErasedScanMorselResolver, ScanRequest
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


def _shop() raises -> String:
    var path = mkdtemp() + "/shop.db"
    var ddl: List[String] = [
        String("CREATE TABLE orders (id INTEGER, region TEXT, cents REAL)"),
        String("INSERT INTO orders VALUES (1, 'eu', 10.5)"),
    ]
    _exec_all(path, ddl)
    return path^


def _table_params(path: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", "orders")
    return p^


def _open_error(r: ErasedScanMorselResolver, var req: ScanRequest) -> String:
    try:
        var reactor = _reactor()
        _ = r.open_scan(req, reactor)
    except e:
        return String(e)
    return String("<no error>")


def _where(path: String) -> String:
    return String("sqlite:") + path + " table=orders"


def test_an_unaltered_file_opens() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    assert_equal(_open_error(r, ScanRequest(b^)), "<no error>")


def test_a_retyped_column_is_refused_naming_both_types() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var ddl: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id INTEGER, region INTEGER, cents REAL)"),
    ]
    _exec_all(path, ddl)
    assert_equal(
        _open_error(r, ScanRequest(b^)),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=region: the reader learned string and the database now has"
        " int64",
    )


def test_a_dropped_column_is_no_longer_there() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var ddl: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id INTEGER, cents REAL)"),
    ]
    _exec_all(path, ddl)
    assert_equal(
        _open_error(r, ScanRequest(b^)),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=region: the column is no longer there",
    )


def test_an_added_column_is_new() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var ddl: List[String] = [String("ALTER TABLE orders ADD COLUMN note TEXT")]
    _exec_all(path, ddl)
    assert_equal(
        _open_error(r, ScanRequest(b^)),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=note: the column is new",
    )


def test_a_binding_with_no_learned_columns_is_refused() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var unlearned = sqlite_table_binding(path, "orders", Schema())
    assert_equal(
        _open_error(r, ScanRequest(unlearned^)),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=id: the column is new",
    )


def test_a_projection_does_not_hide_a_change_in_a_column_it_leaves_out() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var ddl: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id INTEGER, region TEXT, cents TEXT)"),
    ]
    _exec_all(path, ddl)
    var proj: List[String] = ["id"]
    assert_equal(
        _open_error(r, ScanRequest(b^, Optional(proj^))),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=cents: the reader learned float64 and the database now has"
        " string",
    )


def test_a_projected_column_that_was_dropped_is_refused_by_the_reader() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var ddl: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id INTEGER, cents REAL)"),
    ]
    _exec_all(path, ddl)
    var proj: List[String] = ["region"]
    assert_equal(
        _open_error(r, ScanRequest(b^, Optional(proj^))),
        String("DATABASE_SCHEMA_CHANGED: read ")
        + _where(path)
        + " column=region: the column is not in the table",
    )


def test_a_query_whose_columns_changed_is_refused() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("query", "SELECT * FROM orders")
    var b = r.build_binding(p)
    var ddl: List[String] = [String("ALTER TABLE orders ADD COLUMN note TEXT")]
    _exec_all(path, ddl)
    assert_equal(
        _open_error(r, ScanRequest(b.copy())),
        String("DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + " column=note: the column is new",
    )
    var retyped: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id TEXT, region TEXT, cents REAL, note TEXT)"),
    ]
    _exec_all(path, retyped)
    var p2 = ScanParams()
    p2.put_str("path", String(path))
    p2.put_str("query", "SELECT * FROM orders")
    var again = r.build_binding(p2)
    var back: List[String] = [
        String("DROP TABLE orders"),
        String("CREATE TABLE orders (id INTEGER, region TEXT, cents REAL, note TEXT)"),
    ]
    _exec_all(path, back)
    assert_equal(
        _open_error(r, ScanRequest(again^)),
        String("DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + " column=id: the reader learned string and the database now has"
        " int64",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

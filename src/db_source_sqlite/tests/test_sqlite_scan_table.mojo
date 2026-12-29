# The table kind through its erased resolver, as an engine uses it: the
# binding a build learns from the file (the statement is prepared and never
# stepped), the rows an open reads, a projection that reads only the projected
# columns, a row limit, the refusals of a missing file or table and of another
# kind's binding, and the facts of the resolver itself (no epoch, no bound
# handle, no snapshot token). Database files are built in this run's scratch
# directory; the busy timeout is 0, so nothing waits.

from std.os import remove
from std.os.path import exists
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import (
    SQLITE_BUSY_TIMEOUT_MS,
    SqliteScanResolver,
    sqlite_query_binding,
    sqlite_query_resolver,
    sqlite_table_binding,
    sqlite_table_resolver,
)
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ErasedScanMorselResolver, ScanRequest
from scan_source.scan_binding import SCAN_EPOCH_NONE
from scan_source.scan_params import ParamValue, ScanParams
from arrow.schema import Schema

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
        String("INSERT INTO orders VALUES (2, 'us', 20.5)"),
        String("INSERT INTO orders VALUES (3, 'eu', 30.5)"),
        String("INSERT INTO orders VALUES (4, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    return path^


def _params(path: String, table: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", String(table))
    return p^


def _build_error(r: ErasedScanMorselResolver, params: ScanParams) -> String:
    try:
        _ = r.build_binding(params)
    except e:
        return String(e)
    return String("<no error>")


def _open_error(r: ErasedScanMorselResolver, var req: ScanRequest) -> String:
    try:
        var reactor = _reactor()
        _ = r.open_scan(req, reactor)
    except e:
        return String(e)
    return String("<no error>")


def test_kind_ids_and_the_facts_of_the_resolver() raises:
    var t = sqlite_table_resolver(0)
    var q = sqlite_query_resolver(0)
    assert_equal(t.kind_id(), UInt32(238064540))
    assert_equal(q.kind_id(), UInt32(1131527260))
    assert_equal(t.kind_name(), "komira.sqlite.table")
    assert_equal(q.kind_name(), "komira.sqlite.query")
    assert_equal(t.epoch(), SCAN_EPOCH_NONE)
    assert_false(t.is_bound(t.kind_id(), 0))
    assert_equal(SQLITE_BUSY_TIMEOUT_MS, 5000)
    var binding = sqlite_table_binding("/data/shop.db", "orders", Schema())
    assert_equal(t.resolve_snapshot(binding), UInt64(0))


def test_build_binding_learns_the_schema_and_makes_the_canonical_binding() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    assert_equal(b.kind_id, UInt32(238064540))
    assert_equal(b.name, String("sqlite:") + path + " table=orders")
    assert_equal(b.schema.num_columns(), 3)
    assert_equal(b.schema.field_name(0), "id")
    assert_equal(b.schema.field_name(1), "region")
    assert_equal(b.schema.field_name(2), "cents")
    assert_true(b.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(b.schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(b.schema.field_arrow_type(2) == ArrowType.FLOAT64)
    var typed = sqlite_table_binding(path, "orders", b.schema)
    assert_equal(b.fingerprint, typed.fingerprint)
    assert_equal(b.structural_id, typed.structural_id)
    assert_equal(b.params.render(), typed.params.render())


def test_build_binding_learns_the_schema_without_stepping() raises:
    """The first row's value does not fit its column, so a step would fail;
    the build still succeeds, and the open then names the value's storage
    class."""
    var path = mkdtemp() + "/bad.db"
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT)"),
        String("INSERT INTO t VALUES ('not a number', 'x')"),
    ]
    _exec_all(path, ddl)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "t"))
    assert_equal(b.schema.num_columns(), 2)
    assert_true(b.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(
        _open_error(r, ScanRequest(b.copy())),
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " table=t column=a: declared as 'INTEGER' (BIGINT), found a value of"
        " storage class text",
    )


def test_open_scan_reads_every_row_in_the_binding_schema() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var opened = r.open_scan(ScanRequest(b.copy()), reactor)
    assert_equal(opened.num_rows(), 4)
    assert_equal(opened.num_batches(), 1)
    assert_equal(opened.resolved.num_params(), 0)
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 3)
    var ids = batch.column_at(0).as_primitive[DType.int64]()
    var regions = batch.column_at(1).as_string()
    var cents = batch.column_at(2).as_primitive[DType.float64]()
    for i in range(4):
        assert_equal(ids.get(i), Int64(i + 1))
    assert_equal(regions.get(0), "eu")
    assert_equal(regions.get(1), "us")
    assert_true(regions.is_null(3))
    assert_equal(cents.get(2), Float64(30.5))
    assert_true(cents.is_null(3))


def test_a_projection_reads_only_the_projected_columns_in_its_order() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var proj: List[String] = ["cents", "id"]
    var opened = r.open_scan(ScanRequest(b.copy(), Optional(proj^)), reactor)
    assert_equal(opened.num_rows(), 4)
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.schema.field_name(0), "cents")
    assert_equal(batch.schema.field_name(1), "id")
    assert_equal(batch.column_at(1).as_primitive[DType.int64]().get(3), Int64(4))


def test_an_empty_projection_reads_every_column() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var opened = r.open_scan(ScanRequest(b.copy(), Optional(List[String]())), reactor)
    assert_equal(opened.batches[][0].num_columns(), 3)


def test_a_projected_column_the_table_lacks_is_refused() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var proj: List[String] = ["id", "missing"]
    assert_equal(
        _open_error(r, ScanRequest(b.copy(), Optional(proj^))),
        String("DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + " table=orders column=missing: the column is not in the table",
    )


def test_the_row_limit_stops_the_read() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var two = r.open_scan(ScanRequest(b.copy(), None, None, Int64(2)), reactor)
    assert_equal(two.num_rows(), 2)
    assert_equal(
        two.batches[][0].column_at(0).as_primitive[DType.int64]().get(1),
        Int64(2),
    )
    var none = r.open_scan(ScanRequest(b.copy(), None, None, Int64(0)), reactor)
    assert_equal(none.num_rows(), 0)
    assert_equal(none.num_batches(), 0)
    var more = r.open_scan(ScanRequest(b.copy(), None, None, Int64(100)), reactor)
    assert_equal(more.num_rows(), 4)


def test_an_empty_table_has_a_schema_and_no_batch() raises:
    var reactor = _reactor()
    var path = mkdtemp() + "/empty.db"
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER)")]
    _exec_all(path, ddl)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "t"))
    assert_equal(b.schema.num_columns(), 1)
    var opened = r.open_scan(ScanRequest(b.copy()), reactor)
    assert_equal(opened.num_rows(), 0)
    assert_equal(opened.num_batches(), 0)


def test_the_table_name_is_matched_without_case() raises:
    var reactor = _reactor()
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "ORDERS"))
    assert_equal(b.name, String("sqlite:") + path + " table=ORDERS")
    assert_equal(r.open_scan(ScanRequest(b.copy()), reactor).num_rows(), 4)


def test_a_missing_file_is_not_found_at_build_and_at_open_and_is_not_created() raises:
    var path = mkdtemp() + "/absent.db"
    var r = sqlite_table_resolver(0)
    var message = (
        String("STORAGE_NOT_FOUND: open sqlite:")
        + path
        + ": the file does not exist"
    )
    assert_equal(_build_error(r, _params(path, "t")), message)
    assert_false(exists(path))
    var b = sqlite_table_binding(path, "t", Schema())
    assert_equal(_open_error(r, ScanRequest(b.copy())), message)
    assert_false(exists(path), "a read never creates the file")


def test_a_file_removed_after_the_build_is_not_found_at_open() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    remove(path)
    assert_equal(
        _open_error(r, ScanRequest(b.copy())),
        String("STORAGE_NOT_FOUND: open sqlite:")
        + path
        + ": the file does not exist",
    )
    assert_false(exists(path), "a read never creates the file")


def test_a_missing_table_is_refused_at_build_and_at_open() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var message = (
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:")
        + path
        + " table=nope"
    )
    assert_equal(_build_error(r, _params(path, "nope")), message)
    var b = sqlite_table_binding(path, "nope", Schema())
    assert_equal(_open_error(r, ScanRequest(b^)), message)


def test_build_binding_refuses_the_params_the_builder_refuses() raises:
    var r = sqlite_table_resolver(0)
    var file_path = ScanParams()
    file_path.put_str("path", "file:shop.db")
    file_path.put_str("table", "orders")
    assert_equal(
        _build_error(r, file_path),
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db: a path that"
        " starts with 'file:' is a SQLite URI, which komira does not read",
    )
    var free_form = ScanParams()
    free_form.put_str("path", "/data/shop.db")
    free_form.put_str("table", "orders")
    free_form.put_str("dsn", "sqlite:///shop.db")
    assert_equal(
        _build_error(r, free_form),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'dsn' is not defined by this kind",
    )
    var no_table = ScanParams()
    no_table.put_str("path", "/data/shop.db")
    assert_equal(
        _build_error(r, no_table),
        "SCAN_BINDING_MISSING_PARAMS: scan kind 'komira.sqlite.table' requires"
        " params [table], which are absent from {path=/data/shop.db}",
    )


def test_open_scan_refuses_a_binding_that_names_a_free_form_param() raises:
    var path = _shop()
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_params(path, "orders"))
    var forged = b.copy()
    forged.params.put_str("dsn", "sqlite:///shop.db")
    assert_equal(
        _open_error(r, ScanRequest(forged^)),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'dsn' is not defined by this kind",
    )


def test_a_foreign_binding_is_refused_by_the_facade_and_by_the_resolver() raises:
    var reactor = _reactor()
    var path = _shop()
    var t = sqlite_table_resolver(0)
    var query = sqlite_query_binding(path, "SELECT 1", List[ParamValue](), Schema())
    var through_facade = _open_error(t, ScanRequest(query.copy()))
    assert_equal(
        through_facade,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.sqlite.table'"
        " (id 238064540) refuses to open a binding of kind"
        " 'komira.sqlite.query' (id 1131527260)",
    )
    # The unerased resolver refuses on its own, with the same message.
    var bare = SqliteScanResolver(False, 0)
    var direct = String("<no error>")
    try:
        _ = bare.open_scan(ScanRequest(query.copy()), reactor)
    except e:
        direct = String(e)
    assert_equal(direct, through_facade)
    var resolve = String("<no error>")
    try:
        _ = bare.resolve_snapshot(query)
    except e:
        resolve = String(e)
    assert_equal(
        resolve,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.sqlite.table'"
        " (id 238064540) refuses to resolve a binding of kind"
        " 'komira.sqlite.query' (id 1131527260)",
    )
    var q = sqlite_query_resolver(0)
    var table = sqlite_table_binding(path, "orders", Schema())
    assert_equal(
        _open_error(q, ScanRequest(table^)),
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.sqlite.query'"
        " (id 1131527260) refuses to open a binding of kind"
        " 'komira.sqlite.table' (id 238064540)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

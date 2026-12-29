# The partition params of the query kind (`partition_column`, `partition_num`,
# `partition_lo`, `partition_hi`): the golden fingerprints the Python package
# also asserts, that a binding of the earlier form (no partition params) keeps
# its fingerprint, every refusal of a partition param by its full message, and,
# through the erased resolver, that a build learns the columns and refuses a
# column that is not an integer, and that an open reads exactly the rows of
# the unpartitioned read (NULLs and values outside the range included) within
# the row limit. Database files are built in this run's scratch directory.

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false

from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import (
    sqlite_binding_from_params,
    sqlite_query_binding,
    sqlite_query_kind_id,
    sqlite_query_resolver,
    sqlite_table_kind_id,
)
from db_sqlite import SqliteDatabase, SqlitePartition
from morsel.scan_morsel_resolver import ErasedScanMorselResolver, ScanRequest
from scan_source.scan_params import ParamValue, ScanParams

comptime RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


comptime _QUERY = "SELECT id FROM orders"


def _params() -> ScanParams:
    var p = ScanParams()
    p.put_str("path", "/data/shop.db")
    p.put_str("query", _QUERY)
    return p^


def _partitioned() -> ScanParams:
    var p = _params()
    p.put_str("partition_column", "id")
    p.put_i64("partition_num", Int64(4))
    return p^


def _error(kind_id: UInt32, params: ScanParams) -> String:
    try:
        _ = sqlite_binding_from_params(kind_id, params, Schema())
    except e:
        return String(e)
    return String("<no error>")


def _refusal(reason: String) -> String:
    return String("DATABASE_LOCATION_REFUSED: decode komira.sqlite.query: ") + reason


# ---- the binding ------------------------------------------------------------------


def test_a_partitioned_binding_has_the_golden_fingerprint_and_its_params() raises:
    var b = sqlite_query_binding(
        "/data/shop.db",
        _QUERY,
        List[ParamValue](),
        Schema(),
        Optional(SqlitePartition("id", 4)),
    )
    assert_equal(b.fingerprint, UInt64(14423190457570933521))
    assert_equal(b.structural_id, UInt64(14423190457570933521))
    assert_equal(
        b.params.render(),
        _partitioned().render(),
    )
    var ranged = sqlite_query_binding(
        "/data/shop.db",
        _QUERY,
        List[ParamValue](),
        Schema(),
        Optional(SqlitePartition("id", 4, lo=Int64(0), hi=Int64(999))),
    )
    assert_equal(ranged.fingerprint, UInt64(9061114438605739132))
    assert_equal(ranged.params.get_i64("partition_lo", Int64(-1)), Int64(0))
    assert_equal(ranged.params.get_i64("partition_hi", Int64(-1)), Int64(999))
    # The params builder agrees with the typed builder.
    var from_params = sqlite_binding_from_params(
        sqlite_query_kind_id(), _partitioned(), Schema()
    )
    assert_equal(from_params.fingerprint, UInt64(14423190457570933521))


def test_a_binding_of_the_earlier_form_keeps_its_fingerprint() raises:
    """A plan written before the partition params existed decodes to the
    binding it always had: no partition param, the same fingerprint."""
    var b = sqlite_binding_from_params(sqlite_query_kind_id(), _params(), Schema())
    assert_false(b.params.has("partition_column"))
    assert_equal(b.params.num_params(), 2)
    var typed = sqlite_query_binding(
        "/data/shop.db", _QUERY, List[ParamValue](), Schema()
    )
    assert_equal(b.fingerprint, typed.fingerprint)


def test_partition_params_come_together_or_not_at_all() raises:
    var num_alone = _params()
    num_alone.put_i64("partition_num", Int64(2))
    assert_equal(
        _error(sqlite_query_kind_id(), num_alone),
        _refusal("the param 'partition_num' needs the param 'partition_column'"),
    )
    var range_alone = _params()
    range_alone.put_i64("partition_lo", Int64(0))
    range_alone.put_i64("partition_hi", Int64(9))
    assert_equal(
        _error(sqlite_query_kind_id(), range_alone),
        _refusal("the param 'partition_hi' needs the param 'partition_column'"),
    )
    var column_alone = _params()
    column_alone.put_str("partition_column", "id")
    assert_equal(
        _error(sqlite_query_kind_id(), column_alone),
        _refusal("the param 'partition_column' needs the param 'partition_num'"),
    )
    var lo_alone = _partitioned()
    lo_alone.put_i64("partition_lo", Int64(0))
    assert_equal(
        _error(sqlite_query_kind_id(), lo_alone),
        _refusal("the param 'partition_lo' needs the param 'partition_hi'"),
    )
    var hi_alone = _partitioned()
    hi_alone.put_i64("partition_hi", Int64(0))
    assert_equal(
        _error(sqlite_query_kind_id(), hi_alone),
        _refusal("the param 'partition_hi' needs the param 'partition_lo'"),
    )


def test_partition_values_out_of_their_domain_are_refused() raises:
    var empty = _partitioned()
    empty.put_str("partition_column", "")
    assert_equal(
        _error(sqlite_query_kind_id(), empty),
        _refusal("the param 'partition_column' is empty"),
    )
    var zero = _partitioned()
    zero.put_i64("partition_num", Int64(0))
    assert_equal(
        _error(sqlite_query_kind_id(), zero),
        _refusal("the param 'partition_num' must be at least 1, not 0"),
    )
    var reversed = _partitioned()
    reversed.put_i64("partition_lo", Int64(5))
    reversed.put_i64("partition_hi", Int64(4))
    assert_equal(
        _error(sqlite_query_kind_id(), reversed),
        _refusal("the param 'partition_lo' (5) is above the param 'partition_hi' (4)"),
    )
    var one_value = _partitioned()
    one_value.put_i64("partition_lo", Int64(4))
    one_value.put_i64("partition_hi", Int64(4))
    assert_equal(_error(sqlite_query_kind_id(), one_value), "<no error>")


def test_partition_params_of_the_wrong_type_are_refused() raises:
    var column = _partitioned()
    column.put_i64("partition_column", Int64(1))
    assert_equal(
        _error(sqlite_query_kind_id(), column),
        _refusal("the param 'partition_column' must be a string, not an int64"),
    )
    var num = _partitioned()
    num.put_str("partition_num", "4")
    assert_equal(
        _error(sqlite_query_kind_id(), num),
        _refusal("the param 'partition_num' must be an int64, not a string"),
    )
    var lo = _partitioned()
    lo.put_f64("partition_lo", 0.0)
    lo.put_i64("partition_hi", Int64(9))
    assert_equal(
        _error(sqlite_query_kind_id(), lo),
        _refusal("the param 'partition_lo' must be an int64, not a float64"),
    )
    var hi = _partitioned()
    hi.put_i64("partition_lo", Int64(0))
    hi.put_bool("partition_hi", True)
    assert_equal(
        _error(sqlite_query_kind_id(), hi),
        _refusal("the param 'partition_hi' must be an int64, not a bool"),
    )


def test_the_table_kind_defines_no_partition_param() raises:
    var t = ScanParams()
    t.put_str("path", "/data/shop.db")
    t.put_str("table", "orders")
    t.put_str("partition_column", "id")
    t.put_i64("partition_num", Int64(2))
    assert_equal(
        _error(sqlite_table_kind_id(), t),
        "DATABASE_LOCATION_REFUSED: decode komira.sqlite.table: the param"
        " 'partition_column' is not defined by this kind",
    )


# ---- the resolver -----------------------------------------------------------------


def _shop() raises -> String:
    var path = mkdtemp() + "/shop.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    var stmts: List[String] = [
        String("CREATE TABLE orders (id INTEGER, region TEXT)"),
        String("INSERT INTO orders VALUES (7, 'eu')"),
        String("INSERT INTO orders VALUES (NULL, 'us')"),
        String("INSERT INTO orders VALUES (-5, 'eu')"),
        String("INSERT INTO orders VALUES (3, NULL)"),
        String("INSERT INTO orders VALUES (100, 'us')"),
        String("INSERT INTO orders VALUES (0, 'eu')"),
    ]
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())
    return path^


def _on(path: String, var p: ScanParams) -> ScanParams:
    p.put_str("path", String(path))
    return p^


def _ids(
    r: ErasedScanMorselResolver, params: ScanParams, limit: Int64 = -1
) raises -> String:
    """The first column of the read's rows, comma-separated, `null` for a
    NULL, in the order read."""
    var reactor = _reactor()
    var b = r.build_binding(params)
    var opened = r.open_scan(ScanRequest(b^, None, None, limit), reactor)
    var out = String()
    for k in range(opened.num_batches()):
        ref batch = opened.batches[][k]
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += "null" if col.is_null(i) else String(col.get(i))
    return out^


def test_a_partitioned_read_returns_the_rows_of_one_read() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    assert_equal(_ids(r, _on(path, _params())), "7,null,-5,3,100,0")
    # (0, 9) in 3 ranges, cut at 3 and 6: -5 below the range and 100 above it
    # are read once, the NULL with the first range.
    var ranged = _on(path, _partitioned())
    ranged.put_i64("partition_num", Int64(3))
    ranged.put_i64("partition_lo", Int64(0))
    ranged.put_i64("partition_hi", Int64(9))
    assert_equal(_ids(r, ranged), "null,-5,0,3,7,100")
    # No range: MIN -5 and MAX 100, 4 ranges cut at 21, 48 and 74.
    assert_equal(_ids(r, _on(path, _partitioned())), "7,null,-5,3,0,100")


def test_a_row_limit_counts_rows_across_the_ranges() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    assert_equal(_ids(r, _on(path, _partitioned()), Int64(3)), "7,null,-5")
    assert_equal(_ids(r, _on(path, _partitioned()), Int64(0)), "")


def test_a_build_learns_the_columns_and_keeps_the_partition() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var b = r.build_binding(_on(path, _partitioned()))
    assert_equal(b.schema.num_columns(), 1)
    assert_equal(b.schema.field_name(0), "id")
    assert_equal(b.params.get_str("partition_column"), "id")
    assert_equal(b.params.get_i64("partition_num"), Int64(4))
    var typed = sqlite_query_binding(
        path,
        _QUERY,
        List[ParamValue](),
        b.schema,
        Optional(SqlitePartition("id", 4)),
    )
    assert_equal(b.fingerprint, typed.fingerprint)


def test_a_build_refuses_a_partition_column_that_is_not_an_integer() raises:
    var path = _shop()
    var r = sqlite_query_resolver(0)
    var p = _on(path, _partitioned())
    p.put_str("query", "SELECT id, region FROM orders")
    p.put_str("partition_column", "region")
    var msg = String("<no error>")
    try:
        _ = r.build_binding(p)
    except e:
        msg = String(e)
    assert_equal(
        msg,
        String("DATABASE_PARTITION_UNSUPPORTED: read sqlite:")
        + path
        + " column=region: partition_on needs a column whose declared type"
        " reads as BIGINT, and its declared type is 'TEXT'",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

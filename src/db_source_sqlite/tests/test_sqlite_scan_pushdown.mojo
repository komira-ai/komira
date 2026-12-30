# Filter and head pushdown into the table kind (docs/design/database_source.md,
# "Pushdown"), through `SqliteScanResolver` as an engine calls it: for each row
# of the pushdown table, the exact SQL the open runs (`remote_sql`, the
# statement `open_scan` prepares) and the rows the database returns, which are
# exactly the rows komira's filter keeps when the predicate is pushed, and
# every row when it is not. A resolver built with `pushdown=False` writes no
# WHERE and no LIMIT. The query kind takes nothing pushed. Database files are
# built in this run's scratch directory; the busy timeout is 0.

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import SqliteScanResolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ScanRequest
from plan_expr.expr import (
    BIN_ADD,
    BIN_AND,
    BIN_EQ,
    BIN_GE,
    BIN_GT,
    BIN_LE,
    BIN_LT,
    BIN_NE,
    BIN_OR,
    UN_IS_NULL,
    UN_NOT,
    Expr,
)
from plan_expr.scalar_value import ScalarValue
from scan_source.scan_binding import ScanBinding
from scan_source.scan_params import ParamValue, ScanParams

comptime RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


comptime _BARE = 'SELECT * FROM "orders"'
comptime _EVERY_ROW = "1,2,3,4,5"


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _shop() raises -> String:
    """`orders`, one column of each type the reader maps, and a NULL row. By
    bytes 'EU' < 'eu' < 'us'. `tag` is declared JSON: VARCHAR to komira,
    NUMERIC affinity to SQLite."""
    var path = mkdtemp() + "/shop.db"
    var ddl: List[String] = [
        String(
            "CREATE TABLE orders (id INTEGER, region TEXT, cents REAL, day DATE,"
            " at TIMESTAMP, raw BLOB, tag JSON)"
        ),
        String(
            "INSERT INTO orders VALUES (1, 'eu', 10.5, '2026-10-01',"
            " '2026-10-01 10:00:00', x'01', '+')"
        ),
        String(
            "INSERT INTO orders VALUES (2, 'us', 20.5, '2026-10-02',"
            " '2026-10-02 10:00:00', x'02', 'abc')"
        ),
        String(
            "INSERT INTO orders VALUES (3, 'eu', 30.5, '2026-10-03',"
            " '2026-10-03 10:00:00', x'03', '+')"
        ),
        String(
            "INSERT INTO orders VALUES (4, 'EU', 40.5, '2026-10-04',"
            " '2026-10-04 10:00:00', x'04', 'abc')"
        ),
        String("INSERT INTO orders VALUES (5, NULL, NULL, NULL, NULL, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    return path^


def _table_binding(r: SqliteScanResolver, path: String) raises -> ScanBinding:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", "orders")
    return r.build_binding(p)


def _col(name: String) -> Expr:
    return Expr.col_ref(name)


def _int(v: Int) -> Expr:
    return Expr.literal(ScalarValue.from_int(v))


def _str(s: String) -> Expr:
    return Expr.literal(ScalarValue.from_string(s))


def _cmp(op: UInt8, var l: Expr, var r: Expr) -> Expr:
    return Expr.binary(op, l^, r^)


def _request(
    b: ScanBinding,
    pred: Optional[Expr],
    limit: Int = -1,
    projection: Optional[List[String]] = None,
) -> ScanRequest:
    var p: Optional[Expr] = None
    if pred:
        p = Optional(pred.value().copy())
    return ScanRequest(b.copy(), projection.copy(), p^, Int64(limit))


def _ids(r: SqliteScanResolver, var req: ScanRequest) raises -> String:
    """The `id` (column 0) of every row `open_scan` returns, joined by
    commas."""
    var reactor = _reactor()
    var opened = r.open_scan(req^, reactor)
    var out = String()
    for i in range(opened.num_batches()):
        ref batch = opened.batches[][i]
        var ids = batch.column_at(0).as_primitive[DType.int64]()
        for j in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += String(ids.get(j))
    return out^


def _assert_pushed(
    r: SqliteScanResolver,
    off: SqliteScanResolver,
    b: ScanBinding,
    var pred: Expr,
    sql: String,
    ids: String,
) raises:
    """`pred` is written as `sql`; the database returns exactly `ids` (the
    rows the filter keeps), and with pushdown off it returns every row."""
    var p = Optional(pred^)
    assert_equal(r.remote_sql(_request(b, p)), sql)
    assert_equal(_ids(r, _request(b, p)), ids)
    assert_equal(off.remote_sql(_request(b, p)), String(_BARE))
    assert_equal(_ids(off, _request(b, p)), String(_EVERY_ROW))


def _assert_not_pushed(
    r: SqliteScanResolver, b: ScanBinding, var pred: Expr, what: String
) raises:
    var p = Optional(pred^)
    assert_equal(r.remote_sql(_request(b, p)), String(_BARE), what)
    assert_equal(_ids(r, _request(b, p)), String(_EVERY_ROW), what)


# -----------------------------------------------------------------------------
# Pushed
# -----------------------------------------------------------------------------
def test_each_integer_comparison_is_pushed_with_the_literal_on_either_side() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(r, path)
    var ops: List[UInt8] = [BIN_EQ, BIN_NE, BIN_LT, BIN_LE, BIN_GT, BIN_GE]
    var spelled: List[String] = ["=", "<>", "<", "<=", ">", ">="]
    # `3 <op> id` is `id <flipped> 3`.
    var flipped: List[String] = ["=", "<>", ">", ">=", "<", "<="]
    var kept: List[String] = ["3", "1,2,4,5", "1,2", "1,2,3", "4,5", "3,4,5"]
    var kept_flipped: List[String] = ["3", "1,2,4,5", "4,5", "3,4,5", "1,2", "1,2,3"]
    for i in range(len(ops)):
        _assert_pushed(
            r,
            off,
            b,
            _cmp(ops[i], _col("id"), _int(3)),
            String(_BARE) + ' WHERE "id" ' + spelled[i] + " ?1",
            kept[i],
        )
        _assert_pushed(
            r,
            off,
            b,
            _cmp(ops[i], _int(3), _col("id")),
            String(_BARE) + ' WHERE "id" ' + flipped[i] + " ?1",
            kept_flipped[i],
        )


def test_each_text_comparison_is_pushed_under_the_binary_collation() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(r, path)
    var ops: List[UInt8] = [BIN_EQ, BIN_NE, BIN_LT, BIN_LE, BIN_GT, BIN_GE]
    var spelled: List[String] = ["=", "<>", "<", "<=", ">", ">="]
    var kept: List[String] = ["1,3", "2,4", "4", "1,3,4", "2", "1,2,3"]
    for i in range(len(ops)):
        _assert_pushed(
            r,
            off,
            b,
            _cmp(ops[i], _col("region"), _str("eu")),
            String(_BARE) + ' WHERE "region" COLLATE BINARY ' + spelled[i] + " ?1",
            kept[i],
        )


def test_an_in_list_on_an_integer_and_on_a_text_column_is_pushed() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(r, path)
    var ints: List[ScalarValue] = [
        ScalarValue.from_int(4), ScalarValue.from_int32(1), ScalarValue.from_uint32(9)
    ]
    _assert_pushed(
        r,
        off,
        b,
        Expr.in_list_node(_col("id"), ints^),
        String(_BARE) + ' WHERE "id" IN (?1, ?2, ?3)',
        "1,4",
    )
    var texts: List[ScalarValue] = [
        ScalarValue.from_string("us"), ScalarValue.from_string("EU")
    ]
    _assert_pushed(
        r,
        off,
        b,
        Expr.in_list_node(_col("region"), texts^),
        String(_BARE) + ' WHERE "region" COLLATE BINARY IN (?1, ?2)',
        "2,4",
    )


def test_a_conjunction_pushes_its_pushable_conjuncts_in_order() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(r, path)
    var pred = _cmp(
        BIN_AND,
        _cmp(
            BIN_AND,
            _cmp(BIN_GT, _col("id"), _int(1)),
            _cmp(
                BIN_GT, _col("cents"), Expr.literal(ScalarValue.from_float(1.0))
            ),
        ),
        _cmp(BIN_EQ, _col("region"), _str("eu")),
    )
    _assert_pushed(
        r,
        off,
        b,
        pred^,
        String(_BARE) + ' WHERE "id" > ?1 AND "region" COLLATE BINARY = ?2',
        "3",
    )


def test_the_64_bit_limits_and_narrow_integer_literals_are_pushed() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(r, path)
    _assert_pushed(
        r,
        off,
        b,
        _cmp(BIN_GT, _col("id"), Expr.literal(ScalarValue.from_int64(Int64.MIN))),
        String(_BARE) + ' WHERE "id" > ?1',
        "1,2,3,4,5",
    )
    _assert_pushed(
        r,
        off,
        b,
        _cmp(BIN_GE, _col("id"), Expr.literal(ScalarValue.from_int64(Int64.MAX))),
        String(_BARE) + ' WHERE "id" >= ?1',
        "",
    )
    _assert_pushed(
        r,
        off,
        b,
        _cmp(BIN_EQ, _col("id"), Expr.literal(ScalarValue.from_int8(Int8(2)))),
        String(_BARE) + ' WHERE "id" = ?1',
        "2",
    )
    _assert_pushed(
        r,
        off,
        b,
        _cmp(BIN_EQ, _col("id"), Expr.literal(ScalarValue.from_uint16(UInt16(5)))),
        String(_BARE) + ' WHERE "id" = ?1',
        "5",
    )


# -----------------------------------------------------------------------------
# Not pushed
# -----------------------------------------------------------------------------
def test_a_float_date_timestamp_or_blob_column_takes_nothing_pushed() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var b = _table_binding(r, path)
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_GT, _col("cents"), Expr.literal(ScalarValue.from_float(15.0))),
        "a float column",
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_GT, _col("cents"), _int(15)),
        "a float column against an integer",
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _col("day"), Expr.literal(ScalarValue.date32(Int32(20727)))),
        "a date column",
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_EQ, _col("day"), _str("2026-10-01")), "a date column as text"
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(
            BIN_GT,
            _col("at"),
            Expr.literal(ScalarValue.timestamp_micros(Int64(0))),
        ),
        "a timestamp column",
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _col("raw"), Expr.literal(ScalarValue.from_binary(String("a")))),
        "a blob column",
    )


def test_a_text_column_without_text_affinity_takes_nothing_pushed() raises:
    """`tag` reads as VARCHAR, but SQLite would compare it with NUMERIC
    affinity: '+' < '5' by bytes, and not in SQLite once '5' became 5."""
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var b = _table_binding(r, path)
    _assert_not_pushed(
        r, b, _cmp(BIN_LT, _col("tag"), _str("5")), "a NUMERIC-affinity column"
    )


def test_a_literal_of_another_type_than_its_column_is_not_pushed() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var b = _table_binding(r, path)
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _col("id"), Expr.literal(ScalarValue.from_float(2.0))),
        "a float literal on an integer column",
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_EQ, _col("id"), _str("2")), "a text literal on an integer column"
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_EQ, _col("region"), _int(2)), "an integer literal on a text column"
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _col("id"), Expr.literal(ScalarValue.from_bool(True))),
        "a bool literal",
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_LT, _col("id"), Expr.literal(ScalarValue.from_uint64(UInt64.MAX))),
        "a uint64 literal",
    )
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _col("id"), Expr.literal(ScalarValue.null(DType.int64))),
        "a NULL literal",
    )


def test_a_shape_other_than_column_against_literal_is_not_pushed() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var b = _table_binding(r, path)
    _assert_not_pushed(
        r,
        b,
        _cmp(
            BIN_OR,
            _cmp(BIN_EQ, _col("id"), _int(1)),
            _cmp(BIN_EQ, _col("id"), _int(2)),
        ),
        "an OR",
    )
    _assert_not_pushed(
        r, b, Expr.unary(UN_NOT, _cmp(BIN_EQ, _col("id"), _int(1))), "a NOT"
    )
    _assert_not_pushed(r, b, Expr.unary(UN_IS_NULL, _col("region")), "an IS NULL")
    _assert_not_pushed(r, b, _cmp(BIN_LE, _col("id"), _col("id")), "two columns")
    _assert_not_pushed(r, b, _cmp(BIN_EQ, _int(1), _int(1)), "two literals")
    _assert_not_pushed(
        r,
        b,
        _cmp(BIN_EQ, _cmp(BIN_ADD, _col("id"), _int(1)), _int(2)),
        "arithmetic on the column",
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_ADD, _col("id"), _int(1)), "an operator that is no comparison"
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_EQ, Expr.left("id"), _int(1)), "a side-qualified column"
    )
    _assert_not_pushed(
        r, b, _cmp(BIN_EQ, _col("gone"), _int(1)), "a column the binding lacks"
    )
    var with_null: List[ScalarValue] = [
        ScalarValue.from_int(1), ScalarValue.null(DType.int64)
    ]
    _assert_not_pushed(
        r, b, Expr.in_list_node(_col("id"), with_null^), "an IN list with a NULL"
    )
    _assert_not_pushed(
        r,
        b,
        Expr.in_list_node(_col("id"), List[ScalarValue]()),
        "an empty IN list",
    )
    var floats: List[ScalarValue] = [ScalarValue.from_float(10.5)]
    _assert_not_pushed(
        r, b, Expr.in_list_node(_col("cents"), floats^), "an IN list on a float column"
    )
    var ones: List[ScalarValue] = [ScalarValue.from_int(1)]
    _assert_not_pushed(
        r, b, Expr.in_list_node(_int(1), ones^), "an IN list over a literal"
    )


# -----------------------------------------------------------------------------
# Head, the query kind, and pushdown off
# -----------------------------------------------------------------------------
def test_head_is_a_limit_only_when_the_request_has_no_predicate() raises:
    var path = _shop()
    var r = SqliteScanResolver(False, 0)
    var b = _table_binding(r, path)
    var none = Optional[Expr]()
    assert_equal(r.remote_sql(_request(b, none, 2)), String(_BARE) + " LIMIT 2")
    assert_equal(_ids(r, _request(b, none, 2)), "1,2")
    var cols: List[String] = ["id"]
    var projected = Optional(cols^)
    assert_equal(
        r.remote_sql(_request(b, none, 2, projected)),
        'SELECT "id" FROM "orders" LIMIT 2',
    )
    assert_equal(_ids(r, _request(b, none, 2, projected)), "1,2")
    var pushed = Optional(_cmp(BIN_GT, _col("id"), _int(1)))
    assert_equal(
        r.remote_sql(_request(b, pushed, 1)), String(_BARE) + ' WHERE "id" > ?1'
    )
    assert_equal(_ids(r, _request(b, pushed, 1)), "2,3,4,5")
    var kept_above = Optional(
        _cmp(BIN_GT, _col("cents"), Expr.literal(ScalarValue.from_float(1.0)))
    )
    assert_equal(r.remote_sql(_request(b, kept_above, 1)), String(_BARE))
    assert_equal(_ids(r, _request(b, kept_above, 1)), String(_EVERY_ROW))


def test_a_query_read_takes_no_predicate_and_no_limit_into_its_text() raises:
    var path = _shop()
    var r = SqliteScanResolver(True, 0)
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("query", "SELECT id, region FROM orders WHERE id <> ?")
    p.put("arg.0", ParamValue.of_i64(2))
    var b = r.build_binding(p)
    var pred = Optional(_cmp(BIN_EQ, _col("region"), _str("eu")))
    var text = String("SELECT id, region FROM orders WHERE id <> ?")
    assert_equal(r.remote_sql(_request(b, pred, 1)), text)
    assert_equal(_ids(r, _request(b, pred, 1)), "1,3,4,5")
    var none = Optional[Expr]()
    assert_equal(r.remote_sql(_request(b, none, 2)), text)
    assert_equal(_ids(r, _request(b, none, 2)), "1,3")


def test_with_pushdown_off_no_where_and_no_limit_is_written() raises:
    var path = _shop()
    var off = SqliteScanResolver(False, 0, pushdown=False)
    var b = _table_binding(off, path)
    var pred = Optional(_cmp(BIN_EQ, _col("id"), _int(1)))
    assert_equal(off.remote_sql(_request(b, pred, 1)), String(_BARE))
    assert_equal(_ids(off, _request(b, pred, 1)), String(_EVERY_ROW))
    var none = Optional[Expr]()
    assert_equal(off.remote_sql(_request(b, none, 2)), String(_BARE))
    assert_equal(_ids(off, _request(b, none, 2)), String(_EVERY_ROW))
    var q = SqliteScanResolver(True, 0, pushdown=False)
    var qp = ScanParams()
    qp.put_str("path", String(path))
    qp.put_str("query", "SELECT id FROM orders")
    var qb = q.build_binding(qp)
    assert_equal(_ids(q, _request(qb, none, 2)), String(_EVERY_ROW))


def test_remote_sql_refuses_a_binding_of_another_kind() raises:
    var path = _shop()
    var t = SqliteScanResolver(False, 0)
    var q = SqliteScanResolver(True, 0)
    var b = _table_binding(t, path)
    var refused = String("<no error>")
    try:
        _ = q.remote_sql(_request(b, Optional[Expr]()))
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.sqlite.query' (id"
        " 1131527260) refuses to describe a binding of kind"
        " 'komira.sqlite.table' (id 238064540)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

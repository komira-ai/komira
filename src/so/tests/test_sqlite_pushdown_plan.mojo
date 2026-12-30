# Filter and head pushdown into a SQLite table read, end to end: a frame's plan
# (a filter or a limit over a `komira.sqlite.table` scan) run by an engine
# (`run_plan`) whose table kind records, for each open, the SQL it sends
# (`SqliteScanResolver.remote_sql` of the request the engine built) and the
# rows the database returned. Each plan runs twice, once on an engine whose
# kind pushes and once on one built with `pushdown=False`, and the answers are
# compared row for row. The database file is made in this run's scratch
# directory (`SqliteDatabase`, no committed fixture).
#
# What each test proves:
#   * test_a_filter_on_an_integer_column_is_sent_and_answers_the_same_rows:
#     `id > 2` reaches the database as `WHERE "id" > ?1`, the database returns
#     only the kept rows, and the answer equals the unpushed one.
#   * test_a_text_range_is_sent_under_binary_and_answers_the_same_rows:
#     `region < 'eu'` is sent with COLLATE BINARY, and the answer keeps 'EU',
#     which sorts before 'eu' by bytes, as the unpushed answer does.
#   * test_a_float_conjunct_stays_above_the_scan: `id >= 2 AND cents > 15.0`
#     sends only the integer conjunct; komira applies both.
#   * test_a_head_over_the_scan_is_sent_as_a_limit: `head(2)` reaches the
#     database as `LIMIT 2` and answers the same two rows.
#   * test_a_head_over_a_filter_sends_no_limit: `head(1)` over `id > 1` sends
#     the WHERE but no LIMIT, and answers the same row.
from std.memory import ArcPointer
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_true

from arrow.record_batch import RecordBatch
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import SqliteScanResolver, sqlite_table_binding
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import (
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from plan_expr.expr import BIN_AND, BIN_GE, BIN_GT, BIN_LT, Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan
from scan_source.scan_binding import SCAN_EPOCH_NONE, ScanBinding
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SourceVariant
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import run_plan

comptime RT = BlockingRuntime[NoopSink]


struct _Log(Movable):
    var sql: List[String]
    var rows: List[Int]

    def __init__(out self):
        self.sql = List[String]()
        self.rows = List[Int]()


struct _Recording(ScanMorselResolver, Movable, Deinitable):
    """The table kind, recording what each open sends and returns."""

    var _inner: SqliteScanResolver
    var _log: ArcPointer[_Log]

    def __init__(out self, pushdown: Bool, log: ArcPointer[_Log]):
        self._inner = SqliteScanResolver(False, 0, pushdown=pushdown)
        self._log = log.copy()

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        return self._inner.resolve_snapshot(binding)

    def descriptor(self) -> ScanKindDescriptor:
        return self._inner.descriptor()

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        return self._inner.build_binding(params)

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        self._log[].sql.append(self._inner.remote_sql(req))
        var opened = self._inner.open_scan(req, reactor)
        self._log[].rows.append(opened.num_rows())
        return opened^


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _shop(name: String) raises -> String:
    """`orders (id INTEGER, region TEXT, cents REAL)` with five rows; by bytes
    'EU' < 'eu' < 'us'."""
    var path = mkdtemp() + "/" + name
    var ddl: List[String] = [
        String("CREATE TABLE orders (id INTEGER, region TEXT, cents REAL)"),
        String("INSERT INTO orders VALUES (1, 'eu', 10.5)"),
        String("INSERT INTO orders VALUES (2, 'us', 20.5)"),
        String("INSERT INTO orders VALUES (3, 'eu', 30.5)"),
        String("INSERT INTO orders VALUES (4, 'EU', 5.5)"),
        String("INSERT INTO orders VALUES (5, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    return path


def _scan(path: String) raises -> LogicalPlan:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", "orders")
    var schema = SqliteScanResolver(False, 0).build_binding(p).schema.copy()
    var binding = sqlite_table_binding(path, "orders", schema.copy())
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), schema^
    )


def _render(batches: List[RecordBatch]) raises -> String:
    """`id:region` of every row, `;`-separated; a NULL region is `null`."""
    var out = String()
    for i in range(len(batches)):
        ref batch = batches[i]
        var ids = batch.column_at(0).as_primitive[DType.int64]()
        ref regions = batch.column_at(1)
        var texts = regions.as_string()
        for j in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ";"
            out += String(ids.get(j)) + ":"
            if regions.is_null_at(j):
                out += "null"
            else:
                out += texts.get(j)
    return out^


struct _Run(Movable):
    var answer: String
    var sql: String
    var rows: Int

    def __init__(out self, var answer: String, var sql: String, rows: Int):
        self.answer = answer^
        self.sql = sql^
        self.rows = rows


def _run(pushdown: Bool, var plan: LogicalPlan) raises -> _Run:
    """`plan` on a fresh engine: its answer, and the one open's SQL and the
    rows the database returned."""
    var log = ArcPointer(_Log())
    var ctx = EngineContext(EngineOptions(worker_count=2))
    ctx.register_scan_kind(ErasedScanMorselResolver.erase(_Recording(pushdown, log)))
    var outcome = run_plan(ctx, plan^)
    assert_true(outcome.ok(), "the plan runs")
    assert_equal(len(log[].sql), 1)
    return _Run(_render(outcome.batches), log[].sql[0], log[].rows[0])


def _col(name: String) -> Expr:
    return Expr.col_ref(name)


def _int(v: Int) -> Expr:
    return Expr.literal(ScalarValue.from_int(v))


def _assert_same_answer(
    var pushed: LogicalPlan,
    var unpushed: LogicalPlan,
    sql: String,
    rows: Int,
    answer: String,
) raises:
    """`pushed` (on an engine whose kind pushes) sends `sql` and gets `rows`
    rows back; `unpushed` (the same plan, on an engine with pushdown off)
    sends the bare SELECT and gets every row; both answer `answer`."""
    var on = _run(True, pushed^)
    var off = _run(False, unpushed^)
    assert_equal(on.sql, sql)
    assert_equal(on.rows, rows)
    assert_equal(off.sql, 'SELECT * FROM "orders"')
    assert_equal(off.rows, 5)
    assert_equal(on.answer, off.answer)
    assert_equal(on.answer, answer)


def _id_above_two(path: String) raises -> LogicalPlan:
    return LogicalPlan.filter(
        Expr.binary(BIN_GT, _col("id"), _int(2)), _scan(path)
    )


def test_a_filter_on_an_integer_column_is_sent_and_answers_the_same_rows() raises:
    var path = _shop("int.db")
    _assert_same_answer(
        _id_above_two(path),
        _id_above_two(path),
        'SELECT * FROM "orders" WHERE "id" > ?1',
        3,
        "3:eu;4:EU;5:null",
    )


def _region_below_eu(path: String) raises -> LogicalPlan:
    return LogicalPlan.filter(
        Expr.binary(BIN_LT, _col("region"), Expr.literal(ScalarValue.from_string("eu"))),
        _scan(path),
    )


def test_a_text_range_is_sent_under_binary_and_answers_the_same_rows() raises:
    var path = _shop("text.db")
    _assert_same_answer(
        _region_below_eu(path),
        _region_below_eu(path),
        'SELECT * FROM "orders" WHERE "region" COLLATE BINARY < ?1',
        1,
        "4:EU",
    )


def _id_and_cents(path: String) raises -> LogicalPlan:
    return LogicalPlan.filter(
        Expr.binary(
            BIN_AND,
            Expr.binary(BIN_GE, _col("id"), _int(2)),
            Expr.binary(
                BIN_GT, _col("cents"), Expr.literal(ScalarValue.from_float(15.0))
            ),
        ),
        _scan(path),
    )


def test_a_float_conjunct_stays_above_the_scan() raises:
    var path = _shop("float.db")
    _assert_same_answer(
        _id_and_cents(path),
        _id_and_cents(path),
        'SELECT * FROM "orders" WHERE "id" >= ?1',
        4,
        "2:us;3:eu",
    )


def _head_two(path: String) raises -> LogicalPlan:
    return LogicalPlan.limit(2, _scan(path))


def test_a_head_over_the_scan_is_sent_as_a_limit() raises:
    var path = _shop("head.db")
    _assert_same_answer(
        _head_two(path),
        _head_two(path),
        'SELECT * FROM "orders" LIMIT 2',
        2,
        "1:eu;2:us",
    )


def _head_over_filter(path: String) raises -> LogicalPlan:
    return LogicalPlan.limit(
        1,
        LogicalPlan.filter(Expr.binary(BIN_GT, _col("id"), _int(1)), _scan(path)),
    )


def test_a_head_over_a_filter_sends_no_limit() raises:
    var path = _shop("head_filter.db")
    _assert_same_answer(
        _head_over_filter(path),
        _head_over_filter(path),
        'SELECT * FROM "orders" WHERE "id" > ?1',
        4,
        "2:us",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# run_plan over a registered open scan kind
# =============================================================================
#
# Covers: `EngineContext.register_scan_kind` and the two steps `run_plan_batch`
# adds for a scan of such a kind: its columns learned at `bind`
# (`learn_binding_columns`) and its rows read through the kind at `execute`
# (`resolve_plan_binding_leaves`). The kind is a stub that knows two INT64
# columns `a` and `b` and serves three rows, and records what it was asked.
#
# What each test proves:
#   * test_a_second_resolver_for_a_kind_is_refused: registering a kind twice on
#     one context raises `SCAN_KIND_ALREADY_REGISTERED`, word for word.
#   * test_a_plan_with_no_columns_learns_them_and_reads_no_row: a LIMIT 0 over
#     a scan with no columns answers no rows and the kind's two columns, and
#     the kind is opened once with limit 0.
#   * test_a_scan_answers_the_kinds_rows: a scan with the learned columns
#     answers the kind's three rows, the kind opened with no limit.
#   * test_a_scan_of_a_kind_nothing_serves_takes_the_old_path: a scan of
#     another kind on a context that serves the stub is refused at `lower`
#     (`LOWERING_UNCUTTABLE_NODE`, naming the kind) and the stub is never built
#     or opened.
#   * test_a_from_less_select_beside_a_served_kind_runs: run_sql over a table
#     of the stub kind joined with a FROM-less derived table, and filtered by
#     a comparison with a scalar subquery (a global max over a FROM-less
#     derived table), answers the stub's rows with the literal values: the one-row relation (a series binding) is left
#     to lowering, not refused as a kind no resolver serves.
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_true

from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from containers.slab import Slab
from plan_ir.logical_plan import LogicalPlan
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import (
    ScanBinding,
    SCAN_EPOCH_NONE,
    SNAPSHOT_LIVE,
    scan_kind_id,
)
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import ScanParams
from scan_source.source_variant import SourceVariant
from morsel.scan_morsel_resolver import (
    ErasedScanMorselResolver,
    SCAN_KIND_ALREADY_REGISTERED,
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import STEP_LOWER, SqlOutcome, run_plan
from sdk_exec.engine_sql import run_sql

comptime _KIND: String = "komira.test.run_plan_kind"
comptime _OTHER: String = "komira.test.run_plan_other"


struct _Tally(Movable):
    var builds: Int
    var opens: Int
    var last_limit: Int64

    def __init__(out self):
        self.builds = 0
        self.opens = 0
        self.last_limit = Int64(-2)


def _schema_ab() -> Schema:
    return Schema.from_fields_2(
        Field("a", DType.int64, True), Field("b", DType.int64, True)
    )


def _col(base: Int) raises -> Column[]:
    var vals = List[Scalar[DType.int64]]()
    for i in range(3):
        vals.append(Scalar[DType.int64](Int64(base + i)))
    var arr = PrimitiveArray[DType.int64].from_list(vals^)
    return Column.from_primitive[DType.int64](arr^)


def _binding(
    kind_name: String, params: ScanParams, var schema: Schema
) -> ScanBinding:
    var fp = params.hash_into(UInt64(scan_kind_id(kind_name)))
    return ScanBinding(
        kind_id=scan_kind_id(kind_name),
        kind_name=String(kind_name),
        name=params.get_str(String("topic")),
        params=params.copy(),
        schema=schema^,
        fingerprint=fp,
        structural_id=fp,
        gate=PushdownGate.reject_all(),
        snapshot_policy=SNAPSHOT_LIVE,
    )


struct _Stub(ScanMorselResolver, Movable, Deinitable):
    var _tally: ArcPointer[_Tally]

    def __init__(out self, tally: ArcPointer[_Tally]):
        self._tally = tally.copy()

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        return UInt64(1)

    def descriptor(self) -> ScanKindDescriptor:
        return ScanKindDescriptor(
            kind_name=String(_KIND),
            gate=PushdownGate.reject_all(),
            snapshot_policy=SNAPSHOT_LIVE,
        )

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        self._tally[].builds += 1
        return _binding(_KIND, params, _schema_ab())

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        self._tally[].opens += 1
        self._tally[].last_limit = req.limit
        var batches = Slab[RecordBatch]()
        batches.append(
            RecordBatch.from_typed_columns_2(_schema_ab(), _col(0), _col(10))
        )
        return ScanOpened(ArcPointer(batches^), ScanParams())


def _scan(kind_name: String, var schema: Schema) raises -> LogicalPlan:
    var p = ScanParams()
    p.put_str(String("topic"), String("orders"))
    var binding = _binding(kind_name, p, schema.copy())
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), schema^
    )


def _context(tally: ArcPointer[_Tally]) raises -> EngineContext:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    ctx.register_scan_kind(ErasedScanMorselResolver.erase(_Stub(tally)))
    return ctx^


def test_a_second_resolver_for_a_kind_is_refused() raises:
    var tally = ArcPointer(_Tally())
    var ctx = _context(tally)
    var raised = String()
    try:
        ctx.register_scan_kind(ErasedScanMorselResolver.erase(_Stub(tally)))
    except e:
        raised = String(e)
    assert_equal(
        raised,
        String(SCAN_KIND_ALREADY_REGISTERED)
        + String(": scan kind id ")
        + String(scan_kind_id(String(_KIND)))
        + String(" is already served by '")
        + String(_KIND)
        + String("'; refusing a second resolver for '")
        + String(_KIND)
        + String("'. One kind, one store."),
    )


def test_a_plan_with_no_columns_learns_them_and_reads_no_row() raises:
    var tally = ArcPointer(_Tally())
    var ctx = _context(tally)
    var outcome = run_plan(
        ctx, LogicalPlan.limit(0, _scan(String(_KIND), Schema()))
    )
    assert_true(outcome.ok(), "the probe runs")
    assert_equal(len(outcome.batches), 1)
    assert_equal(outcome.batches[0].num_rows(), 0)
    assert_equal(outcome.batches[0].schema.num_columns(), 2)
    assert_equal(outcome.batches[0].schema.field_name(0), String("a"))
    assert_equal(outcome.batches[0].schema.field_name(1), String("b"))
    assert_equal(tally[].builds, 1)
    assert_equal(tally[].opens, 1)
    assert_equal(tally[].last_limit, Int64(0))


def test_a_scan_answers_the_kinds_rows() raises:
    var tally = ArcPointer(_Tally())
    var ctx = _context(tally)
    var outcome = run_plan(ctx, _scan(String(_KIND), _schema_ab()))
    assert_true(outcome.ok(), "the scan runs")
    assert_equal(outcome.batches[0].num_rows(), 3)
    var b = outcome.batches[0].column_at(1).as_primitive[DType.int64]()
    assert_equal(b.get(0), Int64(10))
    assert_equal(b.get(2), Int64(12))
    assert_equal(tally[].builds, 0)
    assert_equal(tally[].last_limit, Int64(-1))


def test_a_scan_of_a_kind_nothing_serves_takes_the_old_path() raises:
    var tally = ArcPointer(_Tally())
    var ctx = _context(tally)
    var outcome = run_plan(ctx, _scan(String(_OTHER), _schema_ab()))
    assert_true(not outcome.ok(), "nothing runs a scan of an unserved kind")
    assert_equal(outcome.refusal.value().step, String(STEP_LOWER))
    assert_true(
        "LOWERING_UNCUTTABLE_NODE" in outcome.refusal.value().reason,
        outcome.refusal.value().reason,
    )
    assert_true(
        String(_OTHER) in outcome.refusal.value().reason,
        outcome.refusal.value().reason,
    )
    assert_equal(tally[].builds, 0)
    assert_equal(tally[].opens, 0)


def _why(outcome: SqlOutcome) -> String:
    """The refusal's step and reason, or empty for an answer."""
    if outcome.refusal:
        return outcome.refusal.value().step + ": " + outcome.refusal.value().reason
    return String("")


def _ints(outcome: SqlOutcome, col: Int) raises -> List[Int64]:
    var out = List[Int64]()
    ref batch = outcome.batches[0]
    var arr = batch.column_at(col).as_primitive[DType.int64]()
    for r in range(batch.num_rows()):
        out.append(arr.get(r))
    return out^


def test_a_from_less_select_beside_a_served_kind_runs() raises:
    var tally = ArcPointer(_Tally())
    var ctx = _context(tally)
    var p = ScanParams()
    p.put_str(String("topic"), String("orders"))
    ctx.catalog.add_source(
        "orders", SourceVariant.from_binding(_binding(_KIND, p, _schema_ab()))
    )
    var joined = run_sql(
        ctx, "SELECT a, n FROM orders CROSS JOIN (SELECT 7 AS n) AS d ORDER BY a"
    )
    assert_true(joined.ok(), _why(joined))
    assert_equal(len(joined.batches), 1)
    var a = _ints(joined, 0)
    var n = _ints(joined, 1)
    assert_equal(len(a), 3)
    for r in range(3):
        assert_equal(a[r], Int64(r))
        assert_equal(n[r], Int64(7))
    var kept = run_sql(
        ctx,
        "SELECT a FROM orders"
        " WHERE a = (SELECT max(n) FROM (SELECT 1 AS n) AS s) ORDER BY a",
    )
    assert_true(kept.ok(), _why(kept))
    var k = _ints(kept, 0)
    assert_equal(len(k), 1)
    assert_equal(k[0], Int64(1))


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_second_resolver_for_a_kind_is_refused]()
    suite.test[test_a_plan_with_no_columns_learns_them_and_reads_no_row]()
    suite.test[test_a_scan_answers_the_kinds_rows]()
    suite.test[test_a_scan_of_a_kind_nothing_serves_takes_the_old_path]()
    suite.test[test_a_from_less_select_beside_a_served_kind_runs]()
    suite^.run()

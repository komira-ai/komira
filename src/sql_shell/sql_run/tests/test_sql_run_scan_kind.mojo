# =============================================================================
# sql_run over a registered open scan kind
# =============================================================================
#
# Covers: `run_sql` (sql_run) binding SQL against a catalog that holds a table
# of an open scan kind and running the plan on a context with that kind
# registered (`EngineContext.register_scan_kind`). The kind is a stub that
# knows two INT64 columns `a` and `b` and serves three rows.
#
# What each test proves:
#   * test_a_from_less_select_beside_a_served_kind_runs: run_sql over a table
#     of the stub kind joined with a FROM-less derived table, and filtered by
#     a comparison with a scalar subquery (a global max over a FROM-less
#     derived table), answers the stub's rows with the literal values: the
#     one-row relation (a series binding) is left to lowering, not refused as
#     a kind no resolver serves.
# =============================================================================

from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_true

from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from containers.slab import Slab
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
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import SqlOutcome
from sql_run.sql_run import SqlEngine, run_sql

comptime _KIND: String = "komira.test.run_plan_kind"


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
    var ctx = SqlEngine(EngineOptions(worker_count=2))
    ctx.engine.register_scan_kind(ErasedScanMorselResolver.erase(_Stub(tally)))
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
    suite.test[test_a_from_less_select_beside_a_served_kind_runs]()
    suite^.run()

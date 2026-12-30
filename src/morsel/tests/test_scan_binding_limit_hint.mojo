"""The row-limit hint the open-kind scan resolve pass sends a kind
(`morsel/scan_binding_resolve_pass.mojo`).

PLAN-LEVEL and EXECUTOR-FREE: a stub kind that records the `ScanRequest.limit`
it is opened with, hand-built plans, a real `ScanRegistry`. What it pins:
  * a LIMIT with no offset directly above an open leaf with no filter opens
    the kind with the LIMIT's row count (0 included), and the LIMIT node stays;
  * a LIMIT above a leaf that carries a filter, a LIMIT with an offset, a leaf
    with no LIMIT above it and a leaf below another node open the kind with
    no limit.
"""

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal

from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from containers.slab import Slab
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan, PLAN_LIMIT, PLAN_SCAN
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import (
    ScanBinding,
    SCAN_EPOCH_NONE,
    SNAPSHOT_LIVE,
    scan_kind_id,
)
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import ScanParams
from scan_source.scan_registry import ScanRegistry
from scan_source.source_variant import SourceVariant
from morsel.scan_binding_resolve_pass import (
    ResolvedScanSnapshot,
    resolve_plan_binding_leaves,
)
from morsel.scan_morsel_resolver import (
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanMorselResolvers,
    ScanOpened,
    ScanRequest,
    SCAN_REQUEST_NO_LIMIT,
)


comptime _KIND: String = "komira.test.limit_hint"


struct _Tally(Movable):
    var opens: Int
    var last_limit: Int64

    def __init__(out self):
        self.opens = 0
        self.last_limit = Int64(-2)


def _schema_ab() -> Schema:
    return Schema.from_fields_2(
        Field("a", DType.int64, True), Field("b", DType.int64, True)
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
        var fp = params.hash_into(UInt64(scan_kind_id(String(_KIND))))
        return ScanBinding(
            kind_id=scan_kind_id(String(_KIND)),
            kind_name=String(_KIND),
            name=params.get_str(String("topic")),
            params=params.copy(),
            schema=_schema_ab(),
            fingerprint=fp,
            structural_id=fp,
            gate=PushdownGate.reject_all(),
            snapshot_policy=SNAPSHOT_LIVE,
        )

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        self._tally[].opens += 1
        self._tally[].last_limit = req.limit
        var batches = Slab[RecordBatch]()
        return ScanOpened(ArcPointer(batches^), ScanParams())


def _set_of(tally: ArcPointer[_Tally]) raises -> ScanMorselResolvers:
    var set = ScanMorselResolvers()
    set.register(ErasedScanMorselResolver.erase(_Stub(tally)))
    return set^


def _leaf(
    set: ScanMorselResolvers, var filter: Optional[Expr] = None
) raises -> LogicalPlan:
    var p = ScanParams()
    p.put_str(String("topic"), String("orders"))
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(
            set.get(scan_kind_id(String(_KIND))).build_binding(p)
        ),
        _schema_ab(),
        None,
        filter^,
    )


def _filter() -> Expr:
    return Expr.col_ref(String("a")) > Expr.literal(
        ScalarValue.from_int64(Int64(0))
    )


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _resolve(mut plan: LogicalPlan, set: ScanMorselResolvers) raises -> Int:
    var registry = ScanRegistry()
    var scope = registry.open_scan_bind_scope()
    var snaps = List[ResolvedScanSnapshot]()
    var reactor = _reactor()
    var n = resolve_plan_binding_leaves(plan, set, reactor, registry, snaps)
    _ = scope^
    return n


def test_a_limit_zero_over_an_open_leaf_opens_the_kind_with_limit_zero() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(0, _leaf(set))
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].opens, 1)
    assert_equal(tally[].last_limit, Int64(0))
    assert_equal(plan.tag, PLAN_LIMIT, "the LIMIT node stays")
    assert_equal(plan.limit_data_ref().child[].tag, PLAN_SCAN)


def test_a_limit_over_an_open_leaf_passes_its_row_count() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(7, _leaf(set))
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].last_limit, Int64(7))


def test_a_limit_over_a_filtered_leaf_passes_no_limit() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(7, _leaf(set, Optional(_filter())))
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].opens, 1)
    assert_equal(tally[].last_limit, SCAN_REQUEST_NO_LIMIT)


def test_a_limit_with_an_offset_passes_no_limit() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(7, _leaf(set), 3)
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].last_limit, SCAN_REQUEST_NO_LIMIT)


def test_a_leaf_with_no_limit_above_it_passes_no_limit() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = _leaf(set)
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].last_limit, SCAN_REQUEST_NO_LIMIT)


def test_a_limit_above_another_node_passes_no_limit() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        7, LogicalPlan.filter(_filter(), _leaf(set))
    )
    assert_equal(_resolve(plan, set), 1)
    assert_equal(tally[].last_limit, SCAN_REQUEST_NO_LIMIT)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_limit_zero_over_an_open_leaf_opens_the_kind_with_limit_zero]()
    suite.test[test_a_limit_over_an_open_leaf_passes_its_row_count]()
    suite.test[test_a_limit_over_a_filtered_leaf_passes_no_limit]()
    suite.test[test_a_limit_with_an_offset_passes_no_limit]()
    suite.test[test_a_leaf_with_no_limit_above_it_passes_no_limit]()
    suite.test[test_a_limit_above_another_node_passes_no_limit]()
    suite^.run()

"""The bind-time column learning of open-kind scans
(`morsel/scan_binding_learn_pass.mojo`).

PLAN-LEVEL and EXECUTOR-FREE: a stub kind that knows two int64 columns, hand
built plans, nothing executed. What it pins:
  * a leaf served by the resolvers with no columns is replaced by the kind's
    binding, its output schema is the learned schema, and a LIMIT (or two)
    above it restates its output schema from its child;
  * a leaf that already has columns, a leaf of a kind nothing serves and a
    leaf below a filter are left as they are, and the kind is not asked;
  * a learned leaf keeps its projection and its pushed filter;
  * the binding's credential name reaches a kind's `learn_binding`, and the
    default `learn_binding` keeps it on the learned binding;
  * `plan_has_served_open_leaf` finds a served leaf under every node kind it
    reads (an Unnest over a leaf with a list column included), on either side
    of a two-child node, and nothing else: an in-memory
    scan, a leaf of a kind nothing serves and a union with no served child are
    not one.
"""

from std.memory import ArcPointer, OwnedPointer
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.record_batch import RecordBatch
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from containers.slab import Slab
from plan_expr.agg_expr import AggExpr, AGG_SUM
from plan_expr.expr import Expr
from plan_expr.partition_expr import PartitionExpr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import (
    ASOF_BACKWARD,
    AsofTolerance,
    EXCHANGE_KIND_GATHER,
    JOIN_INNER,
    LogicalPlan,
    PLAN_SCAN,
)
from scan_source.in_memory_source import InMemorySource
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
from morsel.scan_binding_learn_pass import (
    learn_binding_columns,
    plan_has_served_open_leaf,
)
from morsel.scan_morsel_resolver import (
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanMorselResolvers,
    ScanOpened,
    ScanRequest,
)


comptime _KIND_A: String = "komira.test.learn_a"
comptime _KIND_B: String = "komira.test.learn_b"


struct _Tally(Movable):
    var builds: Int
    var credentials: List[String]

    def __init__(out self):
        self.builds = 0
        self.credentials = List[String]()


def _schema_ab() -> Schema:
    return Schema.from_fields_2(
        Field("a", DType.int64, True), Field("b", DType.int64, True)
    )


def _empty_schema() -> Schema:
    return Schema()


struct _Stub(ScanMorselResolver, Movable, Deinitable):
    var _tally: ArcPointer[_Tally]
    var _kind_name: String

    def __init__(out self, tally: ArcPointer[_Tally], var kind_name: String):
        self._tally = tally.copy()
        self._kind_name = kind_name^

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        return UInt64(1)

    def descriptor(self) -> ScanKindDescriptor:
        return ScanKindDescriptor(
            kind_name=String(self._kind_name),
            gate=PushdownGate.reject_all(),
            snapshot_policy=SNAPSHOT_LIVE,
        )

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        self._tally[].builds += 1
        var fp = params.hash_into(UInt64(scan_kind_id(self._kind_name)))
        return ScanBinding(
            kind_id=scan_kind_id(self._kind_name),
            kind_name=String(self._kind_name),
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
        var batches = Slab[RecordBatch]()
        return ScanOpened(ArcPointer(batches^), ScanParams())


struct _LoginStub(ScanMorselResolver, Movable, Deinitable):
    """A kind that needs the credential name to learn its columns: it
    records each name `learn_binding` is handed."""

    var _inner: _Stub

    def __init__(out self, tally: ArcPointer[_Tally]):
        self._inner = _Stub(tally, String(_KIND_B))

    def epoch(self) -> UInt64:
        return self._inner.epoch()

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return self._inner.is_bound(kind_id, handle)

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        return self._inner.resolve_snapshot(binding)

    def descriptor(self) -> ScanKindDescriptor:
        return self._inner.descriptor()

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        self._inner._tally[].credentials.append(String(""))
        return self._inner.build_binding(params)

    def learn_binding(
        self,
        params: ScanParams,
        credential: String,
        mut reactor: Reactor[NoopSink],
    ) raises -> ScanBinding:
        self._inner._tally[].credentials.append(credential.copy())
        var b = self._inner.build_binding(params)
        b.credential = credential.copy()
        return b^

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        return self._inner.open_scan(req, reactor)


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _set_of(tally: ArcPointer[_Tally]) raises -> ScanMorselResolvers:
    var set = ScanMorselResolvers()
    set.register(
        ErasedScanMorselResolver.erase(_Stub(tally, String(_KIND_A)))
    )
    return set^


def _leaf(
    kind_name: String,
    var schema: Schema,
    topic: String,
    credential: String = String(""),
) raises -> LogicalPlan:
    var p = ScanParams()
    p.put_str(String("topic"), String(topic))
    var fp = p.hash_into(UInt64(scan_kind_id(kind_name)))
    var binding = ScanBinding(
        kind_id=scan_kind_id(kind_name),
        kind_name=String(kind_name),
        name=String(topic),
        params=p^,
        schema=schema.copy(),
        fingerprint=fp,
        structural_id=fp,
        gate=PushdownGate.reject_all(),
        snapshot_policy=SNAPSHOT_LIVE,
        credential=credential.copy(),
    )
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), schema^
    )


def test_an_unlearned_leaf_is_replaced_and_its_limit_restates_its_schema() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        0, _leaf(String(_KIND_A), _empty_schema(), String("orders"))
    )
    assert_equal(plan.output_schema.num_columns(), 0)
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(tally[].builds, 1)
    assert_equal(plan.output_schema.num_columns(), 2)
    assert_equal(plan.output_schema.field_name(0), String("a"))
    assert_equal(plan.output_schema.field_name(1), String("b"))
    ref leaf = plan.limit_data_ref().child[]
    assert_equal(leaf.tag, PLAN_SCAN)
    assert_equal(leaf.output_schema.num_columns(), 2)
    assert_equal(leaf.output_schema.field_name(1), String("b"))
    ref b = leaf.scan_data_ref().source.binding_ref()
    assert_equal(b.schema.num_columns(), 2)
    assert_equal(b.name, String("orders"))
    assert_equal(b.params.get_str(String("topic")), String("orders"))


def test_the_credential_name_reaches_the_kind_that_learns_with_it() raises:
    var tally = ArcPointer(_Tally())
    var set = ScanMorselResolvers()
    set.register(ErasedScanMorselResolver.erase(_LoginStub(tally)))
    var plan = _leaf(
        String(_KIND_B), _empty_schema(), String("orders"), String("uri.ab12")
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(len(tally[].credentials), 1)
    assert_equal(tally[].credentials[0], String("uri.ab12"))
    ref b = plan.scan_data_ref().source.binding_ref()
    assert_equal(b.credential, String("uri.ab12"))
    assert_equal(b.schema.num_columns(), 2)


def test_the_default_learn_keeps_the_credential_name() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = _leaf(
        String(_KIND_A), _empty_schema(), String("orders"), String("uri.cd34")
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(tally[].builds, 1)
    ref b = plan.scan_data_ref().source.binding_ref()
    assert_equal(b.credential, String("uri.cd34"))
    assert_equal(b.schema.num_columns(), 2)


def test_every_limit_on_the_root_chain_restates_its_schema() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        5,
        LogicalPlan.limit(
            0, _leaf(String(_KIND_A), _empty_schema(), String("orders"))
        ),
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(plan.output_schema.num_columns(), 2)
    assert_equal(plan.limit_data_ref().child[].output_schema.num_columns(), 2)


def test_a_bare_scan_leaf_is_learned() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = _leaf(String(_KIND_A), _empty_schema(), String("orders"))
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(plan.output_schema.num_columns(), 2)
    assert_equal(
        plan.scan_data_ref().source.binding_ref().schema.num_columns(), 2
    )


def test_a_leaf_that_already_has_columns_is_left_alone() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        0, _leaf(String(_KIND_A), _schema_ab(), String("orders"))
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 0)
    assert_equal(tally[].builds, 0)
    assert_equal(plan.output_schema.num_columns(), 2)


def test_a_kind_nothing_serves_is_left_alone() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        0, _leaf(String(_KIND_B), _empty_schema(), String("orders"))
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 0)
    assert_equal(tally[].builds, 0)
    assert_equal(plan.output_schema.num_columns(), 0)
    assert_equal(
        plan.limit_data_ref()
        .child[]
        .scan_data_ref()
        .source.binding_ref()
        .schema.num_columns(),
        0,
    )


def test_a_leaf_below_a_filter_is_left_alone() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var pred = Expr.col_ref(String("a")) > Expr.literal(
        ScalarValue.from_int64(Int64(0))
    )
    var plan = LogicalPlan.filter(
        pred^, _leaf(String(_KIND_A), _empty_schema(), String("orders"))
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 0)
    assert_equal(tally[].builds, 0)


def test_a_served_open_leaf_is_found_through_plan_children() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var served = LogicalPlan.limit(
        3, _leaf(String(_KIND_A), _schema_ab(), String("orders"))
    )
    assert_true(plan_has_served_open_leaf(served, set))
    var unserved = LogicalPlan.limit(
        3, _leaf(String(_KIND_B), _schema_ab(), String("orders"))
    )
    assert_false(plan_has_served_open_leaf(unserved, set))
    var lk = List[String]()
    lk.append(String("a"))
    var rk = List[String]()
    rk.append(String("a"))
    var joined = LogicalPlan.join(
        _leaf(String(_KIND_B), _schema_ab(), String("x")),
        _leaf(String(_KIND_A), _schema_ab(), String("y")),
        lk^,
        rk^,
        JOIN_INNER,
    )
    assert_true(plan_has_served_open_leaf(joined, set))


def _names(*names: String) -> List[String]:
    var out = List[String]()
    for n in names:
        out.append(String(n))
    return out^


def _served() raises -> LogicalPlan:
    return _leaf(String(_KIND_A), _schema_ab(), String("t"))


def _in_memory() raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(
            InMemorySource.from_record_batch(
                RecordBatch.empty_from_schema(_schema_ab())
            )
        ),
        _schema_ab(),
    )


def _found(var plan: LogicalPlan, set: ScanMorselResolvers, what: String) raises:
    assert_true(plan_has_served_open_leaf(plan, set), what)


def test_a_learned_leaf_keeps_its_projection_and_its_pushed_filter() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var p = ScanParams()
    p.put_str(String("topic"), String("orders"))
    var fp = p.hash_into(UInt64(scan_kind_id(String(_KIND_A))))
    var binding = ScanBinding(
        kind_id=scan_kind_id(String(_KIND_A)),
        kind_name=String(_KIND_A),
        name=String("orders"),
        params=p^,
        schema=_empty_schema(),
        fingerprint=fp,
        structural_id=fp,
        gate=PushdownGate.reject_all(),
        snapshot_policy=SNAPSHOT_LIVE,
    )
    var plan = LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^),
        _empty_schema(),
        Optional(_names("b")),
        Optional(
            Expr.col_ref(String("a"))
            > Expr.literal(ScalarValue.from_int64(Int64(0)))
        ),
    )
    var reactor = _reactor()
    assert_equal(learn_binding_columns(plan, set, reactor), 1)
    assert_equal(tally[].builds, 1)
    ref sd = plan.scan_data_ref()
    assert_true(Bool(sd.projection), "the projection is kept")
    assert_equal(len(sd.projection.value()), 1)
    assert_equal(sd.projection.value()[0], String("b"))
    assert_true(Bool(sd.filter), "the pushed filter is kept")
    assert_equal(sd.source.binding_ref().schema.num_columns(), 2)


def test_the_gate_finds_a_served_leaf_under_every_node_kind_it_reads() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    _found(
        LogicalPlan.filter(
            Expr.col_ref(String("a"))
            > Expr.literal(ScalarValue.from_int64(Int64(0))),
            _served(),
        ),
        set,
        "FILTER",
    )
    var pe = Slab[Expr]()
    pe.append(Expr.col_ref(String("a")))
    _found(LogicalPlan.project(pe^, _served()), set, "PROJECT")
    var aggs = Slab[AggExpr]()
    aggs.append(
        AggExpr(
            AGG_SUM,
            Optional(Expr.col_ref(String("a"))),
            Optional[String](String("s")),
        )
    )
    _found(
        LogicalPlan.aggregate(Slab[Expr](), aggs^, _served()), set, "AGGREGATE"
    )
    _found(LogicalPlan.sort(_names("a"), [False], _served()), set, "SORT")
    _found(LogicalPlan.limit(3, _served()), set, "LIMIT")
    _found(LogicalPlan.distinct(None, _served()), set, "DISTINCT")
    _found(LogicalPlan.topn(_names("a"), [False], 3, _served()), set, "TOPN")
    _found(
        LogicalPlan.partition_by(
            _names("a"),
            _names("b"),
            [False],
            List[PartitionExpr](),
            _served(),
        ),
        set,
        "PARTITION_BY",
    )
    _found(
        LogicalPlan.partition_topn(
            _names("a"), _names("b"), [False], 2, _served()
        ),
        set,
        "PARTITION_TOPN",
    )
    _found(LogicalPlan.cast_to_varchar(_served()), set, "CAST_TO_VARCHAR")
    _found(
        LogicalPlan.exchange(_served(), EXCHANGE_KIND_GATHER), set, "EXCHANGE"
    )
    _found(
        LogicalPlan.map_batches(_served(), 0, List[Expr](), _schema_ab()),
        set,
        "MAP_BATCHES",
    )
    # The right side is read when the left holds no served leaf.
    _found(
        LogicalPlan.asof_join(
            _in_memory(),
            _served(),
            List[String](),
            List[String](),
            String("a"),
            String("a"),
            ASOF_BACKWARD,
            AsofTolerance.none(),
        ),
        set,
        "ASOF_JOIN.right",
    )
    var u = List[OwnedPointer[LogicalPlan]]()
    u.append(OwnedPointer(_in_memory()))
    u.append(OwnedPointer(_served()))
    _found(LogicalPlan.union(u^, _schema_ab()), set, "UNION.children[1]")


def test_the_gate_finds_a_served_leaf_under_an_unnest() raises:
    """An Unnest over a served open leaf (with a list column to unnest) holds
    a served leaf: the gate descends the Unnest's child. Without that arm the
    gate answers False and the engine skips resolving the leaf's binding."""
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field.list_of("xs", ArrowType.INT64, True))
    var leaf = _leaf(String(_KIND_A), sb.build(), String("t"))
    _found(
        LogicalPlan.unnest(leaf^, String("xs"), False, False), set, "UNNEST"
    )


def test_the_gate_reports_no_leaf_where_none_is_served() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    assert_false(plan_has_served_open_leaf(_in_memory(), set))
    assert_false(
        plan_has_served_open_leaf(LogicalPlan.limit(3, _in_memory()), set)
    )
    var u = List[OwnedPointer[LogicalPlan]]()
    u.append(OwnedPointer(_in_memory()))
    u.append(
        OwnedPointer(_leaf(String(_KIND_B), _schema_ab(), String("x")))
    )
    assert_false(
        plan_has_served_open_leaf(LogicalPlan.union(u^, _schema_ab()), set)
    )
    assert_equal(tally[].builds, 0)


def main() raises:
    var suite = TestSuite()
    suite.test[test_an_unlearned_leaf_is_replaced_and_its_limit_restates_its_schema]()
    suite.test[test_every_limit_on_the_root_chain_restates_its_schema]()
    suite.test[test_the_credential_name_reaches_the_kind_that_learns_with_it]()
    suite.test[test_the_default_learn_keeps_the_credential_name]()
    suite.test[test_a_bare_scan_leaf_is_learned]()
    suite.test[test_a_leaf_that_already_has_columns_is_left_alone]()
    suite.test[test_a_kind_nothing_serves_is_left_alone]()
    suite.test[test_a_leaf_below_a_filter_is_left_alone]()
    suite.test[test_a_served_open_leaf_is_found_through_plan_children]()
    suite.test[test_a_learned_leaf_keeps_its_projection_and_its_pushed_filter]()
    suite.test[test_the_gate_finds_a_served_leaf_under_every_node_kind_it_reads]()
    suite.test[test_the_gate_finds_a_served_leaf_under_an_unnest]()
    suite.test[test_the_gate_reports_no_leaf_where_none_is_served]()
    suite^.run()

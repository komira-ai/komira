"""The bind-time column learning of open-kind scans
(`morsel/scan_binding_learn_pass.mojo`).

PLAN-LEVEL and EXECUTOR-FREE: a stub kind that knows two int64 columns, hand
built plans, nothing executed. What it pins:
  * a leaf served by the resolvers with no columns is replaced by the kind's
    binding, its output schema is the learned schema, and a LIMIT (or two)
    above it restates its output schema from its child;
  * a leaf that already has columns, a leaf of a kind nothing serves and a
    leaf below a filter are left as they are, and the kind is not asked;
  * `plan_has_served_open_leaf` finds a served leaf and nothing else.
"""

from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema, SchemaBuilder
from containers.slab import Slab
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import JOIN_INNER, LogicalPlan, PLAN_SCAN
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

    def __init__(out self):
        self.builds = 0


def _schema_ab() -> Schema:
    return Schema.from_fields_2(
        Field("a", DType.int64, True), Field("b", DType.int64, True)
    )


def _empty_schema() -> Schema:
    return SchemaBuilder().build()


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

    def open_scan(self, req: ScanRequest) raises -> ScanOpened:
        var batches = Slab[RecordBatch]()
        return ScanOpened(ArcPointer(batches^), ScanParams())


def _set_of(tally: ArcPointer[_Tally]) raises -> ScanMorselResolvers:
    var set = ScanMorselResolvers()
    set.register(
        ErasedScanMorselResolver.erase(_Stub(tally, String(_KIND_A)))
    )
    return set^


def _leaf(
    kind_name: String, var schema: Schema, topic: String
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
    assert_equal(learn_binding_columns(plan, set), 1)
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


def test_every_limit_on_the_root_chain_restates_its_schema() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        5,
        LogicalPlan.limit(
            0, _leaf(String(_KIND_A), _empty_schema(), String("orders"))
        ),
    )
    assert_equal(learn_binding_columns(plan, set), 1)
    assert_equal(plan.output_schema.num_columns(), 2)
    assert_equal(plan.limit_data_ref().child[].output_schema.num_columns(), 2)


def test_a_bare_scan_leaf_is_learned() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = _leaf(String(_KIND_A), _empty_schema(), String("orders"))
    assert_equal(learn_binding_columns(plan, set), 1)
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
    assert_equal(learn_binding_columns(plan, set), 0)
    assert_equal(tally[].builds, 0)
    assert_equal(plan.output_schema.num_columns(), 2)


def test_a_kind_nothing_serves_is_left_alone() raises:
    var tally = ArcPointer(_Tally())
    var set = _set_of(tally)
    var plan = LogicalPlan.limit(
        0, _leaf(String(_KIND_B), _empty_schema(), String("orders"))
    )
    assert_equal(learn_binding_columns(plan, set), 0)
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
    assert_equal(learn_binding_columns(plan, set), 0)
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


def main() raises:
    var suite = TestSuite()
    suite.test[test_an_unlearned_leaf_is_replaced_and_its_limit_restates_its_schema]()
    suite.test[test_every_limit_on_the_root_chain_restates_its_schema]()
    suite.test[test_a_bare_scan_leaf_is_learned]()
    suite.test[test_a_leaf_that_already_has_columns_is_left_alone]()
    suite.test[test_a_kind_nothing_serves_is_left_alone]()
    suite.test[test_a_leaf_below_a_filter_is_left_alone]()
    suite.test[test_a_served_open_leaf_is_found_through_plan_children]()
    suite^.run()

# =============================================================================
# A row sample's SEED, BOUNDS and OPEN-ENDEDNESS are plan identity.
# =============================================================================
#
# `LogicalPlan.structural_hash` is FNV-1a over the plan render, and it is the
# plan-compile cache key. An `EXPR_ROW_SAMPLE` carries its seed, its lower
# bound, its upper bound and whether an upper bound exists as payload; the
# render writes every one of them, so two plans that sample differently never
# share a hash and therefore never share a compiled plan.
#
# Each test is a pair that must hash differently, plus a control that must hash
# equal (the render stays deterministic, so caching still works).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_ir.logical_plan import LogicalPlan, SOURCE_PARQUET


def _schema() -> Schema:
    var b = SchemaBuilder()
    b.add_field(Field(String("id"), ArrowType.INT64, False))
    b.add_field(Field(String("other"), ArrowType.INT64, False))
    return b.build()


def _scan() -> LogicalPlan:
    return LogicalPlan.scan(String("t.parquet"), SOURCE_PARQUET, _schema())


def _in_range(
    seed: UInt64, lo: UInt64, hi: UInt64, has_hi: Bool
) -> LogicalPlan:
    return LogicalPlan.filter(
        Expr.row_sample_in_range(seed, lo, hi, has_hi, Expr.col_ref("id")),
        _scan(),
    )


def _differ(a: LogicalPlan, b: LogicalPlan, what: String) raises:
    assert_true(
        a.structural_hash() != b.structural_hash(),
        what + ": both rendered\n" + String(a) + "\n" + String(b),
    )


def test_the_same_sample_plan_twice_hashes_equal() raises:
    assert_equal(
        _in_range(7, 10, 20, True).structural_hash(),
        _in_range(7, 10, 20, True).structural_hash(),
    )
    assert_equal(
        LogicalPlan.filter(
            Expr.row_sample_in_range(7, 0, 0, False, Expr.col_ref("id")),
            _scan(),
        ).structural_hash(),
        LogicalPlan.filter(
            Expr.row_sample_in_range(7, 0, 0, False, Expr.col_ref("id")),
            _scan(),
        ).structural_hash(),
    )


def test_plans_differing_only_in_the_seed_hash_differently() raises:
    _differ(_in_range(7, 10, 20, True), _in_range(8, 10, 20, True), "seed")
    # A seed past Int64's range is rendered as the UInt64 it is.
    _differ(
        _in_range(UInt64(0) - 1, 10, 20, True),
        _in_range(UInt64(0) - 2, 10, 20, True),
        "seed above Int64",
    )


def test_plans_differing_only_in_lo_hash_differently() raises:
    _differ(_in_range(7, 10, 20, True), _in_range(7, 11, 20, True), "lo")


def test_plans_differing_only_in_hi_hash_differently() raises:
    _differ(_in_range(7, 10, 20, True), _in_range(7, 10, 21, True), "hi")


def test_plans_differing_only_in_has_hi_hash_differently() raises:
    _differ(_in_range(7, 10, 0, True), _in_range(7, 10, 0, False), "has_hi")


def test_plans_differing_only_in_the_op_or_a_mix_slot_hash_differently() raises:
    var key = LogicalPlan.filter(
        Expr.row_sample_key(7, Expr.col_ref("id")), _scan()
    )
    _differ(key, _in_range(7, 0, 0, False), "op")
    var ab = LogicalPlan.filter(
        Expr.row_sample_mix(Expr.col_ref("id"), Expr.col_ref("other")), _scan()
    )
    var ba = LogicalPlan.filter(
        Expr.row_sample_mix(Expr.col_ref("other"), Expr.col_ref("id")), _scan()
    )
    _differ(ab, ba, "mix slot order")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

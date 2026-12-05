# =============================================================================
# EXPR_ZONE_CONVERT in plan_ir's expression walks
# =============================================================================
#
# The UDF-site collector descends the conversion's child, and the CSE
# fingerprint tells two conversions apart by every part (zone, result zone,
# gap policy, fold policy, child), and a zoned timestamp literal from the naive
# one with the same ticks.
# =============================================================================

from std.collections import Optional
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_expr.zone_policy import (
    ZONE_FOLD_EARLIER,
    ZONE_FOLD_ERROR,
    ZONE_GAP_ERROR,
    ZONE_GAP_NULL,
)
from plan_ir.expr_udf_sites import collect_udf_calls, expr_carries_udf_call
from plan_ir.plan_helpers import _expr_fingerprint, _scalar_fingerprint


def _udf_call() raises -> Expr:
    return Expr.udf_call(
        String("affine"),
        Optional[Int](7),
        ArrowType.INT64,
        ArrowType.INT64,
        Expr.col_ref("x"),
    )


def _zc(
    var child: Expr,
    zone: String = "UTC",
    result_tz: String = "UTC",
    gap: UInt8 = ZONE_GAP_ERROR,
    fold: UInt8 = ZONE_FOLD_ERROR,
) -> Expr:
    return Expr.zone_convert(child^, zone, result_tz, gap, fold)


def _fp(var e: Expr) -> String:
    return _expr_fingerprint(e)


def test_a_udf_call_under_a_zone_conversion_is_found() raises:
    var e = _zc(_udf_call())
    assert_true(expr_carries_udf_call(e), "the router sees the call")
    var out = List[Expr]()
    collect_udf_calls(e, out)
    assert_equal(len(out), 1)


def test_a_zone_conversion_over_a_column_carries_no_udf_call() raises:
    var e = _zc(Expr.col_ref("ts"))
    assert_false(expr_carries_udf_call(e), "no call")
    var out = List[Expr]()
    collect_udf_calls(e, out)
    assert_equal(len(out), 0)


def test_the_fingerprint_of_a_zone_conversion_is_exact() raises:
    assert_equal(
        _fp(_zc(Expr.col_ref("a"), "UTC", "", ZONE_GAP_NULL, ZONE_FOLD_EARLIER)),
        "Z:3:UTC:0::1:2(C:1:a)",
    )


def test_conversions_differing_in_one_part_fingerprint_apart() raises:
    var base = _fp(_zc(Expr.col_ref("a")))
    assert_true(base != _fp(_zc(Expr.col_ref("a"), zone="")), "zone")
    assert_true(base != _fp(_zc(Expr.col_ref("a"), result_tz="")), "result_tz")
    assert_true(
        base != _fp(_zc(Expr.col_ref("a"), gap=ZONE_GAP_NULL)), "gap"
    )
    assert_true(
        base != _fp(_zc(Expr.col_ref("a"), fold=ZONE_FOLD_EARLIER)), "fold"
    )
    assert_true(base != _fp(_zc(Expr.col_ref("b"))), "child")
    assert_equal(base, _fp(_zc(Expr.col_ref("a"))))


def test_a_zone_name_cannot_slide_into_the_next_field() raises:
    assert_true(
        _fp(_zc(Expr.col_ref("a"), "A", "BC"))
        != _fp(_zc(Expr.col_ref("a"), "AB", "C")),
        "length-prefixed names",
    )


def test_a_zoned_literal_fingerprints_apart_from_the_naive_one() raises:
    var naive = _scalar_fingerprint(ScalarValue.timestamp_micros(5))
    var zoned = _scalar_fingerprint(ScalarValue.timestamp_micros_tz(5, "UTC"))
    assert_equal(naive, "L:ts5")
    assert_equal(zoned, "L:ts5@3:UTC")
    assert_equal(
        _scalar_fingerprint(ScalarValue.timestamp_micros_tz(5, "")), naive
    )
    assert_equal(
        _expr_fingerprint(Expr.literal(ScalarValue.timestamp_micros_tz(5, "UTC"))),
        zoned,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

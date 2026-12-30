# =============================================================================
# test_expr_zone_convert.mojo: the `EXPR_ZONE_CONVERT` node: its parts, copy,
# render and tag name, and its two walks (the Field and the column refs).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Schema, SchemaBuilder, Field
from plan_expr.scalar_value import ScalarValue
from plan_expr.expr import (
    Expr,
    EXPR_TAG_COUNT,
    EXPR_ZONE_CONVERT,
    expr_tag_name,
)
from plan_expr.zone_policy import (
    ZONE_FOLD_LATER,
    ZONE_FOLD_NULL,
    ZONE_GAP_NULL,
    ZONE_GAP_TRANSITION,
)
from plan_expr.expr_walk import (
    walk_expr_field,
    walk_expr_column_refs,
    ExecColRefFields,
    PlanColRefFields,
    ordered_name_sink,
)


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field.timestamp("naive_ns", ArrowType.TIMESTAMP_NS, "", False))
    sb.add_field(Field.timestamp("utc_ms", ArrowType.TIMESTAMP_MS, "UTC", True))
    sb.add_field(Field("n", ArrowType.INT64, False))
    return sb.build()


def _field(e: Expr) raises -> Field:
    var missing = String("")
    var f = walk_expr_field[ExecColRefFields](e, _schema(), missing)
    assert_equal(missing, "")
    return f^


def test_zone_convert_tag_is_named_and_counted() raises:
    assert_equal(Int(EXPR_ZONE_CONVERT), 32)
    assert_equal(Int(EXPR_ZONE_CONVERT), EXPR_TAG_COUNT - 1, "the last tag")
    assert_equal(expr_tag_name(EXPR_ZONE_CONVERT), "EXPR_ZONE_CONVERT")


def test_zone_convert_accessors_return_every_part() raises:
    var e = Expr.zone_convert(
        Expr.col_ref("a"), "UTC", "UTC", ZONE_GAP_TRANSITION, ZONE_FOLD_LATER
    )
    assert_true(e.is_zone_convert())
    assert_equal(e.zone_convert_child_ref().col_ref_name(), "a")
    assert_equal(e.zone_convert_zone(), "UTC")
    assert_equal(e.zone_convert_result_tz(), "UTC")
    assert_equal(Int(e.zone_convert_gap()), Int(ZONE_GAP_TRANSITION))
    assert_equal(Int(e.zone_convert_fold()), Int(ZONE_FOLD_LATER))
    assert_false(Expr.col_ref("a").is_zone_convert())


def test_zone_convert_policies_default_to_error() raises:
    var e = Expr.zone_convert(Expr.col_ref("a"), "UTC", "")
    assert_equal(Int(e.zone_convert_gap()), 0)
    assert_equal(Int(e.zone_convert_fold()), 0)
    assert_equal(e.zone_convert_result_tz(), "")


def test_zone_convert_copy_keeps_every_part() raises:
    var e = Expr.zone_convert(
        Expr.col_ref("a"), "UTC", "", ZONE_GAP_NULL, ZONE_FOLD_NULL
    )
    var c = e.copy()
    assert_true(c.is_zone_convert())
    assert_equal(c.zone_convert_child_ref().col_ref_name(), "a")
    assert_equal(c.zone_convert_zone(), "UTC")
    assert_equal(c.zone_convert_result_tz(), "")
    assert_equal(Int(c.zone_convert_gap()), Int(ZONE_GAP_NULL))
    assert_equal(Int(c.zone_convert_fold()), Int(ZONE_FOLD_NULL))
    assert_equal(String(c), String(e))


def test_zone_convert_render_carries_every_part() raises:
    var e = Expr.zone_convert(Expr.col_ref("a"), "UTC", "")
    assert_equal(
        String(e),
        'ZoneConvert(ColRef(a), zone="UTC", result_tz="", gap=0, fold=0)',
    )
    var f = Expr.zone_convert(
        Expr.col_ref("a"), "UTC", "UTC", ZONE_GAP_TRANSITION, ZONE_FOLD_LATER
    )
    assert_equal(
        String(f),
        'ZoneConvert(ColRef(a), zone="UTC", result_tz="UTC", gap=3, fold=3)',
    )


def test_zoned_literal_types_as_a_zoned_microsecond_timestamp() raises:
    var f = _field(Expr.literal(ScalarValue.timestamp_micros_tz(4, "UTC")))
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_US)
    assert_equal(f.timezone(), "UTC")
    var n = _field(Expr.literal(ScalarValue.timestamp_micros(4)))
    assert_true(n.arrow_type == ArrowType.TIMESTAMP_US)
    assert_equal(n.timezone(), "")


def test_localize_over_a_naive_column_keeps_unit_and_tags_the_result() raises:
    var f = _field(Expr.zone_convert(Expr.col_ref("naive_ns"), "UTC", "UTC"))
    assert_equal(f.name, "zone_convert")
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_NS)
    assert_equal(f.timezone(), "UTC")
    assert_false(f.nullable)


def test_localize_with_a_null_policy_is_nullable() raises:
    var f = _field(
        Expr.zone_convert(Expr.col_ref("naive_ns"), "UTC", "UTC", ZONE_GAP_NULL)
    )
    assert_true(f.nullable)


def test_to_local_over_a_zoned_column_is_naive_and_keeps_nullability() raises:
    var f = _field(Expr.zone_convert(Expr.col_ref("utc_ms"), "UTC", ""))
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_MS)
    assert_equal(f.timezone(), "")
    assert_true(f.nullable)


def test_retag_over_a_zoned_column_keeps_the_unit() raises:
    var f = _field(Expr.zone_convert(Expr.col_ref("utc_ms"), "", "UTC"))
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_MS)
    assert_equal(f.timezone(), "UTC")


def test_zone_convert_field_agrees_under_the_plan_policy() raises:
    var missing = String("")
    var f = walk_expr_field[PlanColRefFields](
        Expr.zone_convert(Expr.col_ref("utc_ms"), "UTC", ""), _schema(), missing
    )
    assert_equal(missing, "")
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_MS)
    assert_equal(f.timezone(), "")


def test_zone_convert_over_a_non_timestamp_is_a_nullable_null() raises:
    var f = _field(Expr.zone_convert(Expr.col_ref("n"), "UTC", "UTC"))
    assert_true(f.arrow_type == ArrowType.NULL)
    assert_true(f.nullable)


def test_zone_convert_column_refs_collect_the_child() raises:
    var out = List[String]()
    var sink = ordered_name_sink(out)
    walk_expr_column_refs(
        Expr.zone_convert(Expr.col_ref("utc_ms"), "UTC", ""), sink
    )
    assert_equal(len(out), 1)
    assert_equal(out[0], "utc_ms")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

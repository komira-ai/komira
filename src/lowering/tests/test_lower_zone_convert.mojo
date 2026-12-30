# =============================================================================
# Lowering of a zone conversion: only the zone this engine serves is lowered.
# =============================================================================
#
# `lower` walks every expression of a project, filter and aggregate before any
# row is read. A `EXPR_ZONE_CONVERT` naming a zone other than "UTC", as its
# `zone` or as its `result_tz`, is refused there by name
# (ZONE_CONVERT_NOT_SERVED), and the same plan over "UTC" lowers.
# =============================================================================

from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from host_profile.host_profile import reference_host_profile
from lowering.lower import lower
from lowering.lowered_plan import LoweringInputs
from plan_expr.agg_expr import AggExpr, AGG_COUNT
from plan_expr.expr import Expr, BIN_GT
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import (
    AggExprArray,
    ExprArray,
    LogicalPlan,
    SOURCE_PARQUET,
)


def _scan() -> LogicalPlan:
    """One TIMESTAMP_US column `ts`."""
    var sb = SchemaBuilder()
    sb.add_field(Field("ts", ArrowType.TIMESTAMP_US, True))
    return LogicalPlan.scan(String("t.parquet"), SOURCE_PARQUET, sb.build())


def _convert(zone: String, result_tz: String) -> Expr:
    return Expr.zone_convert(Expr.col_ref("ts"), zone, result_tz)


def _project(var e: Expr) -> LogicalPlan:
    var exprs = ExprArray()
    exprs.append(Expr.alias(e^, "y"))
    return LogicalPlan.project(exprs^, _scan())


def _filter(var e: Expr) -> LogicalPlan:
    var pred = Expr.binary(
        BIN_GT, e^, Expr.literal(ScalarValue.timestamp_micros_tz(0, "UTC"))
    )
    return LogicalPlan.filter(pred^, _scan())


def _aggregate(var e: Expr) -> LogicalPlan:
    """`count(e) AS n` over the whole scan, no group key."""
    var aggs = AggExprArray()
    aggs.append(AggExpr(AGG_COUNT, Optional[Expr](e^), Optional[String]("n")))
    return LogicalPlan.aggregate(ExprArray(), aggs^, _scan())


def _message(plan: LogicalPlan) raises -> String:
    """The refusal `lower` raises, or "" when it lowers."""
    var inputs = LoweringInputs()
    inputs.add_scan()
    try:
        _ = lower(plan, reference_host_profile("test-build"), inputs)
    except e:
        return String(e)
    return String("")


def _not_served(name: String) -> String:
    return (
        'ZONE_CONVERT_NOT_SERVED: time zone "'
        + name
        + '" is not served yet: only "UTC" is'
    )


def test_a_project_over_utc_lowers() raises:
    assert_equal(_message(_project(_convert("UTC", "UTC"))), "")


def test_a_project_naming_an_unserved_zone_is_refused() raises:
    assert_equal(
        _message(_project(_convert("America/New_York", "UTC"))),
        _not_served("America/New_York"),
    )


def test_a_project_naming_an_unserved_result_zone_is_refused() raises:
    assert_equal(
        _message(_project(_convert("UTC", "America/New_York"))),
        _not_served("America/New_York"),
    )


def test_a_filter_over_utc_lowers() raises:
    assert_equal(_message(_filter(_convert("UTC", "UTC"))), "")


def test_a_filter_naming_an_unserved_zone_is_refused() raises:
    assert_equal(
        _message(_filter(_convert("America/New_York", "UTC"))),
        _not_served("America/New_York"),
    )


def test_a_filter_naming_an_unserved_result_zone_is_refused() raises:
    assert_equal(
        _message(_filter(_convert("UTC", "America/New_York"))),
        _not_served("America/New_York"),
    )


def test_an_aggregate_argument_naming_an_unserved_zone_is_refused() raises:
    assert_equal(_message(_aggregate(_convert("UTC", "UTC"))), "")
    assert_equal(
        _message(_aggregate(_convert("Europe/Paris", "UTC"))),
        _not_served("Europe/Paris"),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

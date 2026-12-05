# =============================================================================
# test_zone_convert_project.mojo: a time zone conversion and a zoned timestamp
# literal through the computed-projection evaluator
# =============================================================================
#
# EXPR_ZONE_CONVERT goes to the column evaluator, which keeps the ticks in UTC;
# the declared output field carries the result time zone. A zoned literal holds
# UTC ticks, so the literal translator and the broadcast read the same ticks as
# for a naive one, and the declared field keeps the zone.
# =============================================================================

from std.collections import Dict
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from dispatch_project.compute_project import eval_project_exprs_over_batch
from dispatch_project.compute_project_routes import _is_zone_convert_output
from dispatch_project.lower_untyped_expr import translate_expr
from eval.expression_executor import DecimalSpec
from kernels.runtime_expr import EXPR_LIT_I64, RuntimeExpr
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import ExprArray

comptime _TICK: Int64 = 1_709_164_800_123_456


def _batch(zone: String) raises -> RecordBatch:
    """Column `t`, a timestamp[us] with a pre-epoch row and a NULL row."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(3)
    arr.set(0, _TICK)
    arr.set(1, Int64(-1_500_001))
    arr._set_null(2)
    var sb = SchemaBuilder()
    if zone.byte_length() > 0:
        sb.add_field(Field.timestamp(String("t"), ArrowType.TIMESTAMP_US, zone, True))
    else:
        sb.add_field(Field(String("t"), ArrowType.TIMESTAMP_US, True))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](arr^, ArrowType.TIMESTAMP_US)
    )
    return rbb.build(sb.build())


def _out_schema(zone: String) raises -> Schema:
    var sb = SchemaBuilder()
    if zone.byte_length() > 0:
        sb.add_field(Field.timestamp(String("x"), ArrowType.TIMESTAMP_US, zone, True))
    else:
        sb.add_field(Field(String("x"), ArrowType.TIMESTAMP_US, True))
    return sb.build()


def _project(
    var batch: RecordBatch, var e: Expr, out_zone: String
) raises -> RecordBatch:
    var exprs = ExprArray()
    exprs.append(e^)
    var out_opt = eval_project_exprs_over_batch(batch^, exprs, _out_schema(out_zone))
    assert_true(Bool(out_opt), "a zone conversion must be served, not declined")
    return out_opt.take()


def _assert_ticks_kept(got: RecordBatch) raises:
    assert_equal(got.num_rows(), 3)
    var col = got.column_at(0).as_primitive[DType.int64]()
    assert_equal(Int(col.get(0)), Int(_TICK))
    assert_equal(Int(col.get(1)), -1_500_001, "a pre-epoch tick is unchanged")
    assert_true(col.is_null(2), "NULL stays NULL")


def test_a_localize_projection_carries_the_declared_utc_zone() raises:
    var e = Expr.alias(
        Expr.zone_convert(Expr.col_ref(String("t")), String("UTC"), String("UTC")),
        String("x"),
    )
    var out = _project(_batch(String("")), e^, String("UTC"))
    assert_equal(out.schema.field_tz(0), String("UTC"))
    _assert_ticks_kept(out)


def test_a_retag_projection_carries_the_declared_utc_zone() raises:
    var e = Expr.zone_convert(Expr.col_ref(String("t")), String(""), String("UTC"))
    var out = _project(_batch(String("UTC")), e^, String("UTC"))
    assert_equal(out.schema.field_tz(0), String("UTC"))
    _assert_ticks_kept(out)


def test_a_to_local_projection_carries_no_zone() raises:
    var e = Expr.zone_convert(Expr.col_ref(String("t")), String("UTC"), String(""))
    var out = _project(_batch(String("UTC")), e^, String(""))
    assert_equal(out.schema.field_tz(0), String(""))
    _assert_ticks_kept(out)


def test_the_route_predicate_matches_a_conversion_under_aliases_only() raises:
    assert_true(
        _is_zone_convert_output(
            Expr.zone_convert(Expr.col_ref(String("t")), String("UTC"), String("UTC"))
        )
    )
    assert_true(
        _is_zone_convert_output(
            Expr.alias(
                Expr.alias(
                    Expr.zone_convert(
                        Expr.col_ref(String("t")), String("UTC"), String("UTC")
                    ),
                    String("a"),
                ),
                String("b"),
            )
        )
    )
    assert_false(_is_zone_convert_output(Expr.col_ref(String("t"))))
    assert_false(
        _is_zone_convert_output(Expr.alias(Expr.col_ref(String("t")), String("a")))
    )


def test_a_zoned_literal_projection_broadcasts_the_ticks_under_the_declared_zone() raises:
    var e = Expr.alias(
        Expr.literal(ScalarValue.timestamp_micros_tz(_TICK, String("UTC"))),
        String("x"),
    )
    var out = _project(_batch(String("")), e^, String("UTC"))
    assert_equal(out.schema.field_tz(0), String("UTC"))
    assert_true(out.schema.field_arrow_type(0) == ArrowType.TIMESTAMP_US)
    var col = out.column_at(0).as_primitive[DType.int64]()
    assert_equal(col.length, 3, "one value per row of the batch")
    for i in range(3):
        assert_equal(Int(col.get(i)), Int(_TICK))


def _lit_i64_of(var sv: ScalarValue) raises -> Int64:
    var pool = List[RuntimeExpr]()
    var strings = List[String]()
    var decimals = List[DecimalSpec]()
    var in_lists = List[List[ScalarValue]]()
    var whens = List[List[Int]]()
    var root = translate_expr(
        Expr.literal(sv^), pool, Dict[String, Int](), Dict[String, Int](),
        strings, decimals, in_lists, whens,
    )
    assert_equal(Int(pool[root].kind), Int(EXPR_LIT_I64))
    return pool[root].i64


def test_a_zoned_literal_translates_to_the_same_ticks_as_a_naive_one() raises:
    assert_equal(
        Int(_lit_i64_of(ScalarValue.timestamp_micros_tz(_TICK, String("UTC")))),
        Int(_TICK),
    )
    assert_equal(
        Int(_lit_i64_of(ScalarValue.timestamp_micros_tz(Int64(-1_500_001), String("UTC")))),
        Int(_lit_i64_of(ScalarValue.timestamp_micros(Int64(-1_500_001)))),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

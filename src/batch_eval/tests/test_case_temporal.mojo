# =============================================================================
# test_case_temporal -- a CASE whose answer is a timestamp or a duration
# =============================================================================
#
# Through `_eval_column_expr`, over hand-built nullable batches: the shape the
# Python frames send to mask a window's value where a group key is missing,
# `CASE WHEN k IS NOT NULL THEN v ELSE CAST(NULL AS <v's type>) END`.
#
#   * Over a DURATION_US and a TIMESTAMP_MS `v`, the answer has `v`'s type,
#     `v`'s value where the condition holds, and NULL elsewhere and where `v`
#     is NULL.
#   * With two WHEN arms the first that holds wins, as for an INT64 CASE.
#   * An ELSE that is neither `v`'s type nor an all-NULL INT64 (a non-NULL
#     integer, a float) is refused by name instead of being read as ticks.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from plan_expr.expr import Expr, UN_IS_NOT_NULL, UN_IS_NULL, WhenCaseData
from plan_expr.scalar_value import ScalarValue
from batch_eval.eval_column import _eval_column_expr


def _ints(vals: List[Int64], null_at: List[Int]) raises -> PrimitiveArray[DType.int64]:
    """An int64 array holding `vals`; each row in `null_at` is NULL."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(vals))
    for i in range(len(vals)):
        arr.set(i, Scalar[DType.int64](vals[i]))
    for j in range(len(null_at)):
        arr._set_null(null_at[j])
    return arr^


def _batch(value_type: ArrowType) raises -> RecordBatch:
    """Rows 0..3: the key `k` is NULL on row 1, the value `v` (of
    `value_type`) is NULL on row 3; NULL slots hold values that would show if
    they were read."""
    var k: List[Int64] = [1, 99, 2, 3]
    var v: List[Int64] = [5, -3, 7, 42]
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, True))
    sb.add_field(Field("v", value_type, True))
    var rbb = RecordBatchBuilder()
    var k_nulls: List[Int] = [1]
    var v_nulls: List[Int] = [3]
    rbb.add_column(Column.from_primitive[DType.int64](_ints(k, k_nulls)))
    rbb.add_column(Column.from_primitive_with_arrow_type[DType.int64](_ints(v, v_nulls), value_type))
    return rbb.build(sb.build())


def _null_of(value_type: ArrowType) -> Expr:
    return Expr.cast_to_arrow(Expr.literal(ScalarValue.null(DType.int64)), value_type)


def _masked(var default: Expr) -> Expr:
    """CASE WHEN k IS NOT NULL THEN v ELSE `default` END."""
    var cases = List[WhenCaseData]()
    cases.append(WhenCaseData(Expr.unary(UN_IS_NOT_NULL, Expr.col_ref("k")), Expr.col_ref("v")))
    return Expr.when(cases^, default^)


def _holds_the_value_where_the_key_is_present(value_type: ArrowType) raises:
    var out = _eval_column_expr(_masked(_null_of(value_type)), _batch(value_type))
    assert_true(out.arrow_type == value_type, String(out.arrow_type))
    assert_equal(out.length(), 4)
    var got = out.as_primitive[DType.int64]()
    assert_equal(got.get(0), Int64(5))
    assert_equal(got.get(2), Int64(7))
    assert_false(out.is_null_at(0))
    assert_true(out.is_null_at(1))
    assert_false(out.is_null_at(2))
    assert_true(out.is_null_at(3))


def test_a_duration_case_answers_the_duration_and_null_elsewhere() raises:
    _holds_the_value_where_the_key_is_present(ArrowType.DURATION_US)


def test_a_timestamp_case_answers_the_timestamp_and_null_elsewhere() raises:
    _holds_the_value_where_the_key_is_present(ArrowType.TIMESTAMP_MS)


def test_the_first_arm_that_holds_wins_in_a_temporal_case() raises:
    # CASE WHEN k IS NULL THEN NULL WHEN k IS NOT NULL THEN v ELSE v END.
    var cases = List[WhenCaseData]()
    cases.append(WhenCaseData(Expr.unary(UN_IS_NULL, Expr.col_ref("k")), _null_of(ArrowType.DURATION_MS)))
    cases.append(WhenCaseData(Expr.unary(UN_IS_NOT_NULL, Expr.col_ref("k")), Expr.col_ref("v")))
    var out = _eval_column_expr(Expr.when(cases^, Expr.col_ref("v")), _batch(ArrowType.DURATION_MS))
    assert_true(out.arrow_type == ArrowType.DURATION_MS, String(out.arrow_type))
    var got = out.as_primitive[DType.int64]()
    assert_equal(got.get(0), Int64(5))
    assert_equal(got.get(2), Int64(7))
    assert_true(out.is_null_at(1))
    assert_true(out.is_null_at(3))


def _error_of(var default: Expr) -> String:
    try:
        _ = _eval_column_expr(_masked(default^), _batch(ArrowType.DURATION_US))
    except e:
        return String(e)
    return String("")


def test_an_else_of_another_type_is_refused_by_name() raises:
    var integer = _error_of(Expr.literal(ScalarValue.from_int(0)))
    assert_true("CASE/WHEN ELSE type mismatch" in integer, integer)
    var real = _error_of(Expr.literal(ScalarValue.from_float(1.5)))
    assert_true("CASE/WHEN ELSE type mismatch" in real, real)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

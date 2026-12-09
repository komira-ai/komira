# =============================================================================
# test_timestamp_difference -- a timestamp minus a timestamp is a duration, and
# a duration column compares with an integer literal in its own ticks
# =============================================================================
#
# Through `_eval_column_expr` (the projection route) and `_eval_predicate` (the
# filter route), over hand-built nullable batches.
#
#   * `a - b` over two TIMESTAMP columns of one unit is a DURATION column of
#     that unit holding the int64 difference a - b of the ticks, NULL where
#     either side is NULL, negative where b is later than a. TIMESTAMP (the
#     default unit) and TIMESTAMP_US give DURATION_US; _S, _MS and _NS give
#     DURATION_S, _MS and _NS.
#   * Two timestamps of different units are refused by name.
#   * Only `-` is defined on a pair of timestamps: `+`, `*` and `/` keep
#     raising.
#   * `d < 5`, `d <= 5`, `d = 5`, `d >= 5`, `d > 5` and `d <> 5` over a
#     DURATION column read the literal as a count of the column's ticks, and
#     the row that equals the literal is the edge between < and <=.
#   * A computed difference `(a - b) OP n` reads `n` the same way, NULL
#     where either timestamp is.
#
# Named errors the tests match, as substrings:
#   "cannot subtract timestamps of different units: timestamp[us] and timestamp[ms]"
#   "unsupported column types for binary op" (add, multiply, divide)
# The typing of the projection (`field_for_expr`) names the mixed-unit
# difference with the same sentence as the evaluation.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from plan_expr.expr import (
    Expr,
    BIN_ADD,
    BIN_DIV,
    BIN_EQ,
    BIN_GE,
    BIN_GT,
    BIN_LE,
    BIN_LT,
    BIN_MUL,
    BIN_NE,
    BIN_SUB,
)
from plan_expr.scalar_value import ScalarValue
from column_kernels.compiler_helpers import field_for_expr
from batch_eval.eval_column import _eval_column_expr
from batch_eval.eval_predicate import _eval_predicate


def _ticks(vals: List[Int64], null_at: List[Int]) raises -> PrimitiveArray[DType.int64]:
    """An int64 array holding `vals`; each row in `null_at` is NULL."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(vals))
    for i in range(len(vals)):
        arr.set(i, Scalar[DType.int64](vals[i]))
    # `set` marks a lane VALID, so the nulls are imposed after the writes.
    for j in range(len(null_at)):
        arr._set_null(null_at[j])
    return arr^


def _pair(
    unit_a: ArrowType,
    a: List[Int64],
    a_nulls: List[Int],
    unit_b: ArrowType,
    b: List[Int64],
    b_nulls: List[Int],
) raises -> RecordBatch:
    """A batch of two nullable timestamp columns `a` and `b`."""
    var sb = SchemaBuilder()
    sb.add_field(Field.timestamp("a", unit_a, "", True))
    sb.add_field(Field.timestamp("b", unit_b, "", True))
    var rbb = RecordBatchBuilder()
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](_ticks(a, a_nulls), unit_a)
    )
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](_ticks(b, b_nulls), unit_b)
    )
    return rbb.build(sb.build())


def _sub(batch: RecordBatch) raises -> Column[HeapRegion]:
    return _eval_column_expr(
        Expr.binary(BIN_SUB, Expr.col_ref("a"), Expr.col_ref("b")), batch
    )


def _error_of(batch: RecordBatch, op: UInt8) -> String:
    """The text `a <op> b` raises with, or an empty string when it answers."""
    try:
        _ = _eval_column_expr(
            Expr.binary(op, Expr.col_ref("a"), Expr.col_ref("b")), batch
        )
    except e:
        return String(e)
    return String("")


def _difference_in_unit(unit: ArrowType, want: ArrowType) raises:
    # Rows: 100-40, 40-100 (negative), 7-7 (zero), a NULL on the left, a NULL
    # on the right, and a NULL on both. NULL slots hold values that would
    # change the answer if they were read.
    var a: List[Int64] = [100, 40, 7, 999, 50, 888]
    var b: List[Int64] = [40, 100, 7, 1, 777, 666]
    var a_nulls: List[Int] = [3, 5]
    var b_nulls: List[Int] = [4, 5]
    var out = _sub(_pair(unit, a, a_nulls, unit, b, b_nulls))
    assert_true(out.arrow_type == want, String(out.arrow_type))
    assert_equal(out.length(), 6)
    var got = out.as_primitive[DType.int64]()
    assert_equal(got.get(0), Int64(60))
    assert_equal(got.get(1), Int64(-60))
    assert_equal(got.get(2), Int64(0))
    assert_false(out.is_null_at(0))
    assert_false(out.is_null_at(1))
    assert_false(out.is_null_at(2))
    assert_true(out.is_null_at(3))
    assert_true(out.is_null_at(4))
    assert_true(out.is_null_at(5))


def test_timestamp_us_minus_timestamp_us_is_duration_us() raises:
    _difference_in_unit(ArrowType.TIMESTAMP_US, ArrowType.DURATION_US)


def test_timestamp_default_unit_minus_itself_is_duration_us() raises:
    _difference_in_unit(ArrowType.TIMESTAMP, ArrowType.DURATION_US)


def test_timestamp_ms_minus_timestamp_ms_is_duration_ms() raises:
    _difference_in_unit(ArrowType.TIMESTAMP_MS, ArrowType.DURATION_MS)


def test_timestamp_s_minus_timestamp_s_is_duration_s() raises:
    _difference_in_unit(ArrowType.TIMESTAMP_S, ArrowType.DURATION_S)


def test_timestamp_ns_minus_timestamp_ns_is_duration_ns() raises:
    _difference_in_unit(ArrowType.TIMESTAMP_NS, ArrowType.DURATION_NS)


def test_a_timestamp_difference_with_no_nulls_has_no_nulls() raises:
    var a: List[Int64] = [1_700_000_000_000_000, 5]
    var b: List[Int64] = [1_699_999_999_000_000, 9]
    var none = List[Int]()
    var out = _sub(
        _pair(ArrowType.TIMESTAMP_US, a, none, ArrowType.TIMESTAMP_US, b, none)
    )
    assert_true(out.arrow_type == ArrowType.DURATION_US)
    assert_equal(out.null_count(), 0)
    var got = out.as_primitive[DType.int64]()
    assert_equal(got.get(0), Int64(1_000_000))
    assert_equal(got.get(1), Int64(-4))


def test_a_timestamp_difference_over_zero_rows_is_an_empty_duration() raises:
    var none = List[Int]()
    var empty = List[Int64]()
    var out = _sub(
        _pair(ArrowType.TIMESTAMP_MS, empty, none, ArrowType.TIMESTAMP_MS, empty, none)
    )
    assert_true(out.arrow_type == ArrowType.DURATION_MS)
    assert_equal(out.length(), 0)


def test_timestamps_of_different_units_cannot_be_subtracted() raises:
    var v: List[Int64] = [1, 2]
    var none = List[Int]()
    var mixed = _pair(ArrowType.TIMESTAMP_US, v, none, ArrowType.TIMESTAMP_MS, v, none)
    var text = _error_of(mixed, BIN_SUB)
    assert_true(
        "cannot subtract timestamps of different units: timestamp[us] and timestamp[ms]"
        in text,
        text,
    )
    var other = _pair(ArrowType.TIMESTAMP_S, v, none, ArrowType.TIMESTAMP_NS, v, none)
    var other_text = _error_of(other, BIN_SUB)
    assert_true(
        "cannot subtract timestamps of different units: timestamp[s] and timestamp[ns]"
        in other_text,
        other_text,
    )


def test_the_declared_type_of_a_projected_timestamp_difference_is_a_duration() raises:
    var v: List[Int64] = [1, 2]
    var none = List[Int]()
    var us = _pair(ArrowType.TIMESTAMP_US, v, none, ArrowType.TIMESTAMP_US, v, none)
    var diff = Expr.binary(BIN_SUB, Expr.col_ref("a"), Expr.col_ref("b"))
    assert_true(field_for_expr(diff, us.schema).arrow_type == ArrowType.DURATION_US)
    var ms = _pair(ArrowType.TIMESTAMP_MS, v, none, ArrowType.TIMESTAMP_MS, v, none)
    assert_true(field_for_expr(diff, ms.schema).arrow_type == ArrowType.DURATION_MS)


def test_the_declared_type_of_a_mixed_unit_timestamp_difference_is_refused() raises:
    var v: List[Int64] = [1, 2]
    var none = List[Int]()
    var mixed = _pair(ArrowType.TIMESTAMP_US, v, none, ArrowType.TIMESTAMP_MS, v, none)
    var diff = Expr.binary(BIN_SUB, Expr.col_ref("a"), Expr.col_ref("b"))
    var text = String("")
    try:
        _ = field_for_expr(diff, mixed.schema)
    except e:
        text = String(e)
    assert_true(
        "cannot subtract timestamps of different units: timestamp[us] and timestamp[ms]"
        in text,
        text,
    )


def test_the_declared_type_of_an_aliased_mixed_unit_difference_is_refused() raises:
    var v: List[Int64] = [1, 2]
    var none = List[Int]()
    var mixed = _pair(ArrowType.TIMESTAMP_NS, v, none, ArrowType.TIMESTAMP_S, v, none)
    var diff = Expr.alias(
        Expr.binary(BIN_SUB, Expr.col_ref("a"), Expr.col_ref("b")), "gap"
    )
    var text = String("")
    try:
        _ = field_for_expr(diff, mixed.schema)
    except e:
        text = String(e)
    assert_true(
        "cannot subtract timestamps of different units: timestamp[ns] and timestamp[s]"
        in text,
        text,
    )


def test_adding_multiplying_or_dividing_two_timestamps_is_refused() raises:
    var v: List[Int64] = [1, 2]
    var none = List[Int]()
    var same = _pair(ArrowType.TIMESTAMP_US, v, none, ArrowType.TIMESTAMP_US, v, none)
    assert_true("unsupported column types for binary op" in _error_of(same, BIN_ADD))
    assert_true("unsupported column types for binary op" in _error_of(same, BIN_MUL))
    assert_true("unsupported column types for binary op" in _error_of(same, BIN_DIV))
    # The one defined operator answers over the same batch.
    assert_equal(_error_of(same, BIN_SUB), "")


# -----------------------------------------------------------------------------
# A DURATION column against an integer literal
# -----------------------------------------------------------------------------


def _duration_batch(unit: ArrowType) raises -> RecordBatch:
    """One nullable duration column `d` = [-5, 0, 5, 10, NULL] (the NULL slot
    holds 5, the literal's value)."""
    var vals: List[Int64] = [-5, 0, 5, 10, 5]
    var nulls: List[Int] = [4]
    var sb = SchemaBuilder()
    sb.add_field(Field("d", unit, True))
    var rbb = RecordBatchBuilder()
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](_ticks(vals, nulls), unit)
    )
    return rbb.build(sb.build())


def _rows(m: BooleanArray) raises -> String:
    """The selected row indexes, as "1,2,3"."""
    var out = String("")
    for i in range(m.length):
        if m.get(i):
            if out.byte_length() > 0:
                out += ","
            out += String(i)
    return out^


def _select(batch: RecordBatch, op: UInt8, literal: Int) raises -> String:
    return _rows(
        _eval_predicate(
            Expr.binary(op, Expr.col_ref("d"), Expr.literal(ScalarValue.from_int(literal))),
            batch,
        )
    )


def _duration_comparisons(unit: ArrowType) raises:
    var b = _duration_batch(unit)
    var u = String(unit)
    assert_equal(_select(b, BIN_LT, 5), "0,1", u + ": d < 5")
    assert_equal(_select(b, BIN_LE, 5), "0,1,2", u + ": d <= 5")
    assert_equal(_select(b, BIN_EQ, 5), "2", u + ": d = 5")
    assert_equal(_select(b, BIN_GE, 5), "2,3", u + ": d >= 5")
    assert_equal(_select(b, BIN_GT, 5), "3", u + ": d > 5")
    assert_equal(_select(b, BIN_NE, 5), "0,1,3", u + ": d <> 5")
    assert_equal(_select(b, BIN_LT, -5), "", u + ": d < -5")
    assert_equal(_select(b, BIN_GE, -5), "0,1,2,3", u + ": d >= -5")
    assert_equal(_select(b, BIN_EQ, 0), "1", u + ": d = 0")


def _select_difference(batch: RecordBatch, op: UInt8, literal: Int) raises -> String:
    var difference = Expr.binary(BIN_SUB, Expr.col_ref("a"), Expr.col_ref("b"))
    return _rows(_eval_predicate(Expr.binary(op, difference^, Expr.literal(ScalarValue.from_int(literal))), batch))


def test_a_computed_difference_compares_with_an_integer_literal_in_ticks() raises:
    # a - b: 60, -60, 0, then NULL on rows 3, 4 and 5.
    var a: List[Int64] = [100, 40, 7, 999, 50, 888]
    var b: List[Int64] = [40, 100, 7, 1, 777, 666]
    var a_nulls: List[Int] = [3, 5]
    var b_nulls: List[Int] = [4, 5]
    var batch = _pair(ArrowType.TIMESTAMP_US, a, a_nulls, ArrowType.TIMESTAMP_US, b, b_nulls)
    assert_equal(_select_difference(batch, BIN_GT, 0), "0", "(a - b) > 0")
    assert_equal(_select_difference(batch, BIN_GE, 0), "0,2", "(a - b) >= 0")
    assert_equal(_select_difference(batch, BIN_LT, 0), "1", "(a - b) < 0")
    assert_equal(_select_difference(batch, BIN_LE, -60), "1", "(a - b) <= -60")
    assert_equal(_select_difference(batch, BIN_EQ, 60), "0", "(a - b) = 60")
    assert_equal(_select_difference(batch, BIN_NE, 0), "0,1", "(a - b) <> 0")


def test_a_duration_us_column_compares_with_an_integer_literal_in_ticks() raises:
    _duration_comparisons(ArrowType.DURATION_US)


def test_a_duration_ms_column_compares_with_an_integer_literal_in_ticks() raises:
    _duration_comparisons(ArrowType.DURATION_MS)


def test_a_duration_s_column_compares_with_an_integer_literal_in_ticks() raises:
    _duration_comparisons(ArrowType.DURATION_S)


def test_a_duration_ns_column_compares_with_an_integer_literal_in_ticks() raises:
    _duration_comparisons(ArrowType.DURATION_NS)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

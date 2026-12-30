# =============================================================================
# test_row_sample_projection: EXPR_ROW_SAMPLE through the projection evaluator
# and the filter path
# =============================================================================
#
# The batch has five rows. `id` INT64 [0, 1, -1, 7, NULL]; `b` INT64
# [1, NULL, 0, 2, 5]; `other` INT64 [10, 20, NULL, 40, 50] (a NULL in a column
# the sample does not read); `n` INT32; `s` STRING.
#
# THE ORACLE: the key and mix values are the upstream xxHash v0.8.3 XXH3-64
# vectors of the little-endian ids; under seed 0 the hashes of ids 0, 1, -1
# and 7 are 0xc77b3abb6f87acd9, 0x2fbc593564db792e, 0x5111c7e47d784413 and
# 0x81671e58d6b596af.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.selection_vector import SelectionVector
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from column_kernels.compiler_helpers import field_for_expr
from kernels.row_sample import row_sample_mix_array
from plan_expr.expr import Expr, UN_NOT
from batch_eval.conjunction import evaluate_filter_narrowed
from batch_eval.eval_column import _eval_column_expr
from batch_eval.predicate_null_scope import (
    _collect_predicate_col_refs,
    predicate_null_scope_unhandled_tag,
)


def _int64_column(
    values: List[Int64], nulls: List[Int]
) raises -> Column[HeapRegion]:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(values))
    for i in range(len(values)):
        arr.set(i, values[i])
    for j in range(len(nulls)):
        arr._set_null(nulls[j])
    return Column.from_primitive[DType.int64](arr^)


def _batch() raises -> RecordBatch:
    var id_values: List[Int64] = [0, 1, -1, 7, 0]
    var b_values: List[Int64] = [1, 0, 0, 2, 5]
    var other_values: List[Int64] = [10, 20, 0, 40, 50]
    var na = PrimitiveArray[DType.int32].allocate(5)
    for i in range(5):
        na.set(i, Int32(i))
    var ss = List[String]()
    for _ in range(5):
        ss.append(String("x"))

    var sb = SchemaBuilder()
    sb.add_field(Field(String("id"), ArrowType.INT64, True))
    sb.add_field(Field(String("b"), ArrowType.INT64, True))
    sb.add_field(Field(String("other"), ArrowType.INT64, True))
    sb.add_field(Field(String("n"), ArrowType.INT32, False))
    sb.add_field(Field(String("s"), ArrowType.STRING, False))
    var rb = RecordBatchBuilder()
    rb.add_column(_int64_column(id_values, [4]))
    rb.add_column(_int64_column(b_values, [1]))
    rb.add_column(_int64_column(other_values, [2]))
    rb.add_column(Column.from_primitive[DType.int32](na^))
    rb.add_column(Column.from_string(StringArray.from_strings(ss)))
    return rb.build(sb.build())


def _id() -> Expr:
    return Expr.col_ref("id")


def _assert_declared_matches(
    expr: Expr, batch: RecordBatch, col: Column[HeapRegion]
) raises:
    var declared = field_for_expr(expr, batch.schema)
    assert_true(declared.arrow_type == col.arrow_type)
    assert_equal(col.length(), batch.num_rows())


def _assert_refused(expr: Expr, batch: RecordBatch, want: String) raises:
    var raised = False
    var message = String("")
    try:
        _ = _eval_column_expr(expr, batch)
    except err:
        raised = True
        message = String(err)
    assert_true(raised)
    assert_equal(message, want)


def test_key_projects_an_int64_column_of_sort_keys_and_matches_declared() raises:
    var batch = _batch()
    var e = Expr.row_sample_key(0, _id())
    var col = _eval_column_expr(e, batch)
    _assert_declared_matches(e, batch, col)
    assert_true(col.arrow_type == ArrowType.INT64)
    var arr = col.as_primitive[DType.int64]()
    assert_equal(arr.get(0), Int64(5150775175532752089))
    assert_equal(arr.get(1), Int64(-5783649735590315730))
    assert_equal(arr.get(2), Int64(-3381702061007027181))
    assert_equal(arr.get(3), Int64(101082883547305647))
    assert_true(col.is_null_at(4))
    assert_equal(col.null_count(), 1)


def test_key_depends_on_the_seed() raises:
    var batch = _batch()
    var col = _eval_column_expr(Expr.row_sample_key(7, _id()), batch)
    var arr = col.as_primitive[DType.int64]()
    assert_equal(arr.get(0), Int64(-4089782428211319831))
    assert_equal(arr.get(2), Int64(-4708170761812154943))


def test_in_range_projects_a_boolean_column_and_matches_declared() raises:
    var batch = _batch()
    # [2^62, 3 * 2^62) holds ids -1 (0x5111...) and 7 (0x8167...).
    var e = Expr.row_sample_in_range(
        0, 0x4000000000000000, 0xC000000000000000, True, _id()
    )
    var col = _eval_column_expr(e, batch)
    _assert_declared_matches(e, batch, col)
    assert_true(col.arrow_type == ArrowType.BOOL)
    var arr = col.as_boolean()
    assert_false(arr.get(0))
    assert_false(arr.get(1))
    assert_true(arr.get(2))
    assert_true(arr.get(3))
    assert_true(col.is_null_at(4))
    assert_equal(col.null_count(), 1)


def test_in_range_without_an_upper_bound_keeps_every_hash_from_lo() raises:
    var batch = _batch()
    var e = Expr.row_sample_in_range(0, 0x8000000000000000, 0, False, _id())
    var arr = _eval_column_expr(e, batch).as_boolean()
    assert_true(arr.get(0))
    assert_false(arr.get(1))
    assert_false(arr.get(2))
    assert_true(arr.get(3))


def test_mix_projects_an_int64_column_and_is_null_when_either_side_is() raises:
    var batch = _batch()
    var e = Expr.row_sample_mix(_id(), Expr.col_ref("b"))
    var col = _eval_column_expr(e, batch)
    _assert_declared_matches(e, batch, col)
    assert_true(col.arrow_type == ArrowType.INT64)
    var arr = col.as_primitive[DType.int64]()
    assert_equal(arr.get(0), Int64(935533381143019749))
    assert_true(col.is_null_at(1))
    assert_equal(arr.get(2), Int64(2930962154396670229))
    var pair_a: List[Int64] = [7]
    var pair_b: List[Int64] = [2]
    var pair = row_sample_mix_array(
        _int64_column(pair_a, List[Int]()).as_primitive[DType.int64](),
        _int64_column(pair_b, List[Int]()).as_primitive[DType.int64](),
    )
    assert_equal(arr.get(3), pair.get(0))
    assert_true(col.is_null_at(4))
    assert_equal(col.null_count(), 2)


def test_each_op_under_an_alias_evaluates_the_child() raises:
    var batch = _batch()
    var col = _eval_column_expr(
        Expr.alias(Expr.row_sample_key(0, _id()), String("k")), batch
    )
    assert_equal(
        col.as_primitive[DType.int64]().get(1), Int64(-5783649735590315730)
    )


def test_the_id_may_be_a_computed_int64_column() raises:
    var batch = _batch()
    var col = _eval_column_expr(
        Expr.row_sample_key(0, Expr.alias(_id(), String("i"))), batch
    )
    assert_equal(
        col.as_primitive[DType.int64]().get(0), Int64(5150775175532752089)
    )


def test_a_non_int64_id_is_refused_by_name() raises:
    var batch = _batch()
    var int32_name = String(ArrowType.INT32)
    var string_name = String(ArrowType.STRING)
    _assert_refused(
        Expr.row_sample_key(0, Expr.col_ref("n")),
        batch,
        "PipelineCompiler: EXPR_ROW_SAMPLE id must be INT64, got " + int32_name,
    )
    _assert_refused(
        Expr.row_sample_in_range(0, 0, 0, False, Expr.col_ref("s")),
        batch,
        "PipelineCompiler: EXPR_ROW_SAMPLE id must be INT64, got "
        + string_name,
    )
    _assert_refused(
        Expr.row_sample_mix(_id(), Expr.col_ref("n")),
        batch,
        "PipelineCompiler: EXPR_ROW_SAMPLE id must be INT64, got " + int32_name,
    )


def test_an_op_outside_the_known_ops_is_refused_by_name() raises:
    var batch = _batch()
    var children = List[Expr]()
    children.append(_id())
    _assert_refused(
        Expr.row_sample(UInt8(9), 0, 0, 0, False, 1, children^),
        batch,
        "PipelineCompiler: EXPR_ROW_SAMPLE op 9 is not a row-sample op this evaluator knows",
    )


# ---- the filter path ----------------------------------------------------


def _passing(sv: SelectionVector) raises -> List[Int]:
    var out = List[Int]()
    var ptr = sv.indices._typed_ptr_ro()
    for i in range(sv.length()):
        out.append(Int(ptr[i]))
    return out^


def _assert_rows(got: List[Int], want: List[Int]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def test_a_filter_keeps_exactly_the_rows_whose_hash_is_in_range() raises:
    var batch = _batch()
    var pred = Expr.row_sample_in_range(
        0, 0x4000000000000000, 0xC000000000000000, True, _id()
    )
    # Rows 2 and 3 hash into the window; row 2 has a NULL in `other`, a column
    # the sample does not read, and stays.
    _assert_rows(_passing(evaluate_filter_narrowed(batch, pred)), [2, 3])


def test_a_filter_drops_the_row_with_a_null_id() raises:
    var batch = _batch()
    var pred = Expr.row_sample_in_range(0, 0, 0, False, _id())
    # Every hash is at or above 0; row 4 has a NULL id.
    _assert_rows(_passing(evaluate_filter_narrowed(batch, pred)), [0, 1, 2, 3])


def test_a_filter_keeps_a_row_with_a_null_in_an_unrelated_column() raises:
    var batch = _batch()
    var pred = Expr.row_sample_in_range(0, 0, 0, False, _id())
    var kept = _passing(evaluate_filter_narrowed(batch, pred))
    # Row 1 has NULL `b` and row 2 has NULL `other`; neither is a column of the
    # predicate, so both rows are kept.
    assert_equal(kept[1], 1)
    assert_equal(kept[2], 2)


def test_not_in_range_keeps_the_rows_outside_the_window_and_drops_null() raises:
    var batch = _batch()
    var pred = Expr.unary(
        UN_NOT,
        Expr.row_sample_in_range(
            0, 0x4000000000000000, 0xC000000000000000, True, _id()
        ),
    )
    # Rows 0 and 1 hash outside the window; the NULL id row is UNKNOWN.
    _assert_rows(_passing(evaluate_filter_narrowed(batch, pred)), [0, 1])


def test_a_key_as_a_predicate_is_refused_by_name() raises:
    var batch = _batch()
    var raised = False
    var message = String("")
    try:
        _ = evaluate_filter_narrowed(batch, Expr.row_sample_key(0, _id()))
    except err:
        raised = True
        message = String(err)
    assert_true(raised)
    assert_equal(
        message,
        "PipelineCompiler: EXPR_ROW_SAMPLE op KEY is not a BOOLEAN and cannot be used as a predicate (only IN_RANGE can)",
    )


def test_a_mix_as_a_predicate_is_refused_by_name() raises:
    var batch = _batch()
    var raised = False
    var message = String("")
    try:
        _ = evaluate_filter_narrowed(
            batch, Expr.row_sample_mix(_id(), Expr.col_ref("b"))
        )
    except err:
        raised = True
        message = String(err)
    assert_true(raised)
    assert_equal(
        message,
        "PipelineCompiler: EXPR_ROW_SAMPLE op MIX is not a BOOLEAN and cannot be used as a predicate (only IN_RANGE can)",
    )


def test_an_unknown_op_as_a_predicate_is_refused_by_number() raises:
    var batch = _batch()
    var children = List[Expr]()
    children.append(_id())
    var raised = False
    var message = String("")
    try:
        _ = evaluate_filter_narrowed(
            batch, Expr.row_sample(UInt8(9), 0, 0, 0, False, 1, children^)
        )
    except err:
        raised = True
        message = String(err)
    assert_true(raised)
    assert_equal(
        message,
        "PipelineCompiler: EXPR_ROW_SAMPLE op 9 is not a BOOLEAN and cannot be used as a predicate (only IN_RANGE can)",
    )


# ---- the NULL scope of the predicate walk --------------------------------
#
# A row sample is NULL exactly where an id child is NULL, so the walk names the
# id columns and no other. Schema columns: id = 0, b = 1, other = 2.


def _scope(pred: Expr) raises -> List[Int]:
    var batch = _batch()
    assert_equal(predicate_null_scope_unhandled_tag(pred, batch.schema), -1)
    var out = List[Int]()
    var unhandled = -1
    _collect_predicate_col_refs(pred, batch.schema, out, unhandled)
    assert_equal(unhandled, -1)
    return out^


def test_an_in_range_predicate_is_scoped_to_its_id_column() raises:
    var got = _scope(Expr.row_sample_in_range(0, 0, 0, False, _id()))
    assert_equal(len(got), 1)
    assert_equal(got[0], 0)


def test_a_mix_is_scoped_to_both_of_its_columns() raises:
    var got = _scope(Expr.row_sample_mix(_id(), Expr.col_ref("b")))
    assert_equal(len(got), 2)
    assert_equal(got[0], 0)
    assert_equal(got[1], 1)


def test_a_key_is_scoped_to_its_id_column() raises:
    var got = _scope(Expr.row_sample_key(3, Expr.col_ref("other")))
    assert_equal(len(got), 1)
    assert_equal(got[0], 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

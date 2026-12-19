# =============================================================================
# EXPR_LIST_GET: the projection and predicate paths evaluate `list[i]`
# =============================================================================
#
# The list is a stored LIST<STRING> column or `regexp_split_to_array(s, ',')`
# (the shape `string_split(s, ',')[i]` lowers to). The position is a literal
# or a column. Cases: positions 1, 2, -1, 0 and past the end; a NULL list, a
# NULL position, a NULL literal position and an empty input string; the output
# Field of the node agreeing with the evaluated column's type; and a
# comparison whose left side is the subscript, evaluated as a predicate.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from batch_eval.eval_column import _eval_column_expr
from batch_eval.eval_predicate import _eval_predicate
from plan_expr.expr import BIN_EQ, Expr
from plan_expr.scalar_value import ScalarValue
from byte_buffer.heap_region import HeapRegion
from plan_ir.logical_plan import _infer_expr_field


def _lit(v: Int) -> Expr:
    return Expr.literal(ScalarValue.from_int(v))


def _c(name: StaticString) -> Expr:
    return Expr.col_ref(String(name))


def _batch() raises -> RecordBatch:
    """Five rows. `s` STRING: "a,b,c", "x", "", NULL, "p,q". `parts`
    LIST<STRING>: [a,b,c], [x], [], NULL, [p,q]. `i` INT64: 1, 1, 1, 1, -1;
    `j` INT64 with a NULL in row 1: 3, NULL, 1, 1, 2."""
    var strs = List[String]()
    strs.append(String("a,b,c"))
    strs.append(String("x"))
    strs.append(String(""))
    strs.append(String(""))
    strs.append(String("p,q"))
    var svalid: List[Bool] = [True, True, True, False, True]
    var lists = List[List[String]]()
    var l0 = List[String]()
    l0.append(String("a"))
    l0.append(String("b"))
    l0.append(String("c"))
    lists.append(l0^)
    var l1 = List[String]()
    l1.append(String("x"))
    lists.append(l1^)
    lists.append(List[String]())
    lists.append(List[String]())
    var l4 = List[String]()
    l4.append(String("p"))
    l4.append(String("q"))
    lists.append(l4^)
    var i_vals = List[Scalar[DType.int64]]()
    var j_vals = List[Scalar[DType.int64]]()
    for r in range(5):
        i_vals.append(Scalar[DType.int64](1))
    i_vals[4] = Scalar[DType.int64](-1)
    j_vals.append(Scalar[DType.int64](3))
    j_vals.append(Scalar[DType.int64](0))
    j_vals.append(Scalar[DType.int64](1))
    j_vals.append(Scalar[DType.int64](1))
    j_vals.append(Scalar[DType.int64](2))
    var j_arr = PrimitiveArray[DType.int64].from_list(j_vals)
    var j_col = Column.from_primitive[DType.int64](j_arr^)
    var bm = Bitmap.create_all_valid(5)
    bm.clear(1)
    j_col._validity = Optional[Bitmap[HeapRegion]](bm^)
    j_col._null_count = 1
    var sb = SchemaBuilder()
    sb.add_field(Field(String("s"), ArrowType.STRING, True))
    sb.add_field(Field.list_of_string(String("parts"), True))
    sb.add_field(Field(String("i"), ArrowType.INT64, False))
    sb.add_field(Field(String("j"), ArrowType.INT64, True))
    var rbb = RecordBatchBuilder.with_capacity(4)
    rbb.add_column(Column.from_string(StringArray.from_strings_with_validity(strs, svalid)))
    rbb.add_column(Column.from_list(ListArray.from_string_lists(lists, svalid)))
    rbb.add_column(Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(i_vals)))
    rbb.add_column(j_col^)
    return rbb.build(sb.build())


def _split() -> Expr:
    return Expr.regexp_split_to_array(_c("s"), String(","))


def _assert_rows(col: Column[HeapRegion], want: List[String], present: List[Bool]) raises:
    assert_equal(col.length(), len(want))
    var sa = col.as_string()
    for r in range(len(want)):
        if present[r]:
            assert_false(col.is_null_at(r))
            assert_equal(sa.get(r), want[r])
        else:
            assert_true(col.is_null_at(r))


def test_literal_position_over_a_stored_list_column() raises:
    """`parts[1]` reads the first element of each list; an empty list and a
    NULL list give NULL."""
    var batch = _batch()
    var out = _eval_column_expr(Expr.list_get(_c("parts"), _lit(1)), batch)
    _assert_rows(
        out,
        ["a", "x", "", "", "p"],
        [True, True, False, False, True],
    )


def test_negative_literal_position_reads_from_the_end() raises:
    """`parts[-1]` is the last element, so three-element and one-element lists
    differ."""
    var batch = _batch()
    var out = _eval_column_expr(Expr.list_get(_c("parts"), _lit(-1)), batch)
    _assert_rows(
        out,
        ["c", "x", "", "", "q"],
        [True, True, False, False, True],
    )


def test_zero_and_past_the_end_positions_give_null() raises:
    """Position 0 and position 3 on two-element lists are NULL for every
    row without a third element."""
    var batch = _batch()
    var zero = _eval_column_expr(Expr.list_get(_c("parts"), _lit(0)), batch)
    for r in range(5):
        assert_true(zero.is_null_at(r))
    var third = _eval_column_expr(Expr.list_get(_c("parts"), _lit(3)), batch)
    _assert_rows(
        third,
        ["c", "", "", "", ""],
        [True, False, False, False, False],
    )


def test_column_position_with_null_position_row() raises:
    """A position column is read per row; the row whose position is NULL gives
    NULL even though the list is not."""
    var batch = _batch()
    var out = _eval_column_expr(Expr.list_get(_c("parts"), _c("j")), batch)
    _assert_rows(
        out,
        ["c", "", "", "", "q"],
        [True, False, False, False, True],
    )
    var by_i = _eval_column_expr(Expr.list_get(_c("parts"), _c("i")), batch)
    _assert_rows(
        by_i,
        ["a", "x", "", "", "q"],
        [True, True, False, False, True],
    )


def test_null_literal_position_gives_all_null() raises:
    """A NULL literal position gives NULL for every row."""
    var batch = _batch()
    var e = Expr.list_get(
        _c("parts"), Expr.literal(ScalarValue.null(DType.int64))
    )
    var out = _eval_column_expr(e, batch)
    assert_equal(out.length(), 5)
    for r in range(5):
        assert_true(out.is_null_at(r))


def test_split_to_array_parent_serves_string_split_subscripts() raises:
    """`regexp_split_to_array(s, ',')[2]` and `[-1]`: the second piece, and the
    last; "x" has no second piece, "" splits to [""] and a NULL string stays
    NULL."""
    var batch = _batch()
    var second = _eval_column_expr(Expr.list_get(_split(), _lit(2)), batch)
    _assert_rows(
        second,
        ["b", "", "", "", "q"],
        [True, False, False, False, True],
    )
    var last = _eval_column_expr(Expr.list_get(_split(), _lit(-1)), batch)
    _assert_rows(
        last,
        ["c", "x", "", "", "q"],
        [True, True, True, False, True],
    )


def test_output_field_matches_the_evaluated_column() raises:
    """The Field the plan infers for `parts[1]` is a nullable STRING named
    `list_get`, the type the evaluator produces; a non-LIST parent infers
    NULL."""
    var batch = _batch()
    var e = Expr.list_get(_c("parts"), _lit(1))
    var field = _infer_expr_field(e, batch.schema)
    var out = _eval_column_expr(e, batch)
    assert_true(field.arrow_type == out.arrow_type)
    assert_true(field.arrow_type == ArrowType.STRING)
    assert_true(field.nullable)
    assert_equal(field.name, String("list_get"))
    var bad = _infer_expr_field(Expr.list_get(_c("s"), _lit(1)), batch.schema)
    assert_true(bad.arrow_type == ArrowType.NULL)


def test_comparison_over_a_subscript_is_a_predicate() raises:
    """`split(s, ',')[2] = 'b'` selects only row 0; the rows whose subscript is
    NULL are not selected."""
    var batch = _batch()
    var e = Expr.binary(
        BIN_EQ,
        Expr.list_get(_split(), _lit(2)),
        Expr.literal(ScalarValue.from_string(String("b"))),
    )
    var mask = _eval_predicate(e, batch)
    assert_true(mask.get(0))
    for r in range(1, 5):
        assert_false(mask.get(r))
    var q = Expr.binary(
        BIN_EQ,
        Expr.list_get(_c("parts"), _lit(-1)),
        Expr.literal(ScalarValue.from_string(String("q"))),
    )
    var mask2 = _eval_predicate(q, batch)
    assert_true(mask2.get(4))
    assert_equal(mask2.true_count(), 1)


def test_non_list_parent_is_refused_by_name() raises:
    """Subscripting a STRING column raises the kernel's named error."""
    var batch = _batch()
    var msg = String("")
    try:
        _ = _eval_column_expr(Expr.list_get(_c("s"), _lit(1)), batch)
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "list_get: the first argument must be a LIST column with one item"
        " child, got " + String(ArrowType.STRING),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

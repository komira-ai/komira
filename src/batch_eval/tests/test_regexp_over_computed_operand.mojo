"""A `regexp_*` over a COMPUTED operand — `regexp_full_match(lower(s), ...)`,
a full match over a `regexp_replace` — in both evaluation contexts.

`EXPR_REGEXP` resolved its child with `resolve_col_index`, so any operand
other than a bare column raised `PipelineCompiler: cannot resolve column index
from expression tag`, in a projection and in a predicate. The operand is now
materialized with `_eval_column_expr` first, as the `EXPR_STRING_OP` arms do
(`test_string_op_over_computed_operand.mojo`). The pandas-shaped `astype` of a
string column builds exactly such a plan: a full match over the column with
its Unicode spaces removed by a `regexp_replace`.

The fixture is s = ["Abc", "aBC", NULL, "x\u00a012", "\u00a07", "a1c"].
"""

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.string_array import StringArray
from arrow.schema import (
    SchemaBuilder,
    Field,
    RecordBatch,
    RecordBatchBuilder,
)
from plan_expr.expr import Expr, STRFN_LENGTH, STRFN_LOWER
from batch_eval.eval_predicate import _eval_predicate
from batch_eval.eval_column import _eval_column_expr

comptime _N = 6


def _s_batch() raises -> RecordBatch:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("s"), ArrowType.STRING, True))
    var vals = List[String]()
    vals.append(String("Abc"))
    vals.append(String("aBC"))
    vals.append(String(""))
    vals.append(String("x\u00a012"))
    vals.append(String("\u00a07"))
    vals.append(String("a1c"))
    var valid = List[Bool]()
    for i in range(_N):
        valid.append(i != 2)
    var rb = RecordBatchBuilder()
    rb.add_column(
        Column.from_string(StringArray.from_strings_with_validity(vals, valid))
    )
    return rb.build(sb.build())


def _s() -> Expr:
    return Expr.col_ref(String("s"))


def _lower_s() -> Expr:
    return Expr.string_fn(STRFN_LOWER, _s())


def _no_nbsp() -> Expr:
    """`regexp_replace(s, '\u00a0', '', 'g')`."""
    return Expr.regexp_replace(_s(), String("\u00a0"), String(""), String("g"))


def _projected_bits(e: Expr) raises -> List[Bool]:
    """The projection's values, with row 2 (the NULL operand) held NULL."""
    var col = _eval_column_expr(e, _s_batch())
    assert_true(col.arrow_type == ArrowType.BOOL, "a BOOL column")
    var ba = col.as_boolean()
    var out = List[Bool]()
    for i in range(_N):
        assert_equal(ba.is_null(i), i == 2, "row " + String(i) + " null")
        out.append(ba.get(i) if i != 2 else False)
    return out^


def _predicate_bits(e: Expr) raises -> List[Bool]:
    var m = _eval_predicate(e, _s_batch())
    var out = List[Bool]()
    for i in range(_N):
        out.append(m.get(i))
    return out^


def _assert_bits(got: List[Bool], want: List[Bool], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def test_projection_full_match_over_lower_s() raises:
    """`SELECT regexp_full_match(lower(s), 'a.c')` -> [T, T, NULL, F, F, T]."""
    var e = Expr.regexp_full_match(_lower_s(), String("a.c"))
    var want: List[Bool] = [True, True, False, False, False, True]
    _assert_bits(_projected_bits(e), want, String("full_match(lower(s))"))


def test_predicate_full_match_over_lower_s() raises:
    """`WHERE regexp_full_match(lower(s), 'a.c')` selects rows 0, 1, 5."""
    var e = Expr.regexp_full_match(_lower_s(), String("a.c"))
    var want: List[Bool] = [True, True, False, False, False, True]
    _assert_bits(_predicate_bits(e), want, String("WHERE full_match(lower(s))"))


def test_full_match_over_a_regexp_replace_in_both_contexts() raises:
    """With the no-break spaces removed, row 4 (`7`) alone is all digits;
    row 3 keeps its `x`."""
    var e = Expr.regexp_full_match(_no_nbsp(), String("[0-9]+"))
    var want: List[Bool] = [False, False, False, False, True, False]
    _assert_bits(_projected_bits(e), want, String("full_match(replace(s))"))
    _assert_bits(_predicate_bits(e), want, String("WHERE full_match(replace(s))"))


def test_regexp_like_over_lower_s_in_a_predicate() raises:
    """`WHERE regexp_like(lower(s), '^ab')` selects rows 0 and 1."""
    var e = Expr.regexp_like(_lower_s(), String("^ab"))
    var want: List[Bool] = [True, True, False, False, False, False]
    _assert_bits(_predicate_bits(e), want, String("WHERE regexp_like(lower(s))"))


def test_regexp_replace_over_lower_s() raises:
    """`SELECT regexp_replace(lower(s), 'b', 'B')` -> aBc, aBc, NULL, ..."""
    var e = Expr.regexp_replace(_lower_s(), String("b"), String("B"))
    var col = _eval_column_expr(e, _s_batch())
    var sa = col.as_string()
    assert_equal(sa.get(0), String("aBc"))
    assert_equal(sa.get(1), String("aBc"))
    assert_true(sa.is_null(2), "row 2 null")
    assert_equal(sa.get(5), String("a1c"))


def test_a_computed_operand_that_is_not_a_string_raises_in_both_contexts() raises:
    """`regexp_full_match(length(s), ...)`: the operand is an INT64 column."""
    var e = Expr.regexp_full_match(Expr.string_fn(STRFN_LENGTH, _s()), String("3"))
    var projected = String("")
    try:
        _ = _eval_column_expr(e, _s_batch())
    except err:
        projected = String(err)
    assert_true(
        projected.startswith("PipelineCompiler: regexp_* require a STRING or DICTIONARY column, got "),
        projected,
    )
    var predicate = String("")
    try:
        _ = _eval_predicate(e, _s_batch())
    except err:
        predicate = String(err)
    assert_true(
        predicate.startswith(
            "PipelineCompiler: regexp_like / regexp_full_match require a STRING or DICTIONARY column, got "
        ),
        predicate,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

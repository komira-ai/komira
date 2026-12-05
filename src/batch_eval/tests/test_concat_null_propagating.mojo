# =============================================================================
# test_concat_null_propagating — the expression `concat_null_propagating`
# builds for SQL `a || b`, EXECUTED through `_eval_column_expr`.
# =============================================================================
#
# `||` yields NULL when either operand is NULL; `concat()` skips NULLs and
# never yields one. The helper builds a CASE over IS NULL tests whose ELSE is
# `concat`, so the rows that matter are the ones with a NULL on each side, the
# empty string (a value, never a NULL) and both-NULL.
#
#   row  a      b
#   0    "a"    "b"
#   1    ""     "x"     '' || 'x' is 'x', NOT NULL
#   2    NULL   "x"
#   3    "a"    NULL
#   4    NULL   NULL
#   5    ""     ""      '' || '' is '', NOT NULL
#
# The declared type of the CASE (`walk_expr_field`) is checked beside the
# produced column's type, since a batch whose data is right and whose schema
# says `null` cannot be exported.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from byte_buffer.heap_region import HeapRegion
from arrow.string_array import StringArray
from arrow.schema import (
    SchemaBuilder,
    Field,
    RecordBatch,
    RecordBatchBuilder,
)
from column_kernels.compiler_helpers import field_for_expr
from plan_expr.scalar_value import ScalarValue
from plan_expr.scalar_desugar import concat_null_propagating
from plan_expr.expr import Expr
from batch_eval.eval_column import _eval_column_expr


comptime N_ROWS: Int = 6


def _strings(
    vals: List[String], valid: List[Bool]
) raises -> Column[HeapRegion]:
    return Column.from_string(
        StringArray.from_strings_with_validity(vals, valid)
    )


def _batch() raises -> RecordBatch:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("a"), ArrowType.STRING, True))
    sb.add_field(Field(String("b"), ArrowType.STRING, True))
    var av: List[String] = [
        String("a"), String(""), String(""), String("a"), String(""), String("")
    ]
    var a_ok: List[Bool] = [True, True, False, True, False, True]
    var bv: List[String] = [
        String("b"), String("x"), String("x"), String(""), String(""), String("")
    ]
    var b_ok: List[Bool] = [True, True, True, False, False, True]
    var rb = RecordBatchBuilder()
    rb.add_column(_strings(av, a_ok))
    rb.add_column(_strings(bv, b_ok))
    return rb.build(sb.build())


def _a() -> Expr:
    return Expr.col_ref(String("a"))


def _b() -> Expr:
    return Expr.col_ref(String("b"))


def _lit(s: String) -> Expr:
    return Expr.literal(ScalarValue.from_string(s))


def _check(
    label: String, e: Expr, expect: List[String], valid: List[Bool]
) raises:
    """Every row's value and validity, and the declared type equal to the
    produced column's type (STRING)."""
    var batch = _batch()
    var fld = field_for_expr(e, batch.schema)
    assert_true(
        fld.arrow_type == ArrowType.STRING,
        label + ": declared type must be STRING",
    )
    var col = _eval_column_expr(e, batch)
    assert_true(col.arrow_type == fld.arrow_type, label + ": column type")
    var sa = col.as_string()
    for i in range(N_ROWS):
        if not valid[i]:
            assert_true(sa.is_null(i), label + ": row " + String(i) + " NULL")
        else:
            assert_true(
                not sa.is_null(i), label + ": row " + String(i) + " valid"
            )
            assert_equal(sa.get(i), expect[i], label + " @row " + String(i))


def test_column_concat_column_is_null_when_either_side_is() raises:
    var e = concat_null_propagating(_a(), _b())
    var expect: List[String] = [
        String("ab"), String("x"), String(""), String(""), String(""), String("")
    ]
    var valid: List[Bool] = [True, True, False, False, False, True]
    _check(String("a||b"), e, expect, valid)


def test_chain_with_a_separator_literal() raises:
    var e = concat_null_propagating(
        concat_null_propagating(_a(), _lit(String(" "))), _b()
    )
    var expect: List[String] = [
        String("a b"), String(" x"), String(""), String(""), String(""),
        String(" "),
    ]
    var valid: List[Bool] = [True, True, False, False, False, True]
    _check(String("a||' '||b"), e, expect, valid)


def test_column_and_literal_is_null_with_the_column() raises:
    var e = concat_null_propagating(_a(), _lit(String("!")))
    var expect: List[String] = [
        String("a!"), String("!"), String(""), String("a!"), String(""),
        String("!"),
    ]
    var valid: List[Bool] = [True, True, False, True, False, True]
    _check(String("a||'!'"), e, expect, valid)


def test_two_string_literals_are_never_null() raises:
    var e = concat_null_propagating(_lit(String("x")), _lit(String("y")))
    var expect: List[String] = [String("xy") for _ in range(N_ROWS)]
    var valid: List[Bool] = [True for _ in range(N_ROWS)]
    _check(String("'x'||'y'"), e, expect, valid)


def test_null_string_literal_operand_gives_all_null() raises:
    var nul = ScalarValue.null_string()
    var expect: List[String] = [String("") for _ in range(N_ROWS)]
    var valid: List[Bool] = [False for _ in range(N_ROWS)]
    _check(
        String("a||NULL"),
        concat_null_propagating(_a(), Expr.literal(nul.copy())),
        expect,
        valid,
    )
    _check(
        String("NULL||b"),
        concat_null_propagating(Expr.literal(nul.copy()), _b()),
        expect,
        valid,
    )


def test_concat_function_still_skips_nulls() raises:
    """`concat(a, b)` is unchanged: a NULL argument is skipped, never NULL."""
    var args = List[Expr]()
    args.append(_a())
    args.append(_b())
    var expect: List[String] = [
        String("ab"), String("x"), String("x"), String("a"), String(""),
        String(""),
    ]
    var valid: List[Bool] = [True for _ in range(N_ROWS)]
    _check(String("concat(a,b)"), Expr.concat(args^), expect, valid)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

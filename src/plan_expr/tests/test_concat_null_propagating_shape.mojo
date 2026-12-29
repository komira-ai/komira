# =============================================================================
# test_concat_null_propagating_shape.mojo: the tree `concat_null_propagating`
# builds for `lhs || rhs`:
#
#   CASE WHEN <x IS NULL OR ...> THEN NULL(string) ELSE concat(<operands>) END
#
# with one IS NULL test per operand that is not a non-null string literal, and
# a chain `a || ' ' || b` flattened into one CASE.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from plan_expr.scalar_value import ScalarValue
from plan_expr.scalar_desugar import concat_null_propagating
from plan_expr.expr import (
    Expr,
    EXPR_WHEN,
    EXPR_LITERAL,
    EXPR_COL_REF,
    EXPR_UNARY_OP,
    EXPR_BINARY_OP,
    EXPR_STRING_FN_N,
    BIN_OR,
    UN_IS_NULL,
    STRFNN_CONCAT,
)


def _c(name: String) -> Expr:
    return Expr.col_ref(name)


def _s(v: String) -> Expr:
    return Expr.literal(ScalarValue.from_string(v))


def _is_null_of(e: Expr, name: String) -> Bool:
    return (
        e.tag == EXPR_UNARY_OP
        and e.unary_op() == UN_IS_NULL
        and e.unary_child_ref().tag == EXPR_COL_REF
        and String(e.unary_child_ref()) == String(_c(name))
    )


def _check_case_shape(e: Expr, n_args: Int) raises:
    """One CASE, one WHEN, THEN the string NULL, ELSE a concat of n_args."""
    assert_equal(e.tag, EXPR_WHEN)
    assert_equal(e.when_num_cases(), 1)
    var then = e.when_case_result_ref(0).copy()
    assert_equal(then.tag, EXPR_LITERAL)
    assert_true(then.literal_value().is_null_string())
    assert_equal(e.when_default_ref().tag, EXPR_STRING_FN_N)
    assert_equal(e.when_default_ref().string_fn_n_op(), STRFNN_CONCAT)
    assert_equal(e.when_default_ref().string_fn_n_num_args(), n_args)


def test_two_columns() raises:
    """`a || b`: WHEN a IS NULL OR b IS NULL THEN NULL ELSE concat(a, b)."""
    var e = concat_null_propagating(_c("a"), _c("b"))
    _check_case_shape(e, 2)
    var cond = e.when_case_condition_ref(0).copy()
    assert_equal(cond.tag, EXPR_BINARY_OP)
    assert_equal(cond.binary_op(), BIN_OR)
    assert_true(_is_null_of(cond.binary_left_ref(), "a"))
    assert_true(_is_null_of(cond.binary_right_ref(), "b"))
    var args = e.when_default_ref().copy()
    assert_equal(String(args.string_fn_n_arg_ref(0)), String(_c("a")))
    assert_equal(String(args.string_fn_n_arg_ref(1)), String(_c("b")))


def test_column_and_string_literal_has_one_test() raises:
    """`a || ' '`: only the column is tested; the literal is never NULL."""
    var e = concat_null_propagating(_c("a"), _s(" "))
    _check_case_shape(e, 2)
    assert_true(_is_null_of(e.when_case_condition_ref(0), "a"))
    assert_equal(String(e.when_default_ref().string_fn_n_arg_ref(1)), String(_s(" ")))


def test_literal_on_the_left_keeps_order() raises:
    """`'x' || a`: args stay left to right, the test is on `a` alone."""
    var e = concat_null_propagating(_s("x"), _c("a"))
    _check_case_shape(e, 2)
    assert_true(_is_null_of(e.when_case_condition_ref(0), "a"))
    assert_equal(String(e.when_default_ref().string_fn_n_arg_ref(0)), String(_s("x")))
    assert_equal(String(e.when_default_ref().string_fn_n_arg_ref(1)), String(_c("a")))


def test_two_string_literals_give_bare_concat() raises:
    """`'a' || 'b'` cannot be NULL: a concat with no CASE."""
    var e = concat_null_propagating(_s("a"), _s("b"))
    assert_equal(e.tag, EXPR_STRING_FN_N)
    assert_equal(e.string_fn_n_op(), STRFNN_CONCAT)
    assert_equal(e.string_fn_n_num_args(), 2)


def test_empty_string_literal_is_not_null() raises:
    """`'' || a`: the empty string needs no test; `a` does."""
    var e = concat_null_propagating(_s(""), _c("a"))
    _check_case_shape(e, 2)
    assert_true(_is_null_of(e.when_case_condition_ref(0), "a"))


def test_chain_flattens_to_one_case() raises:
    """`a || ' ' || b` is ONE CASE over a, ' ', b with two tests."""
    var inner = concat_null_propagating(_c("a"), _s(" "))
    var e = concat_null_propagating(inner^, _c("b"))
    _check_case_shape(e, 3)
    var cond = e.when_case_condition_ref(0).copy()
    assert_equal(cond.binary_op(), BIN_OR)
    assert_true(_is_null_of(cond.binary_left_ref(), "a"))
    assert_true(_is_null_of(cond.binary_right_ref(), "b"))
    var args = e.when_default_ref().copy()
    assert_equal(String(args.string_fn_n_arg_ref(0)), String(_c("a")))
    assert_equal(String(args.string_fn_n_arg_ref(1)), String(_s(" ")))
    assert_equal(String(args.string_fn_n_arg_ref(2)), String(_c("b")))


def test_right_nested_chain_flattens() raises:
    """`a || (' ' || b)` flattens too, args in left-to-right order."""
    var inner = concat_null_propagating(_s(" "), _c("b"))
    var e = concat_null_propagating(_c("a"), inner^)
    _check_case_shape(e, 3)
    var args = e.when_default_ref().copy()
    assert_equal(String(args.string_fn_n_arg_ref(0)), String(_c("a")))
    assert_equal(String(args.string_fn_n_arg_ref(1)), String(_s(" ")))
    assert_equal(String(args.string_fn_n_arg_ref(2)), String(_c("b")))


def test_null_literal_operand_gets_a_test() raises:
    """A NULL literal operand is tested like a column, since it is NULL."""
    var e = concat_null_propagating(
        _c("a"), Expr.literal(ScalarValue.null_string())
    )
    _check_case_shape(e, 2)
    var cond = e.when_case_condition_ref(0).copy()
    assert_equal(cond.tag, EXPR_BINARY_OP)
    assert_equal(cond.binary_op(), BIN_OR)
    assert_equal(cond.binary_right_ref().tag, EXPR_UNARY_OP)
    assert_equal(cond.binary_right_ref().unary_op(), UN_IS_NULL)
    assert_equal(cond.binary_right_ref().unary_child_ref().tag, EXPR_LITERAL)


def test_explicit_concat_operand_is_not_flattened() raises:
    """A user `concat(a, b)` operand (no CASE) is one argument, with a test."""
    var args = List[Expr]()
    args.append(_c("a"))
    args.append(_c("b"))
    var e = concat_null_propagating(Expr.concat(args^), _c("c"))
    _check_case_shape(e, 2)
    assert_equal(e.when_default_ref().string_fn_n_arg_ref(0).tag, EXPR_STRING_FN_N)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

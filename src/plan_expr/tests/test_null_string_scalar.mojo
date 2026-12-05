# =============================================================================
# test_null_string_scalar.mojo: the string-typed NULL scalar. It is a NULL
# (`is_null()` True) whose logical type is string, kept apart from every
# DType-typed NULL, the untyped NULL and the string `''`.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Schema, SchemaBuilder, Field
from arrow.dtype_sentinel import DTYPE_NONE
from plan_expr.scalar_value import (
    ScalarValue,
    SCALAR_KIND_DTYPE,
    SCALAR_KIND_STRING,
)
from plan_expr.expr import Expr
from plan_expr.expr_walk import walk_expr_field, ExecColRefFields


def test_null_string_predicates() raises:
    """A string-typed NULL is a NULL, names no DType and is not a string."""
    var n = ScalarValue.null_string()
    assert_true(n.is_null())
    assert_true(n.is_null_string())
    assert_false(n.is_string())
    assert_true(n.null_type() == DTYPE_NONE)
    assert_equal(n.null_kind, SCALAR_KIND_STRING)


def test_other_nulls_are_not_null_string() raises:
    """The untyped NULL, a DType-typed NULL and the string `''` are not a
    string-typed NULL."""
    assert_false(ScalarValue().is_null_string())
    assert_false(ScalarValue.null(DType.int64).is_null_string())
    assert_false(ScalarValue.from_string("").is_null_string())
    assert_false(ScalarValue.from_int(0).is_null_string())
    assert_equal(ScalarValue().null_kind, SCALAR_KIND_DTYPE)
    assert_equal(ScalarValue.null(DType.int64).null_kind, SCALAR_KIND_DTYPE)


def test_null_string_equality() raises:
    """Two string-typed NULLs are equal; one differs from the untyped NULL,
    from a DType-typed NULL and from `''`."""
    assert_true(ScalarValue.null_string() == ScalarValue.null_string())
    assert_false(ScalarValue.null_string() == ScalarValue())
    assert_false(ScalarValue() == ScalarValue.null_string())
    assert_false(ScalarValue.null_string() == ScalarValue.null(DType.int64))
    assert_false(ScalarValue.null(DType.int64) == ScalarValue.null_string())
    assert_false(ScalarValue.null_string() == ScalarValue.from_string(""))
    assert_true(ScalarValue.null(DType.int64) == ScalarValue.null(DType.int64))
    assert_true(ScalarValue() == ScalarValue.null(DTYPE_NONE))


def test_null_string_render() raises:
    """The render names the string type and differs from every other NULL's."""
    assert_equal(String(ScalarValue.null_string()), "ScalarValue(null, utf8)")
    assert_equal(String(ScalarValue()), "ScalarValue(null)")
    assert_true(
        String(ScalarValue.null_string()) != String(ScalarValue.null(DType.int64))
    )
    assert_equal(String(ScalarValue.from_string("")), "ScalarValue(utf8, \"\")")


def test_null_string_copy_keeps_type() raises:
    """`copy()` carries the string type of the NULL."""
    var c = ScalarValue.null_string().copy()
    assert_true(c.is_null_string())
    assert_true(c == ScalarValue.null_string())
    var u = ScalarValue().copy()
    assert_false(u.is_null_string())


def test_null_string_literal_field_is_string() raises:
    """`walk_expr_field` types a string-typed NULL literal as a non-null
    STRING field named `literal`, as it types every literal."""
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, False))
    var schema = sb.build()
    var missing = String("")
    var f = walk_expr_field[ExecColRefFields](
        Expr.literal(ScalarValue.null_string()), schema, missing
    )
    assert_equal(f.name, "literal")
    assert_true(f.arrow_type == ArrowType.STRING)
    assert_false(f.nullable)
    var u = walk_expr_field[ExecColRefFields](
        Expr.literal(ScalarValue()), schema, missing
    )
    assert_true(u.arrow_type == ArrowType.NULL)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_broadcast_null_string.mojo: `broadcast_scalar` of a string-typed NULL
# builds a STRING column of every-row NULL, not the INT64 null column an
# untyped NULL gets.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from column_kernels.compiler_helpers import broadcast_scalar
from plan_expr.scalar_value import ScalarValue


def test_string_null_broadcasts_to_a_null_string_column() raises:
    var col = broadcast_scalar(ScalarValue.null_string(), 5)
    assert_true(col.arrow_type == ArrowType.STRING)
    assert_equal(col.length(), 5)
    var sa = col.as_string()
    for i in range(5):
        assert_true(sa.is_null(i), "row " + String(i))
        assert_equal(sa.get(i), "")


def test_zero_rows_is_an_empty_string_column() raises:
    var col = broadcast_scalar(ScalarValue.null_string(), 0)
    assert_true(col.arrow_type == ArrowType.STRING)
    assert_equal(col.length(), 0)


def test_untyped_null_still_broadcasts_to_int64() raises:
    var col = broadcast_scalar(ScalarValue(), 3)
    assert_true(col.arrow_type == ArrowType.INT64)
    assert_false(col.arrow_type == ArrowType.STRING)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# Behaviour held: CompressionModel is a three-valued discriminator with value
# equality and inequality, and SerdeFormat markers expose it as a comptime
# constant.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.formats import Jsonl
from arrow.serde_format import CompressionModel


def test_named_values_have_fixed_numbers() raises:
    assert_equal(CompressionModel.InternalRequired.value, Int8(0))
    assert_equal(CompressionModel.ExternalOnly.value, Int8(1))
    assert_equal(CompressionModel.InternalOptional.value, Int8(2))


def test_constructor_stores_value() raises:
    var m = CompressionModel(Int8(2))
    assert_equal(m.value, Int8(2))


def test_equality_same_value() raises:
    assert_true(CompressionModel(Int8(1)) == CompressionModel.ExternalOnly)
    assert_false(CompressionModel(Int8(1)) != CompressionModel.ExternalOnly)


def test_equality_different_values() raises:
    assert_false(
        CompressionModel.InternalRequired == CompressionModel.ExternalOnly
    )
    assert_true(
        CompressionModel.InternalRequired != CompressionModel.InternalOptional
    )
    assert_true(
        CompressionModel.ExternalOnly != CompressionModel.InternalOptional
    )


def test_jsonl_marker_is_external_only() raises:
    assert_true(Jsonl.COMPRESSION_MODEL == CompressionModel.ExternalOnly)
    assert_false(Jsonl.COMPRESSION_MODEL == CompressionModel.InternalRequired)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

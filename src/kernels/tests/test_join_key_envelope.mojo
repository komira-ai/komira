# =============================================================================
# Tests for the join key pairing rule on timestamp zones and decimal
# parameters: two zoned timestamp keys compare as instants whatever the zone
# names, naive and zoned never pair, and the other parameters stay compared.
# =============================================================================

from std.testing import TestSuite, assert_true, assert_false

from arrow.arrow_types import ArrowType
from kernels.join_key_envelope import (
    JoinKeyType,
    join_key_params_equal,
    join_key_pair_compatible,
)


def _ts(t: ArrowType, tz: String) -> JoinKeyType:
    return JoinKeyType(t, tz, 0, 0)


def test_zoned_timestamp_keys_with_different_zones_are_params_equal() raises:
    var a = _ts(ArrowType.TIMESTAMP_US, "UTC")
    var b = _ts(ArrowType.TIMESTAMP_US, "America/New_York")
    assert_true(join_key_params_equal(a, b))
    assert_true(join_key_params_equal(b, a))
    assert_true(join_key_pair_compatible(a, b))
    assert_true(join_key_pair_compatible(b, a))


def test_zoned_timestamp_keys_with_the_same_zone_pair() raises:
    var a = _ts(ArrowType.TIMESTAMP_US, "UTC")
    var b = _ts(ArrowType.TIMESTAMP_US, "UTC")
    assert_true(join_key_params_equal(a, b))
    assert_true(join_key_pair_compatible(a, b))


def test_naive_timestamp_key_does_not_pair_with_a_zoned_key() raises:
    var naive = _ts(ArrowType.TIMESTAMP_US, "")
    var zoned = _ts(ArrowType.TIMESTAMP_US, "UTC")
    assert_false(join_key_params_equal(naive, zoned))
    assert_false(join_key_pair_compatible(naive, zoned))
    assert_false(join_key_pair_compatible(zoned, naive))


def test_naive_timestamp_keys_pair() raises:
    var a = _ts(ArrowType.TIMESTAMP_US, "")
    var b = _ts(ArrowType.TIMESTAMP_US, "")
    assert_true(join_key_pair_compatible(a, b))


def test_zoned_millisecond_timestamp_keys_pair_across_zones() raises:
    var a = _ts(ArrowType.TIMESTAMP_MS, "UTC")
    var b = _ts(ArrowType.TIMESTAMP_MS, "Europe/Paris")
    assert_true(join_key_params_equal(a, b))
    assert_true(join_key_pair_compatible(a, b))
    var naive = _ts(ArrowType.TIMESTAMP_MS, "")
    assert_false(join_key_pair_compatible(naive, a))


def test_timestamp_units_do_not_pair_even_when_zones_agree() raises:
    var us = _ts(ArrowType.TIMESTAMP_US, "UTC")
    var ms = _ts(ArrowType.TIMESTAMP_MS, "UTC")
    assert_false(join_key_pair_compatible(us, ms))


def test_non_timestamp_type_with_differing_tz_strings_stays_unequal() raises:
    var a = _ts(ArrowType.INT64, "UTC")
    var b = _ts(ArrowType.INT64, "America/New_York")
    assert_false(join_key_params_equal(a, b))
    assert_false(join_key_pair_compatible(a, b))
    var c = _ts(ArrowType.INT64, "UTC")
    assert_true(join_key_params_equal(a, c))


def test_decimal_precision_and_scale_mismatch_still_refused() raises:
    var a = JoinKeyType(ArrowType.DECIMAL128, String(""), 12, 2)
    var same = JoinKeyType(ArrowType.DECIMAL128, String(""), 12, 2)
    var other_scale = JoinKeyType(ArrowType.DECIMAL128, String(""), 12, 4)
    var other_precision = JoinKeyType(ArrowType.DECIMAL128, String(""), 18, 2)
    assert_true(join_key_pair_compatible(a, same))
    assert_false(join_key_pair_compatible(a, other_scale))
    assert_false(join_key_pair_compatible(a, other_precision))


def test_zoned_timestamps_with_differing_scale_params_stay_unequal() raises:
    var a = JoinKeyType(ArrowType.TIMESTAMP_US, String("UTC"), 0, 0)
    var b = JoinKeyType(ArrowType.TIMESTAMP_US, String("Asia/Tokyo"), 0, 1)
    assert_false(join_key_params_equal(a, b))
    var c = JoinKeyType(ArrowType.TIMESTAMP_US, String("Asia/Tokyo"), 1, 0)
    assert_false(join_key_params_equal(a, c))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

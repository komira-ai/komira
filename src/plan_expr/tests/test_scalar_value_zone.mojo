# =============================================================================
# test_scalar_value_zone.mojo: the zone tag of a timestamp `ScalarValue`.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from plan_expr.scalar_value import ScalarValue


def test_naive_timestamp_has_an_empty_zone() raises:
    var sv = ScalarValue.timestamp_micros(5)
    assert_equal(sv.ts_tz, "")
    assert_equal(String(sv), "ScalarValue(timestamp[us], 5)")


def test_zoned_timestamp_keeps_its_ticks_and_zone() raises:
    var sv = ScalarValue.timestamp_micros_tz(7, "UTC")
    assert_true(sv.is_timestamp())
    assert_equal(Int(sv.ts_micros), 7)
    assert_equal(sv.ts_tz, "UTC")
    assert_equal(String(sv), 'ScalarValue(timestamp[us, tz="UTC"], 7)')


def test_zoned_factory_with_an_empty_zone_is_naive() raises:
    var sv = ScalarValue.timestamp_micros_tz(7, "")
    assert_true(sv == ScalarValue.timestamp_micros(7))
    assert_equal(String(sv), "ScalarValue(timestamp[us], 7)")


def test_copy_keeps_the_zone() raises:
    var sv = ScalarValue.timestamp_micros_tz(9, "Europe/Paris")
    var c = sv.copy()
    assert_equal(c.ts_tz, "Europe/Paris")
    assert_equal(Int(c.ts_micros), 9)
    assert_true(c == sv)


def test_equality_distinguishes_zones_at_equal_ticks() raises:
    var naive = ScalarValue.timestamp_micros(1)
    var utc = ScalarValue.timestamp_micros_tz(1, "UTC")
    var paris = ScalarValue.timestamp_micros_tz(1, "Europe/Paris")
    assert_false(naive == utc)
    assert_false(utc == paris)
    assert_false(naive == paris)
    assert_true(naive != utc)
    assert_true(utc == ScalarValue.timestamp_micros_tz(1, "UTC"))
    assert_false(utc == ScalarValue.timestamp_micros_tz(2, "UTC"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_zone_convert_rules.mojo: the zone-free rules of `EXPR_ZONE_CONVERT`:
# the policy vocabularies, the shape of a node from its child's field, the
# result field, and the refusal of a zone that is not served.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Field
from plan_expr.zone_policy import (
    ZONE_FOLD_EARLIER,
    ZONE_FOLD_ERROR,
    ZONE_FOLD_LATER,
    ZONE_FOLD_NULL,
    ZONE_GAP_BEFORE_TRANSITION,
    ZONE_GAP_ERROR,
    ZONE_GAP_NULL,
    ZONE_GAP_OFFSET_BEFORE,
    ZONE_GAP_TRANSITION,
    ZONE_SHAPE_LOCALIZE,
    ZONE_SHAPE_RETAG,
    ZONE_SHAPE_TO_LOCAL,
    zone_fold_policy_is_declared,
    zone_gap_policy_is_declared,
)
from plan_expr.zone_convert import (
    ZONE_UTC,
    check_zone_convert_served,
    zone_convert_result_field,
    zone_convert_shape,
)


def _ts(unit: ArrowType, tz: String, nullable: Bool = False) raises -> Field:
    return Field.timestamp("t", unit, tz, nullable)


def _units() -> List[ArrowType]:
    var u = List[ArrowType]()
    u.append(ArrowType.TIMESTAMP_S)
    u.append(ArrowType.TIMESTAMP_MS)
    u.append(ArrowType.TIMESTAMP_US)
    u.append(ArrowType.TIMESTAMP_NS)
    return u^


def _shape_refused(
    child: Field,
    zone: String,
    result_tz: String,
    gap: UInt8,
    fold: UInt8,
    expected: String,
) raises:
    try:
        _ = zone_convert_shape(child, zone, result_tz, gap, fold)
    except e:
        assert_equal(String(e), expected)
        return
    assert_true(False, "expected the refusal: " + expected)


def _served_refused(zone: String, result_tz: String, expected: String) raises:
    try:
        check_zone_convert_served(zone, result_tz)
    except e:
        assert_equal(String(e), expected)
        return
    assert_true(False, "expected the refusal: " + expected)


def test_policy_values_are_the_declared_numbers() raises:
    assert_equal(Int(ZONE_GAP_ERROR), 0)
    assert_equal(Int(ZONE_GAP_NULL), 1)
    assert_equal(Int(ZONE_GAP_OFFSET_BEFORE), 2)
    assert_equal(Int(ZONE_GAP_TRANSITION), 3)
    assert_equal(Int(ZONE_GAP_BEFORE_TRANSITION), 4)
    assert_equal(Int(ZONE_FOLD_ERROR), 0)
    assert_equal(Int(ZONE_FOLD_NULL), 1)
    assert_equal(Int(ZONE_FOLD_EARLIER), 2)
    assert_equal(Int(ZONE_FOLD_LATER), 3)
    assert_equal(Int(ZONE_SHAPE_LOCALIZE), 0)
    assert_equal(Int(ZONE_SHAPE_TO_LOCAL), 1)
    assert_equal(Int(ZONE_SHAPE_RETAG), 2)
    assert_equal(ZONE_UTC, "UTC")


def test_gap_policy_is_declared_up_to_before_transition() raises:
    for g in range(5):
        assert_true(zone_gap_policy_is_declared(UInt8(g)))
    assert_false(zone_gap_policy_is_declared(5))
    assert_false(zone_gap_policy_is_declared(255))


def test_fold_policy_is_declared_up_to_later() raises:
    for f in range(4):
        assert_true(zone_fold_policy_is_declared(UInt8(f)))
    assert_false(zone_fold_policy_is_declared(4))
    assert_false(zone_fold_policy_is_declared(255))


def test_shape_localize_a_naive_child_in_every_unit() raises:
    for u in _units():
        var s = zone_convert_shape(
            _ts(u, ""), "UTC", "UTC", ZONE_GAP_NULL, ZONE_FOLD_LATER
        )
        assert_equal(Int(s), Int(ZONE_SHAPE_LOCALIZE))


def test_shape_to_local_a_zoned_child_in_every_unit() raises:
    for u in _units():
        var s = zone_convert_shape(
            _ts(u, "UTC"), "UTC", "", ZONE_GAP_ERROR, ZONE_FOLD_ERROR
        )
        assert_equal(Int(s), Int(ZONE_SHAPE_TO_LOCAL))


def test_shape_retag_a_zoned_child_in_every_unit() raises:
    for u in _units():
        var s = zone_convert_shape(
            _ts(u, "UTC"), "", "UTC", ZONE_GAP_ERROR, ZONE_FOLD_ERROR
        )
        assert_equal(Int(s), Int(ZONE_SHAPE_RETAG))


def test_shape_refuses_a_child_that_is_not_a_timestamp() raises:
    var expected = (
        "ZONE_CONVERT_BAD_SHAPE: the child of a zone conversion is a"
        " timestamp, got type_id="
        + String(Int(ArrowType.INT64.type_id))
    )
    _shape_refused(
        Field("a", ArrowType.INT64, False),
        "UTC", "UTC", ZONE_GAP_ERROR, ZONE_FOLD_ERROR, expected,
    )


def test_shape_refuses_an_undeclared_gap_policy() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, ""), "UTC", "UTC", 5, ZONE_FOLD_ERROR,
        "ZONE_CONVERT_BAD_SHAPE: gap policy 5 is not declared",
    )


def test_shape_refuses_an_undeclared_fold_policy() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, ""), "UTC", "UTC", ZONE_GAP_ERROR, 4,
        "ZONE_CONVERT_BAD_SHAPE: fold policy 4 is not declared",
    )


def test_shape_refuses_a_naive_child_with_an_empty_result_tz() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, ""), "UTC", "", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
        "ZONE_CONVERT_BAD_SHAPE: a naive child with an empty result_tz"
        " converts nothing",
    )


def test_shape_refuses_a_localize_with_an_empty_zone() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, ""), "", "UTC", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
        "ZONE_CONVERT_BAD_SHAPE: a localize reads its child in a zone, and"
        " zone is empty",
    )


def test_shape_refuses_a_zoned_child_with_both_zones_set() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, "UTC"), "UTC", "UTC", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
        "ZONE_CONVERT_BAD_SHAPE: a zoned child with both zone and result_tz"
        " set: a to-local leaves result_tz empty and a retag leaves zone"
        " empty",
    )


def test_shape_refuses_a_zoned_child_with_both_zones_empty() raises:
    _shape_refused(
        _ts(ArrowType.TIMESTAMP_US, "UTC"), "", "", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
        "ZONE_CONVERT_BAD_SHAPE: a zoned child with zone and result_tz both"
        " empty converts nothing",
    )


def test_shape_refuses_a_gap_policy_on_a_to_local_or_retag() raises:
    var expected = (
        "ZONE_CONVERT_BAD_SHAPE: a to-local or a retag reads no gap or fold"
        " policy, so both stay GAP_ERROR and FOLD_ERROR"
    )
    var z = _ts(ArrowType.TIMESTAMP_US, "UTC")
    _shape_refused(z, "UTC", "", ZONE_GAP_NULL, ZONE_FOLD_ERROR, expected)
    _shape_refused(z, "", "UTC", ZONE_GAP_NULL, ZONE_FOLD_ERROR, expected)


def test_shape_refuses_a_fold_policy_on_a_to_local_or_retag() raises:
    var expected = (
        "ZONE_CONVERT_BAD_SHAPE: a to-local or a retag reads no gap or fold"
        " policy, so both stay GAP_ERROR and FOLD_ERROR"
    )
    var z = _ts(ArrowType.TIMESTAMP_US, "UTC")
    _shape_refused(z, "UTC", "", ZONE_GAP_ERROR, ZONE_FOLD_LATER, expected)
    _shape_refused(z, "", "UTC", ZONE_GAP_ERROR, ZONE_FOLD_LATER, expected)


def test_result_field_keeps_the_unit_and_sets_the_tag() raises:
    for u in _units():
        var f = zone_convert_result_field(
            _ts(u, ""), "UTC", ZONE_GAP_ERROR, ZONE_FOLD_ERROR
        )
        assert_equal(f.name, "zone_convert")
        assert_true(f.arrow_type == u)
        assert_equal(f.timezone(), "UTC")
        assert_false(f.nullable)


def test_result_field_to_local_clears_the_tag() raises:
    var f = zone_convert_result_field(
        _ts(ArrowType.TIMESTAMP_NS, "UTC", True), "", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
    )
    assert_true(f.arrow_type == ArrowType.TIMESTAMP_NS)
    assert_equal(f.timezone(), "")
    assert_true(f.nullable)


def test_result_field_null_policies_force_nullable() raises:
    var naive = _ts(ArrowType.TIMESTAMP_US, "")
    assert_true(
        zone_convert_result_field(naive, "UTC", ZONE_GAP_NULL, ZONE_FOLD_ERROR).nullable
    )
    assert_true(
        zone_convert_result_field(naive, "UTC", ZONE_GAP_ERROR, ZONE_FOLD_NULL).nullable
    )
    assert_false(
        zone_convert_result_field(naive, "UTC", ZONE_GAP_TRANSITION, ZONE_FOLD_EARLIER).nullable
    )


def test_result_field_of_a_non_timestamp_child_is_a_nullable_null() raises:
    var f = zone_convert_result_field(
        Field("a", ArrowType.INT64, False), "UTC", ZONE_GAP_ERROR,
        ZONE_FOLD_ERROR,
    )
    assert_equal(f.name, "zone_convert")
    assert_true(f.arrow_type == ArrowType.NULL)
    assert_true(f.nullable)


def test_served_accepts_utc_and_the_empty_name() raises:
    check_zone_convert_served("UTC", "UTC")
    check_zone_convert_served("", "")
    check_zone_convert_served("UTC", "")
    check_zone_convert_served("", "UTC")


def test_served_refuses_another_zone_as_the_zone() raises:
    _served_refused(
        "America/New_York", "UTC",
        'ZONE_CONVERT_NOT_SERVED: time zone "America/New_York" is not served'
        ' yet: only "UTC" is',
    )


def test_served_refuses_another_zone_as_the_result_tz() raises:
    _served_refused(
        "UTC", "America/New_York",
        'ZONE_CONVERT_NOT_SERVED: time zone "America/New_York" is not served'
        ' yet: only "UTC" is',
    )


def test_served_names_are_case_sensitive() raises:
    _served_refused(
        "utc", "",
        'ZONE_CONVERT_NOT_SERVED: time zone "utc" is not served yet: only'
        ' "UTC" is',
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

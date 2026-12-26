# =============================================================================
# IntervalMonthDayNanoArray behaviour: 16-byte (Int32 months, Int32 days,
# Int64 nanos) triples with independent signed fields, bounds-checked access,
# and null tracking over a validity bitmap.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false, assert_raises

from arrow.interval_mdn_array import (
    IntervalMonthDayNanoArray,
    INTERVAL_MDN_BYTE_WIDTH,
    INTERVAL_MDN_DAYS_OFFSET,
    INTERVAL_MDN_MONTHS_OFFSET,
    INTERVAL_MDN_NANOS_OFFSET,
)
from arrow.bitmap import Bitmap
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer


def test_layout_constants() raises:
    assert_equal(INTERVAL_MDN_BYTE_WIDTH, 16)
    assert_equal(INTERVAL_MDN_MONTHS_OFFSET, 0)
    assert_equal(INTERVAL_MDN_DAYS_OFFSET, 4)
    assert_equal(INTERVAL_MDN_NANOS_OFFSET, 8)


def test_allocate_is_zeroed() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    assert_equal(len(arr), 2)
    assert_equal(arr.null_count, 0)
    assert_false(arr.validity.__bool__())
    for i in range(2):
        assert_equal(arr.get_months(i), 0)
        assert_equal(arr.get_days(i), 0)
        assert_equal(arr.get_nanos(i), 0)
        assert_false(arr.is_null(i))


def test_empty_array_refuses_access() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion]()
    assert_equal(len(arr), 0)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_months: index 0 out of range [0, 0)"):
        _ = arr.get_months(0)


def test_set_triple_then_read_components_independently() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    arr.set_triple(0, 14, -3, 86_400_000_000_001)
    arr.set_triple(1, -1, 2, -5)
    assert_equal(arr.get_months(0), 14)
    assert_equal(arr.get_days(0), -3)
    assert_equal(arr.get_nanos(0), 86_400_000_000_001)
    assert_equal(arr.get_months(1), -1)
    assert_equal(arr.get_days(1), 2)
    assert_equal(arr.get_nanos(1), -5)


def test_get_triple_returns_all_three_fields() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    arr.set_triple(1, 5, 6, 7)
    var t = arr.get_triple(1)
    assert_equal(t[0], 5)
    assert_equal(t[1], 6)
    assert_equal(t[2], 7)
    var z = arr.get_triple(0)
    assert_equal(z[0], 0)
    assert_equal(z[1], 0)
    assert_equal(z[2], 0)


def test_field_extremes_do_not_bleed_into_neighbours() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(3)
    arr.set_triple(0, Int32.MAX, Int32.MIN, Int64.MIN)
    arr.set_triple(1, Int32.MIN, Int32.MAX, Int64.MAX)
    arr.set_triple(2, -1, -1, -1)
    var a = arr.get_triple(0)
    assert_equal(a[0], Int32.MAX)
    assert_equal(a[1], Int32.MIN)
    assert_equal(a[2], Int64.MIN)
    var b = arr.get_triple(1)
    assert_equal(b[0], Int32.MIN)
    assert_equal(b[1], Int32.MAX)
    assert_equal(b[2], Int64.MAX)
    var c = arr.get_triple(2)
    assert_equal(c[0], -1)
    assert_equal(c[1], -1)
    assert_equal(c[2], -1)


def test_from_triples_builds_array_in_order() raises:
    var triples = List[Tuple[Int32, Int32, Int64]]()
    triples.append((Int32(1), Int32(2), Int64(3)))
    triples.append((Int32(-4), Int32(-5), Int64(-6)))
    var arr = IntervalMonthDayNanoArray[HeapRegion].from_triples(triples)
    assert_equal(len(arr), 2)
    assert_equal(arr.get_months(0), 1)
    assert_equal(arr.get_days(0), 2)
    assert_equal(arr.get_nanos(0), 3)
    assert_equal(arr.get_months(1), -4)
    assert_equal(arr.get_days(1), -5)
    assert_equal(arr.get_nanos(1), -6)
    assert_equal(arr.null_count, 0)


def test_from_empty_triples_is_empty() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].from_triples(
        List[Tuple[Int32, Int32, Int64]]()
    )
    assert_equal(len(arr), 0)


def test_construct_from_owned_buffer_keeps_bytes_and_counts() raises:
    var buf = OwnedAlignedBuffer(INTERVAL_MDN_BYTE_WIDTH)
    buf.zero()
    buf.set_length(Int64(INTERVAL_MDN_BYTE_WIDTH))
    var arr = IntervalMonthDayNanoArray[HeapRegion](
        buf^, Optional[Bitmap[HeapRegion]](None), 1, 0
    )
    assert_equal(len(arr), 1)
    assert_equal(arr.null_count, 0)
    arr.set_triple(0, 9, 8, 7)
    var t = arr.get_triple(0)
    assert_equal(t[0], 9)
    assert_equal(t[1], 8)
    assert_equal(t[2], 7)


def test_nullable_allocation_starts_all_valid() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(3)
    assert_equal(len(arr), 3)
    assert_equal(arr.null_count, 0)
    assert_true(arr.validity.__bool__())
    for i in range(3):
        assert_false(arr.is_null(i))


def test_set_null_counts_each_null_once() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(3)
    arr.set_null(0)
    assert_true(arr.is_null(0))
    assert_equal(arr.null_count, 1)
    arr.set_null(0)
    assert_equal(arr.null_count, 1)
    arr.set_null(2)
    assert_equal(arr.null_count, 2)
    assert_false(arr.is_null(1))


def test_set_triple_revives_a_null_slot() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(2)
    arr.set_null(1)
    arr.set_triple(1, 1, 1, 1)
    assert_false(arr.is_null(1))
    assert_equal(arr.null_count, 0)
    # Writing over a valid slot leaves the count alone.
    arr.set_triple(0, 2, 2, 2)
    assert_equal(arr.null_count, 0)


def test_set_null_on_non_nullable_array_creates_validity() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    assert_false(arr.validity.__bool__())
    arr.set_null(1)
    assert_true(arr.validity.__bool__())
    assert_true(arr.is_null(1))
    assert_false(arr.is_null(0))
    assert_equal(arr.null_count, 1)


def test_out_of_range_indexes_are_refused_by_name() raises:
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_months: index 2 out of range [0, 2)"):
        _ = arr.get_months(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_months: index -1 out of range [0, 2)"):
        _ = arr.get_months(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_days: index 2 out of range [0, 2)"):
        _ = arr.get_days(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_days: index -1 out of range [0, 2)"):
        _ = arr.get_days(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_nanos: index 2 out of range [0, 2)"):
        _ = arr.get_nanos(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_nanos: index -1 out of range [0, 2)"):
        _ = arr.get_nanos(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_triple: index 2 out of range [0, 2)"):
        _ = arr.get_triple(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.get_triple: index -1 out of range [0, 2)"):
        _ = arr.get_triple(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_triple: index 2 out of range [0, 2)"):
        arr.set_triple(2, 0, 0, 0)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_triple: index -1 out of range [0, 2)"):
        arr.set_triple(-1, 0, 0, 0)
    with assert_raises(contains="IntervalMonthDayNanoArray.is_null: index 2 out of range [0, 2)"):
        _ = arr.is_null(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.is_null: index -1 out of range [0, 2)"):
        _ = arr.is_null(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_null: index 2 out of range [0, 2)"):
        arr.set_null(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_null: index -1 out of range [0, 2)"):
        arr.set_null(-1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

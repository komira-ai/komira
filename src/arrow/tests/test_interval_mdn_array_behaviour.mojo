# =============================================================================
# Behaviour tests for IntervalMonthDayNanoArray: packed (months, days, nanos)
# triples, per-component reads, bounds errors and nullability.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false, assert_raises

from arrow.interval_mdn_array import (
    IntervalMonthDayNanoArray,
    INTERVAL_MDN_BYTE_WIDTH,
    INTERVAL_MDN_MONTHS_OFFSET,
    INTERVAL_MDN_DAYS_OFFSET,
    INTERVAL_MDN_NANOS_OFFSET,
)
from arrow.bitmap import Bitmap
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer


def test_layout_constants() raises:
    """An element is 16 bytes: months at 0, days at 4, nanos at 8."""
    assert_equal(INTERVAL_MDN_BYTE_WIDTH, 16)
    assert_equal(INTERVAL_MDN_MONTHS_OFFSET, 0)
    assert_equal(INTERVAL_MDN_DAYS_OFFSET, 4)
    assert_equal(INTERVAL_MDN_NANOS_OFFSET, 8)


def test_allocate_zero_initialised() raises:
    """allocate gives a non-nullable array of zero triples."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(3)
    assert_equal(len(arr), 3)
    assert_equal(arr.null_count, 0)
    assert_false(Bool(arr.validity))
    for i in range(3):
        assert_equal(arr.get_months(i), Int32(0))
        assert_equal(arr.get_days(i), Int32(0))
        assert_equal(arr.get_nanos(i), Int64(0))


def test_allocate_empty_and_default() raises:
    """Zero-length allocation and the no-arg constructor give empty arrays."""
    var a = IntervalMonthDayNanoArray[HeapRegion].allocate(0)
    assert_equal(len(a), 0)
    var b = IntervalMonthDayNanoArray[HeapRegion]()
    assert_equal(len(b), 0)
    assert_equal(b.null_count, 0)
    with assert_raises(contains="out of range [0, 0)"):
        _ = b.get_months(0)


def test_allocate_nullable_all_valid() raises:
    """allocate_nullable has a bitmap with every slot valid."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(3)
    assert_true(Bool(arr.validity))
    assert_equal(arr.null_count, 0)
    for i in range(3):
        assert_false(arr.is_null(i))


def test_set_triple_and_component_reads() raises:
    """set_triple stores the three fields independently of each other."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    arr.set_triple(0, Int32(14), Int32(-3), Int64(86400000000001))
    arr.set_triple(1, Int32(-1), Int32(2), Int64(-5))
    assert_equal(arr.get_months(0), Int32(14))
    assert_equal(arr.get_days(0), Int32(-3))
    assert_equal(arr.get_nanos(0), Int64(86400000000001))
    assert_equal(arr.get_months(1), Int32(-1))
    assert_equal(arr.get_days(1), Int32(2))
    assert_equal(arr.get_nanos(1), Int64(-5))


def test_get_triple() raises:
    """get_triple returns (months, days, nanos) in that order."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
    arr.set_triple(1, Int32(7), Int32(8), Int64(9))
    var t = arr.get_triple(1)
    assert_equal(t[0], Int32(7))
    assert_equal(t[1], Int32(8))
    assert_equal(t[2], Int64(9))
    var z = arr.get_triple(0)
    assert_equal(z[0], Int32(0))
    assert_equal(z[1], Int32(0))
    assert_equal(z[2], Int64(0))


def test_extreme_component_values() raises:
    """Int32 and Int64 extremes round trip without bleeding into neighbours."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(1)
    arr.set_triple(0, Int32.MAX, Int32.MIN, Int64.MIN)
    var t = arr.get_triple(0)
    assert_equal(t[0], Int32.MAX)
    assert_equal(t[1], Int32.MIN)
    assert_equal(t[2], Int64.MIN)


def test_from_triples() raises:
    """from_triples builds a non-nullable array holding the triples in order."""
    var triples = List[Tuple[Int32, Int32, Int64]]()
    triples.append((Int32(1), Int32(2), Int64(3)))
    triples.append((Int32(-4), Int32(-5), Int64(-6)))
    var arr = IntervalMonthDayNanoArray[HeapRegion].from_triples(triples)
    assert_equal(len(arr), 2)
    assert_equal(arr.null_count, 0)
    var t0 = arr.get_triple(0)
    var t1 = arr.get_triple(1)
    assert_equal(t0[0], Int32(1))
    assert_equal(t0[1], Int32(2))
    assert_equal(t0[2], Int64(3))
    assert_equal(t1[0], Int32(-4))
    assert_equal(t1[1], Int32(-5))
    assert_equal(t1[2], Int64(-6))


def test_from_triples_empty() raises:
    """An empty list builds an empty array."""
    var triples = List[Tuple[Int32, Int32, Int64]]()
    var arr = IntervalMonthDayNanoArray[HeapRegion].from_triples(triples)
    assert_equal(len(arr), 0)


def test_buffer_constructor() raises:
    """The OwnedAlignedBuffer constructor adopts the bytes, bitmap and counts."""
    var buf = OwnedAlignedBuffer(2 * INTERVAL_MDN_BYTE_WIDTH)
    buf.zero()
    buf.set_length(Int64(2 * INTERVAL_MDN_BYTE_WIDTH))
    var bm = Bitmap.create_all_valid(2)
    var arr = IntervalMonthDayNanoArray[HeapRegion](
        buf^, Optional[Bitmap[HeapRegion]](bm^), 2, 0
    )
    assert_equal(len(arr), 2)
    assert_equal(arr.null_count, 0)
    assert_true(Bool(arr.validity))
    arr.set_triple(1, Int32(5), Int32(6), Int64(7))
    assert_equal(arr.get_days(1), Int32(6))
    assert_equal(arr.get_months(0), Int32(0))


def test_accessors_out_of_range_raise() raises:
    """Every accessor refuses negative and past-the-end indexes by name."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(2)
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
        arr.set_triple(2, Int32(0), Int32(0), Int64(0))
    with assert_raises(contains="IntervalMonthDayNanoArray.set_triple: index -1 out of range [0, 2)"):
        arr.set_triple(-1, Int32(0), Int32(0), Int64(0))
    with assert_raises(contains="IntervalMonthDayNanoArray.is_null: index 2 out of range [0, 2)"):
        _ = arr.is_null(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.is_null: index -1 out of range [0, 2)"):
        _ = arr.is_null(-1)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_null: index 2 out of range [0, 2)"):
        arr.set_null(2)
    with assert_raises(contains="IntervalMonthDayNanoArray.set_null: index -1 out of range [0, 2)"):
        arr.set_null(-1)


def test_set_null_lazily_creates_validity() raises:
    """set_null on a non-nullable array creates a bitmap and counts the null."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate(3)
    assert_false(arr.is_null(1))
    arr.set_null(1)
    assert_true(Bool(arr.validity))
    assert_equal(arr.null_count, 1)
    assert_true(arr.is_null(1))
    assert_false(arr.is_null(0))
    assert_false(arr.is_null(2))


def test_set_null_twice_counts_once() raises:
    """Nulling an already-null slot leaves null_count unchanged."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(3)
    arr.set_null(0)
    arr.set_null(0)
    assert_equal(arr.null_count, 1)


def test_set_triple_revalidates_null_slot() raises:
    """Writing a triple into a null slot makes it valid and lowers null_count."""
    var arr = IntervalMonthDayNanoArray[HeapRegion].allocate_nullable(3)
    arr.set_null(0)
    arr.set_null(1)
    assert_equal(arr.null_count, 2)
    arr.set_triple(0, Int32(1), Int32(1), Int64(1))
    assert_equal(arr.null_count, 1)
    assert_false(arr.is_null(0))
    assert_true(arr.is_null(1))
    arr.set_triple(2, Int32(2), Int32(2), Int64(2))
    assert_equal(arr.null_count, 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

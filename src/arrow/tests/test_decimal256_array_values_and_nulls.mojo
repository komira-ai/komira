# =============================================================================
# Decimal256Array behaviour: 32-byte signed unscaled values with precision and
# scale, bounds-checked element access, and null tracking over a validity
# bitmap.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false, assert_raises

from arrow.decimal256_array import Decimal256Array, DECIMAL256_BYTE_WIDTH
from byte_buffer.heap_region import HeapRegion


comptime I256 = SIMD[DType.int256, 1]


def test_byte_width_is_32() raises:
    assert_equal(DECIMAL256_BYTE_WIDTH, 32)


def test_allocate_is_zeroed_with_precision_and_scale() raises:
    var arr = Decimal256Array[HeapRegion].allocate(3, 40, 5)
    assert_equal(len(arr), 3)
    assert_equal(arr.precision, 40)
    assert_equal(arr.scale, 5)
    assert_equal(arr.null_count, 0)
    assert_false(arr.validity.__bool__())
    for i in range(3):
        assert_equal(arr.get_as_int(i), 0)
        assert_false(arr.is_null(i))


def test_empty_array_has_no_elements() raises:
    var arr = Decimal256Array[HeapRegion]()
    assert_equal(len(arr), 0)
    assert_equal(arr.precision, 0)
    assert_equal(arr.scale, 0)
    with assert_raises(contains="Decimal256Array.get_i256: index 0 out of range [0, 0)"):
        _ = arr.get_i256(0)


def test_set_and_get_small_values_including_negative() raises:
    var arr = Decimal256Array[HeapRegion].allocate(3, 10, 2)
    arr.set_from_int(0, 12345)
    arr.set_from_int(1, -987)
    arr.set_from_int(2, 0)
    assert_equal(arr.get_as_int(0), 12345)
    assert_equal(arr.get_as_int(1), -987)
    assert_equal(arr.get_as_int(2), 0)
    # Sign extension fills the whole 256-bit slot.
    assert_true(Bool(arr.get_i256(1) == I256(-987)))


def test_values_wider_than_64_bits_round_trip() raises:
    # 2^200 = (2^50)^4 and its negation do not fit in 64 bits.
    var big = I256(1)
    for _ in range(4):
        big = big * I256(1125899906842624)
    var arr = Decimal256Array[HeapRegion].allocate(2, 76, 0)
    arr.set_i256(0, big)
    arr.set_i256(1, -big)
    assert_true(Bool(arr.get_i256(0) == big))
    assert_true(Bool(arr.get_i256(1) == -big))
    # Low 64 bits of 2^200 are zero.
    assert_equal(arr.get_as_int(0), 0)


def test_from_i256_list_builds_non_nullable_array() raises:
    var values = List[I256]()
    values.append(I256(7))
    values.append(I256(-8))
    values.append(I256(9))
    var arr = Decimal256Array[HeapRegion].from_i256_list(values, 20, 3)
    assert_equal(len(arr), 3)
    assert_equal(arr.precision, 20)
    assert_equal(arr.scale, 3)
    assert_equal(arr.get_as_int(0), 7)
    assert_equal(arr.get_as_int(1), -8)
    assert_equal(arr.get_as_int(2), 9)
    assert_equal(arr.null_count, 0)


def test_from_empty_list_is_empty() raises:
    var arr = Decimal256Array[HeapRegion].from_i256_list(List[I256](), 5, 0)
    assert_equal(len(arr), 0)


def test_nullable_allocation_starts_all_valid() raises:
    var arr = Decimal256Array[HeapRegion].allocate_nullable(4, 10, 2)
    assert_equal(len(arr), 4)
    assert_equal(arr.null_count, 0)
    assert_true(arr.validity.__bool__())
    for i in range(4):
        assert_false(arr.is_null(i))


def test_set_null_counts_each_null_once() raises:
    var arr = Decimal256Array[HeapRegion].allocate_nullable(4, 10, 2)
    arr.set_null(1)
    assert_true(arr.is_null(1))
    assert_equal(arr.null_count, 1)
    arr.set_null(1)
    assert_equal(arr.null_count, 1)
    arr.set_null(3)
    assert_equal(arr.null_count, 2)
    assert_false(arr.is_null(0))
    assert_false(arr.is_null(2))


def test_set_value_revives_a_null_slot() raises:
    var arr = Decimal256Array[HeapRegion].allocate_nullable(3, 10, 0)
    arr.set_null(2)
    assert_equal(arr.null_count, 1)
    arr.set_from_int(2, 55)
    assert_false(arr.is_null(2))
    assert_equal(arr.null_count, 0)
    assert_equal(arr.get_as_int(2), 55)
    # Writing over a valid slot leaves the count alone.
    arr.set_from_int(0, 1)
    assert_equal(arr.null_count, 0)


def test_set_null_on_non_nullable_array_creates_validity() raises:
    var arr = Decimal256Array[HeapRegion].allocate(3, 10, 0)
    assert_false(arr.validity.__bool__())
    arr.set_null(0)
    assert_true(arr.validity.__bool__())
    assert_true(arr.is_null(0))
    assert_false(arr.is_null(1))
    assert_equal(arr.null_count, 1)


def test_out_of_range_indexes_are_refused_by_name() raises:
    var arr = Decimal256Array[HeapRegion].allocate_nullable(2, 10, 0)
    with assert_raises(contains="Decimal256Array.get_i256: index 2 out of range [0, 2)"):
        _ = arr.get_i256(2)
    with assert_raises(contains="Decimal256Array.get_i256: index -1 out of range [0, 2)"):
        _ = arr.get_i256(-1)
    with assert_raises(contains="Decimal256Array.set_i256: index 2 out of range [0, 2)"):
        arr.set_i256(2, I256(1))
    with assert_raises(contains="Decimal256Array.set_i256: index -1 out of range [0, 2)"):
        arr.set_i256(-1, I256(1))
    with assert_raises(contains="Decimal256Array.is_null: index 5 out of range [0, 2)"):
        _ = arr.is_null(5)
    with assert_raises(contains="Decimal256Array.is_null: index -1 out of range [0, 2)"):
        _ = arr.is_null(-1)
    with assert_raises(contains="Decimal256Array.set_null: index 2 out of range [0, 2)"):
        arr.set_null(2)
    with assert_raises(contains="Decimal256Array.set_null: index -1 out of range [0, 2)"):
        arr.set_null(-1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

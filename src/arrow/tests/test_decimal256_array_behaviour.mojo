# =============================================================================
# Behaviour tests for Decimal256Array: allocation, int256 get/set, bounds
# errors, nullability and the integer convenience accessors.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false, assert_raises

from arrow.decimal256_array import Decimal256Array, DECIMAL256_BYTE_WIDTH
from byte_buffer.heap_region import HeapRegion


def _i256(v: Int) -> SIMD[DType.int256, 1]:
    return SIMD[DType.int256, 1](v)


def test_byte_width_is_32() raises:
    """An element is 256 bits wide."""
    assert_equal(DECIMAL256_BYTE_WIDTH, 32)


def test_allocate_zero_initialised() raises:
    """allocate gives a non-nullable zeroed array carrying precision and scale."""
    var arr = Decimal256Array[HeapRegion].allocate(3, 40, 5)
    assert_equal(len(arr), 3)
    assert_equal(arr.null_count, 0)
    assert_equal(arr.precision, 40)
    assert_equal(arr.scale, 5)
    assert_false(Bool(arr.validity))
    for i in range(3):
        assert_true(arr.get_i256(i) == _i256(0))
        assert_false(arr.is_null(i))


def test_allocate_empty() raises:
    """A zero-length array has length 0 and refuses index 0."""
    var arr = Decimal256Array[HeapRegion].allocate(0, 10, 0)
    assert_equal(len(arr), 0)
    with assert_raises(contains="out of range [0, 0)"):
        _ = arr.get_i256(0)


def test_default_constructor_is_empty() raises:
    """The no-arg constructor yields an empty array with precision 0."""
    var arr = Decimal256Array[HeapRegion]()
    assert_equal(len(arr), 0)
    assert_equal(arr.precision, 0)
    assert_equal(arr.scale, 0)
    assert_equal(arr.null_count, 0)


def test_allocate_nullable_all_valid() raises:
    """allocate_nullable carries a validity bitmap with every slot valid."""
    var arr = Decimal256Array[HeapRegion].allocate_nullable(4, 76, 0)
    assert_true(Bool(arr.validity))
    assert_equal(arr.null_count, 0)
    for i in range(4):
        assert_false(arr.is_null(i))


def test_set_get_i256_round_trip() raises:
    """set_i256 then get_i256 returns the written values, negatives included."""
    var arr = Decimal256Array[HeapRegion].allocate(3, 20, 2)
    arr.set_i256(0, _i256(12345))
    arr.set_i256(1, _i256(-7))
    arr.set_i256(2, _i256(0))
    assert_true(arr.get_i256(0) == _i256(12345))
    assert_true(arr.get_i256(1) == _i256(-7))
    assert_true(arr.get_i256(2) == _i256(0))


def test_wide_value_beyond_64_bits() raises:
    """A value that needs more than 64 bits survives the 32-byte round trip."""
    var big = _i256(4000000000000000000) * _i256(4000000000000000000)
    var arr = Decimal256Array[HeapRegion].allocate(2, 76, 0)
    arr.set_i256(1, big)
    assert_true(arr.get_i256(1) == big)
    assert_true(arr.get_i256(0) == _i256(0))
    var neg = _i256(0) - big
    arr.set_i256(0, neg)
    assert_true(arr.get_i256(0) == neg)
    assert_true(arr.get_i256(1) == big)


def test_get_set_out_of_range_raise() raises:
    """get_i256 and set_i256 refuse negative and past-the-end indexes."""
    var arr = Decimal256Array[HeapRegion].allocate(2, 10, 0)
    with assert_raises(contains="Decimal256Array.get_i256: index -1 out of range [0, 2)"):
        _ = arr.get_i256(-1)
    with assert_raises(contains="Decimal256Array.get_i256: index 2 out of range [0, 2)"):
        _ = arr.get_i256(2)
    with assert_raises(contains="Decimal256Array.set_i256: index 2 out of range [0, 2)"):
        arr.set_i256(2, _i256(1))
    with assert_raises(contains="Decimal256Array.set_i256: index -1 out of range [0, 2)"):
        arr.set_i256(-1, _i256(1))


def test_last_index_access() raises:
    """The last index is addressable."""
    var arr = Decimal256Array[HeapRegion].allocate(5, 10, 0)
    arr.set_i256(4, _i256(99))
    assert_true(arr.get_i256(4) == _i256(99))
    assert_true(arr.get_i256(3) == _i256(0))


def test_from_i256_list() raises:
    """from_i256_list builds a non-nullable array with the values in order."""
    var values = List[SIMD[DType.int256, 1]]()
    values.append(_i256(1))
    values.append(_i256(-2))
    values.append(_i256(3))
    var arr = Decimal256Array[HeapRegion].from_i256_list(values, 30, 4)
    assert_equal(len(arr), 3)
    assert_equal(arr.precision, 30)
    assert_equal(arr.scale, 4)
    assert_true(arr.get_i256(0) == _i256(1))
    assert_true(arr.get_i256(1) == _i256(-2))
    assert_true(arr.get_i256(2) == _i256(3))


def test_from_i256_list_empty() raises:
    """An empty list builds an empty array."""
    var values = List[SIMD[DType.int256, 1]]()
    var arr = Decimal256Array[HeapRegion].from_i256_list(values, 10, 0)
    assert_equal(len(arr), 0)


def test_set_from_int_and_get_as_int() raises:
    """set_from_int sign-extends and get_as_int reads the low 64 bits back."""
    var arr = Decimal256Array[HeapRegion].allocate(3, 18, 0)
    arr.set_from_int(0, 42)
    arr.set_from_int(1, -42)
    arr.set_from_int(2, 9000000000000000000)
    assert_equal(arr.get_as_int(0), 42)
    assert_equal(arr.get_as_int(1), -42)
    assert_equal(arr.get_as_int(2), 9000000000000000000)
    assert_true(arr.get_i256(1) == _i256(-42))


def test_set_from_int_out_of_range_raises() raises:
    """set_from_int and get_as_int propagate the bounds error."""
    var arr = Decimal256Array[HeapRegion].allocate(1, 10, 0)
    with assert_raises(contains="out of range"):
        arr.set_from_int(1, 5)
    with assert_raises(contains="out of range"):
        _ = arr.get_as_int(1)


def test_set_null_lazily_creates_validity() raises:
    """set_null on a non-nullable array creates a bitmap and counts the null."""
    var arr = Decimal256Array[HeapRegion].allocate(3, 10, 0)
    arr.set_null(1)
    assert_true(Bool(arr.validity))
    assert_equal(arr.null_count, 1)
    assert_true(arr.is_null(1))
    assert_false(arr.is_null(0))
    assert_false(arr.is_null(2))


def test_set_null_twice_counts_once() raises:
    """Nulling an already-null slot does not change null_count."""
    var arr = Decimal256Array[HeapRegion].allocate_nullable(3, 10, 0)
    arr.set_null(2)
    arr.set_null(2)
    assert_equal(arr.null_count, 1)
    assert_true(arr.is_null(2))


def test_set_i256_revalidates_null_slot() raises:
    """Writing a value into a null slot makes it valid and lowers null_count."""
    var arr = Decimal256Array[HeapRegion].allocate_nullable(3, 10, 0)
    arr.set_null(0)
    arr.set_null(1)
    assert_equal(arr.null_count, 2)
    arr.set_i256(0, _i256(8))
    assert_equal(arr.null_count, 1)
    assert_false(arr.is_null(0))
    assert_true(arr.is_null(1))
    arr.set_i256(2, _i256(9))
    assert_equal(arr.null_count, 1)


def test_null_ops_out_of_range_raise() raises:
    """is_null and set_null refuse indexes outside the array."""
    var arr = Decimal256Array[HeapRegion].allocate(2, 10, 0)
    with assert_raises(contains="Decimal256Array.is_null: index 2 out of range [0, 2)"):
        _ = arr.is_null(2)
    with assert_raises(contains="Decimal256Array.is_null: index -1 out of range [0, 2)"):
        _ = arr.is_null(-1)
    with assert_raises(contains="Decimal256Array.set_null: index 2 out of range [0, 2)"):
        arr.set_null(2)
    with assert_raises(contains="Decimal256Array.set_null: index -1 out of range [0, 2)"):
        arr.set_null(-1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_copy_column_ref_layouts.mojo -- copy_column_ref: an owned, offset-0 deep
# copy of a window of a borrowed column, for each flat layout.
# =============================================================================
#
# The copy starts at the source column's own offset, takes `num_rows` rows,
# rebases variable-length offsets to start at 0, keeps the validity of the
# window (with its null count), gives a NULL column a null count equal to its
# length, carries decimal precision and scale, and refuses layouts that own
# child columns (naming the type) instead of copying their bytes.
# =============================================================================

from std.testing import (
    assert_equal,
    assert_false,
    assert_raises,
    assert_true,
    TestSuite,
)

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.copy_column_ref import copy_column_ref
from arrow.primitive_array import PrimitiveArray
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer


def _int64_column_with_null_at_2() raises -> Column[HeapRegion]:
    """Int64 [100, 101, NULL, 103, 104, 105]."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(6)
    for i in range(6):
        arr.set(i, Scalar[DType.int64](Int64(100 + i)))
    arr._set_null(2)
    arr.null_count = 1
    return Column.from_primitive[DType.int64](arr^)


def test_fixed_width_window_copies_values_and_rebases_to_offset_zero() raises:
    var col = _int64_column_with_null_at_2()
    col._offset = 1
    var got = copy_column_ref(col, 4)
    assert_equal(got._offset, 0)
    assert_equal(got._length, 4)
    var p = got.as_primitive[DType.int64]()
    assert_equal(p.get(0), Int64(101))
    assert_equal(p.get(2), Int64(103))
    assert_equal(p.get(3), Int64(104))
    col._offset = 0


def test_fixed_width_window_keeps_validity_of_the_window() raises:
    var col = _int64_column_with_null_at_2()
    col._offset = 1
    var got = copy_column_ref(col, 4)
    assert_equal(got.null_count(), 1)
    assert_false(got.is_null_at(0))
    assert_true(got.is_null_at(1))
    assert_false(got.is_null_at(2))
    col._offset = 0


def test_window_that_excludes_the_null_has_null_count_zero() raises:
    var col = _int64_column_with_null_at_2()
    col._offset = 3
    var got = copy_column_ref(col, 3)
    assert_equal(got.null_count(), 0)
    assert_equal(got.as_primitive[DType.int64]().get(0), Int64(103))
    col._offset = 0


def test_zero_row_copy_is_empty() raises:
    var col = _int64_column_with_null_at_2()
    var got = copy_column_ref(col, 0)
    assert_equal(got._length, 0)
    assert_equal(got.null_count(), 0)


def test_decimal_precision_and_scale_are_carried() raises:
    var col = _int64_column_with_null_at_2()
    col._decimal_p = 18
    col._decimal_s = 3
    var got = copy_column_ref(col, 6)
    assert_equal(got._decimal_p, 18)
    assert_equal(got._decimal_s, 3)


def test_string_window_rebases_offsets_and_copies_only_window_bytes() raises:
    var values: List[String] = ["alpha", "be", "", "gamma", "d"]
    var col = Column.from_string(StringArray.from_strings(values))
    col._offset = 1
    var got = copy_column_ref(col, 3)
    assert_equal(got._offset, 0)
    assert_equal(got._length, 3)
    var s = got.as_string()
    assert_equal(s.get(0), "be")
    assert_equal(s.get(1), "")
    assert_equal(s.get(2), "gamma")
    # Window bytes "be" + "" + "gamma" = 7 bytes; offsets are [0, 2, 2, 7].
    assert_equal(s.offsets.get_typed[Int32](0), Int32(0))
    assert_equal(s.offsets.get_typed[Int32](1), Int32(2))
    assert_equal(s.offsets.get_typed[Int32](2), Int32(2))
    assert_equal(s.offsets.get_typed[Int32](3), Int32(7))
    col._offset = 0


def test_string_window_of_only_empty_strings_copies_no_data() raises:
    var values: List[String] = ["x", "", "", "y"]
    var col = Column.from_string(StringArray.from_strings(values))
    col._offset = 1
    var got = copy_column_ref(col, 2)
    var s = got.as_string()
    assert_equal(s.get(0), "")
    assert_equal(s.get(1), "")
    assert_equal(s.offsets.get_typed[Int32](2), Int32(0))


def test_bool_window_at_unaligned_bit_offset_copies_bits() raises:
    # Bits: T F T T F F T F T T ; window start 3, length 5 -> T F F T F.
    var arr = BooleanArray.allocate_nullable(10)
    var bits: List[Bool] = [
        True, False, True, True, False, False, True, False, True, True,
    ]
    for i in range(10):
        arr.set(i, bits[i])
    var col = Column.from_boolean(arr^)
    col._offset = 3
    var got = copy_column_ref(col, 5)
    assert_equal(got._offset, 0)
    var b = got.as_boolean()
    assert_true(b.get(0))
    assert_false(b.get(1))
    assert_false(b.get(2))
    assert_true(b.get(3))
    assert_false(b.get(4))
    col._offset = 0


def test_null_type_column_copies_with_null_count_equal_to_length() raises:
    var col = Column[HeapRegion](
        arrow_type=ArrowType.NULL,
        data=OwnedAlignedBuffer(0),
        offsets=None,
        validity=None,
        length=7,
        null_count=7,
        offset=0,
    )
    var got = copy_column_ref(col, 5)
    assert_true(got.arrow_type == ArrowType.NULL)
    assert_equal(got._length, 5)
    assert_equal(got.null_count(), 5)
    assert_equal(got._offset, 0)


def test_list_column_is_refused_naming_the_site() raises:
    var col = Column[HeapRegion](
        arrow_type=ArrowType.LIST,
        data=OwnedAlignedBuffer(0),
        offsets=None,
        validity=None,
        length=2,
        null_count=0,
        offset=0,
    )
    with assert_raises(contains="ArrowFixedWidthFallthrough"):
        _ = copy_column_ref(col, 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

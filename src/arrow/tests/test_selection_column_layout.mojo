# =============================================================================
# selection_column: which base columns may be served by selection, and the
# (base + codes) column that make_selection_column builds.
#
# Holds: selection_value_dtype names exactly INT32/INT64/FLOAT32/FLOAT64;
# selection_admits refuses a nullable base, an unsupported value type, a value
# buffer shorter than the base's row window and a negative offset;
# make_selection_column yields out[r] == base[codes[r]] for 4- and 8-byte
# codes and for every admitted value type, honours the offset of a sliced
# base, and raises by name on a bad code width, a short code buffer and an
# inadmissible base; selection_index_arrow_type maps 4 -> INT32, 8 -> INT64.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from std.testing import assert_raises

from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.dtype_sentinel import DTYPE_NONE
from arrow.primitive_array import PrimitiveArray
from arrow.selection_column import (
    make_selection_column,
    selection_admits,
    selection_index_arrow_type,
    selection_value_dtype,
)


def _i64_base(vals: List[Int64]) raises -> Column[HeapRegion]:
    var a = PrimitiveArray[DType.int64].allocate(len(vals))
    for i in range(len(vals)):
        a.set(i, vals[i])
    return Column.from_primitive[DType.int64](a)


def _codes32(vals: List[Int32]) raises -> SharedAlignedBuffer[HeapRegion]:
    var a = PrimitiveArray[DType.int32].allocate(len(vals))
    for i in range(len(vals)):
        a.set(i, vals[i])
    var c = Column.from_primitive[DType.int32](a)
    return c._data.share()


def _codes64(vals: List[Int64]) raises -> SharedAlignedBuffer[HeapRegion]:
    var c = _i64_base(vals)
    return c._data.share()


def _six() raises -> Column[HeapRegion]:
    return _i64_base([Int64(10), 20, 30, 40, 50, 60])


def test_value_dtype_names_exactly_four_numeric_tags() raises:
    assert_true(selection_value_dtype(ArrowType.INT32) == DType.int32)
    assert_true(selection_value_dtype(ArrowType.INT64) == DType.int64)
    assert_true(selection_value_dtype(ArrowType.FLOAT32) == DType.float32)
    assert_true(selection_value_dtype(ArrowType.FLOAT64) == DType.float64)
    assert_true(selection_value_dtype(ArrowType.DATE32) == DTYPE_NONE)
    assert_true(selection_value_dtype(ArrowType.STRING) == DTYPE_NONE)


def test_admits_a_plain_non_nullable_numeric_base() raises:
    assert_true(selection_admits(_six()))


def test_admits_refuses_nullable_base() raises:
    var a = PrimitiveArray[DType.int64].allocate_nullable(3)
    a.set(0, Int64(1))
    a.set(1, Int64(2))
    a.set(2, Int64(3))
    a._set_null(1)
    var col = Column.from_primitive[DType.int64](a)
    assert_false(selection_admits(col))


def test_admits_refuses_unsupported_value_type() raises:
    var a = PrimitiveArray[DType.int16].allocate(3)
    var col = Column.from_primitive[DType.int16](a)
    assert_false(selection_admits(col))


def test_admits_refuses_window_beyond_value_buffer() raises:
    var col = _six()
    col._length = 7
    assert_false(selection_admits(col))


def test_admits_refuses_negative_offset() raises:
    var col = _six()
    col._offset = -1
    assert_false(selection_admits(col))


def test_selection_picks_base_rows_by_int32_codes() raises:
    var base = _six()
    var sel = make_selection_column(
        base, _codes32([Int32(5), 0, 2, 2]), 4, 4
    )
    assert_true(sel.is_numeric_dict())
    assert_equal(sel.arrow_type, ArrowType.DICTIONARY)
    assert_equal(sel.length(), 4)
    assert_equal(sel.dict_size(), 6)
    assert_equal(sel.dict_index_byte_width(), 4)
    assert_true(sel.dict_value_dtype() == DType.int64)
    var want = [Int64(60), 10, 30, 30]
    for r in range(4):
        assert_equal(sel.dict_value_i64(sel.dict_code_at(r)), want[r])


def test_selection_picks_base_rows_by_int64_codes() raises:
    var base = _six()
    var sel = make_selection_column(base, _codes64([Int64(1), 4, 3]), 8, 3)
    assert_equal(sel.dict_index_byte_width(), 8)
    assert_equal(sel.dict_code_at(1), 4)
    assert_equal(sel.dict_value_i64(sel.dict_code_at(0)), Int64(20))
    assert_equal(sel.dict_value_i64(sel.dict_code_at(1)), Int64(50))
    assert_equal(sel.dict_value_i64(sel.dict_code_at(2)), Int64(40))


def test_selection_over_float64_and_int32_bases() raises:
    var fa = PrimitiveArray[DType.float64].allocate(3)
    fa.set(0, Float64(1.5))
    fa.set(1, Float64(2.5))
    fa.set(2, Float64(-4.25))
    var fbase = Column.from_primitive[DType.float64](fa)
    var fsel = make_selection_column(fbase, _codes32([Int32(2), 0]), 4, 2)
    assert_true(fsel.dict_value_dtype() == DType.float64)
    assert_equal(fsel.dict_value_f64(fsel.dict_code_at(0)), Float64(-4.25))
    assert_equal(fsel.dict_value_f64(fsel.dict_code_at(1)), Float64(1.5))

    var ia = PrimitiveArray[DType.int32].allocate(3)
    ia.set(0, Int32(-7))
    ia.set(1, Int32(8))
    ia.set(2, Int32(9))
    var ibase = Column.from_primitive[DType.int32](ia)
    var isel = make_selection_column(ibase, _codes32([Int32(0), 2]), 4, 2)
    assert_true(isel.dict_value_dtype() == DType.int32)
    assert_equal(isel.dict_value_i64(isel.dict_code_at(0)), Int64(-7))
    assert_equal(isel.dict_value_i64(isel.dict_code_at(1)), Int64(9))


def test_selection_over_sliced_base_honours_its_offset() raises:
    var sliced = _six().slice(2, 4)
    assert_equal(sliced._offset, 2)
    assert_true(selection_admits(sliced))
    var sel = make_selection_column(sliced, _codes32([Int32(3), 0, 2]), 4, 3)
    assert_equal(sel.dict_size(), 4)
    assert_equal(sel.dict_value_i64(sel.dict_code_at(0)), Int64(60))
    assert_equal(sel.dict_value_i64(sel.dict_code_at(1)), Int64(30))
    assert_equal(sel.dict_value_i64(sel.dict_code_at(2)), Int64(50))


def test_selection_rejects_bad_code_width() raises:
    with assert_raises(
        contains="make_selection_column: code_byte_width must be 4 or 8, got 3"
    ):
        _ = make_selection_column(_six(), _codes32([Int32(0)]), 3, 1)


def test_selection_rejects_short_code_buffer() raises:
    with assert_raises(
        contains=(
            "make_selection_column: code buffer holds 8 bytes but 3 rows at 4"
            " bytes each need 12"
        )
    ):
        _ = make_selection_column(_six(), _codes32([Int32(0), 1]), 4, 3)


def test_selection_rejects_inadmissible_base() raises:
    var a = PrimitiveArray[DType.int16].allocate(3)
    var col = Column.from_primitive[DType.int16](a)
    with assert_raises(contains="is not selection-admissible"):
        _ = make_selection_column(col, _codes32([Int32(0)]), 4, 1)


def test_index_arrow_type_follows_code_width() raises:
    assert_equal(selection_index_arrow_type(4), ArrowType.INT32)
    assert_equal(selection_index_arrow_type(8), ArrowType.INT64)
    with assert_raises(
        contains=(
            "selection_index_arrow_type: code_byte_width must be 4 or 8, got 2"
        )
    ):
        _ = selection_index_arrow_type(2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_copy_column_ref_behaviour.mojo — copy_column_ref over every layout arm
# =============================================================================
#
# `copy_column_ref(col, num_rows)` returns an owned, offset-0 copy of the
# window `[col._offset, col._offset + num_rows)` of a borrowed column.
#
# Coverage:
#   1. Fixed-width numeric (int64 / int32 / float64): values, windowed copy,
#      zero rows, validity and null count of the window.
#   2. Decimal128: precision and scale are carried across the copy.
#   3. BOOL: bit-packed window copy at a byte-aligned and a misaligned offset.
#   4. STRING / LARGE_STRING: offsets rebased to 0, payload sliced, empty
#      strings, nulls, zero rows, a window long enough for the SIMD rebase.
#   5. NULL: shape-only copy, null count equal to the length.
#   6. DICTIONARY: string dictionary and numeric dictionary (int32 and int64
#      codes), windowed and zero-row copies, empty dictionary payload.
#   7. Refusals: a child-carrying column and FIXED_SIZE_BINARY raise.
# =============================================================================

from std.testing import (
    TestSuite,
    assert_equal,
    assert_true,
    assert_false,
    assert_raises,
)

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.copy_column_ref import copy_column_ref
from arrow.decimal_array import Decimal128Array
from arrow.dictionary_array import StringDictionaryArray
from arrow.large_string_array import LargeStringArray
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer


# ---------------------------------------------------------------------------
# Builders
# ---------------------------------------------------------------------------


def _i64_col(n: Int) raises -> Column[HeapRegion]:
    """Int64 column [0, 10, 20, ...] of length n, no validity."""
    var arr = PrimitiveArray[DType.int64].allocate(n)
    for i in range(n):
        arr.set(i, Scalar[DType.int64](Int64(i * 10)))
    return Column.from_primitive(arr^)


def _i64_nullable_col() raises -> Column[HeapRegion]:
    """Int64 column [100, NULL, 102, 103, NULL, 105, 106, 107, 108, NULL]."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(10)
    for i in range(10):
        arr.set(i, Scalar[DType.int64](Int64(100 + i)))
    arr._set_null(1)
    arr._set_null(4)
    arr._set_null(9)
    return Column.from_primitive(arr^)


def _strings(n: Int) -> List[String]:
    """Strings "s0", "s11", "s222", ... whose length grows then wraps."""
    var out = List[String]()
    for i in range(n):
        var s = String("s")
        for _ in range(i % 4):
            s += String(i)
        out.append(s)
    return out^


def _str_dict_col() raises -> Column[HeapRegion]:
    """String dictionary column over ["cat", "dog"], codes [0, 1, 1, 0]."""
    var codes: List[Scalar[DType.int32]] = [
        Int32(0),
        Int32(1),
        Int32(1),
        Int32(0),
    ]
    var dict_values: List[String] = ["cat", "dog"]
    var arr = StringDictionaryArray.from_parts(
        PrimitiveArray[DType.int32].from_list(codes),
        StringArray.from_strings(dict_values),
    )
    return Column.from_dictionary(arr)


# ---------------------------------------------------------------------------
# Fixed-width numeric
# ---------------------------------------------------------------------------


def test_int64_full_copy_keeps_values() raises:
    """A whole-column int64 copy has the same type, length and values."""
    var col = _i64_col(6)
    var got = copy_column_ref(col, 6)
    assert_true(got.arrow_type == ArrowType.INT64)
    assert_equal(got._length, 6)
    assert_equal(got._offset, 0)
    assert_equal(got._null_count, 0)
    assert_false(Bool(got._validity))
    var arr = got.as_primitive[DType.int64]()
    for i in range(6):
        assert_equal(arr.get(i), Scalar[DType.int64](Int64(i * 10)))


def test_int64_windowed_copy_starts_at_source_offset() raises:
    """A copy of a column with `_offset` 2 reads from row 2 and rebases to 0."""
    var col = _i64_col(8)
    col._offset = 2
    var got = copy_column_ref(col, 4)
    assert_equal(got._length, 4)
    assert_equal(got._offset, 0)
    var arr = got.as_primitive[DType.int64]()
    assert_equal(arr.get(0), Scalar[DType.int64](Int64(20)))
    assert_equal(arr.get(3), Scalar[DType.int64](Int64(50)))
    col._offset = 0


def test_int64_zero_rows_copies_an_empty_column() raises:
    """Zero rows gives a length-0 column of the same type."""
    var col = _i64_col(4)
    var got = copy_column_ref(col, 0)
    assert_true(got.arrow_type == ArrowType.INT64)
    assert_equal(got._length, 0)
    assert_equal(got._null_count, 0)


def test_int64_single_last_row() raises:
    """Copying the last row only returns that one value."""
    var col = _i64_col(5)
    col._offset = 4
    var got = copy_column_ref(col, 1)
    assert_equal(got._length, 1)
    assert_equal(got.as_primitive[DType.int64]().get(0), Scalar[DType.int64](Int64(40)))
    col._offset = 0


def test_int32_copy_keeps_values() raises:
    """The int32 element width (4 bytes) is used for the byte copy."""
    var arr = PrimitiveArray[DType.int32].allocate(3)
    arr.set(0, Scalar[DType.int32](Int32(-7)))
    arr.set(1, Scalar[DType.int32](Int32(0)))
    arr.set(2, Scalar[DType.int32](Int32(2147483647)))
    var col = Column.from_primitive(arr^)
    var got = copy_column_ref(col, 3)
    assert_true(got.arrow_type == ArrowType.INT32)
    var out = got.as_primitive[DType.int32]()
    assert_equal(out.get(0), Scalar[DType.int32](Int32(-7)))
    assert_equal(out.get(1), Scalar[DType.int32](Int32(0)))
    assert_equal(out.get(2), Scalar[DType.int32](Int32(2147483647)))


def test_float64_copy_keeps_values() raises:
    """The float64 element width (8 bytes) is used for the byte copy."""
    var arr = PrimitiveArray[DType.float64].allocate(2)
    arr.set(0, Scalar[DType.float64](Float64(1.5)))
    arr.set(1, Scalar[DType.float64](Float64(-2.25)))
    var col = Column.from_primitive(arr^)
    var got = copy_column_ref(col, 2)
    assert_true(got.arrow_type == ArrowType.FLOAT64)
    var out = got.as_primitive[DType.float64]()
    assert_equal(out.get(0), Scalar[DType.float64](Float64(1.5)))
    assert_equal(out.get(1), Scalar[DType.float64](Float64(-2.25)))


def test_validity_is_copied_with_null_count() raises:
    """A nullable column copies its validity bits and counts the nulls."""
    var col = _i64_nullable_col()
    var got = copy_column_ref(col, 10)
    assert_true(Bool(got._validity))
    assert_equal(got._null_count, 3)
    assert_true(got.is_null_at(1))
    assert_true(got.is_null_at(4))
    assert_true(got.is_null_at(9))
    assert_false(got.is_null_at(0))
    assert_false(got.is_null_at(5))
    assert_equal(
        got.as_primitive[DType.int64]().get(2), Scalar[DType.int64](Int64(102))
    )


def test_validity_window_misaligned_offset_counts_window_nulls() raises:
    """At a bit-misaligned offset 3, only the window's nulls are counted."""
    var col = _i64_nullable_col()
    col._offset = 3
    # Window rows 3..8: [103, NULL, 105, 106, 107] -> one null (source row 4).
    var got = copy_column_ref(col, 5)
    assert_equal(got._length, 5)
    assert_equal(got._null_count, 1)
    assert_true(got.is_null_at(1))
    assert_false(got.is_null_at(0))
    assert_false(got.is_null_at(2))
    assert_false(got.is_null_at(4))
    assert_equal(
        got.as_primitive[DType.int64]().get(4), Scalar[DType.int64](Int64(107))
    )
    col._offset = 0


def test_validity_window_with_no_nulls_has_zero_null_count() raises:
    """A window that skips every null reports a null count of 0."""
    var col = _i64_nullable_col()
    col._offset = 5
    var got = copy_column_ref(col, 4)
    assert_true(Bool(got._validity))
    assert_equal(got._null_count, 0)
    col._offset = 0


def test_validity_zero_rows() raises:
    """A zero-row copy of a nullable column has no nulls."""
    var col = _i64_nullable_col()
    var got = copy_column_ref(col, 0)
    assert_equal(got._length, 0)
    assert_equal(got._null_count, 0)


# ---------------------------------------------------------------------------
# Decimal128
# ---------------------------------------------------------------------------


def test_decimal128_copy_keeps_precision_and_scale() raises:
    """The copy of a DECIMAL128 column keeps (precision, scale) and values."""
    var arr = Decimal128Array.allocate(3, 10, 2)
    arr.set_from_int(0, 12345)
    arr.set_from_int(1, -7)
    arr.set_from_int(2, 0)
    var col = Column.from_decimal128(arr^)
    var got = copy_column_ref(col, 3)
    assert_true(got.arrow_type == ArrowType.DECIMAL128)
    assert_equal(got.decimal_precision(), 10)
    assert_equal(got.decimal_scale(), 2)
    var out = got.as_decimal128()
    assert_equal(out.get_low(0), Int64(12345))
    assert_equal(out.get_low(1), Int64(-7))
    assert_equal(out.get_low(2), Int64(0))


def test_non_decimal_copy_has_zero_precision_and_scale() raises:
    """A non-decimal column copies with precision 0 and scale 0."""
    var got = copy_column_ref(_i64_col(2), 2)
    assert_equal(got.decimal_precision(), 0)
    assert_equal(got.decimal_scale(), 0)


# ---------------------------------------------------------------------------
# BOOL
# ---------------------------------------------------------------------------


def _bool_col(n: Int) raises -> Column[HeapRegion]:
    """BOOL column whose row i is True iff i % 3 == 0."""
    var arr = BooleanArray.allocate(n)
    for i in range(n):
        arr.set(i, i % 3 == 0)
    return Column.from_boolean(arr^)


def test_bool_full_copy_keeps_bits() raises:
    """A whole BOOL column copies every bit."""
    var col = _bool_col(20)
    var got = copy_column_ref(col, 20)
    assert_true(got.arrow_type == ArrowType.BOOL)
    assert_equal(got._length, 20)
    var out = got.as_boolean()
    for i in range(20):
        assert_equal(out.get(i), i % 3 == 0)


def test_bool_byte_aligned_window() raises:
    """A BOOL window at offset 8 (byte aligned) copies bits 8.."""
    var col = _bool_col(24)
    col._offset = 8
    var got = copy_column_ref(col, 10)
    assert_equal(got._length, 10)
    var out = got.as_boolean()
    for i in range(10):
        assert_equal(out.get(i), (8 + i) % 3 == 0)
    col._offset = 0


def test_bool_misaligned_window() raises:
    """A BOOL window at offset 5 (not byte aligned) copies bits 5.."""
    var col = _bool_col(24)
    col._offset = 5
    var got = copy_column_ref(col, 13)
    var out = got.as_boolean()
    for i in range(13):
        assert_equal(out.get(i), (5 + i) % 3 == 0)
    col._offset = 0


def test_bool_zero_rows() raises:
    """Zero BOOL rows give an empty BOOL column."""
    var got = copy_column_ref(_bool_col(5), 0)
    assert_true(got.arrow_type == ArrowType.BOOL)
    assert_equal(got._length, 0)


# ---------------------------------------------------------------------------
# STRING / LARGE_STRING
# ---------------------------------------------------------------------------


def test_string_full_copy_keeps_values() raises:
    """A whole STRING column copies offsets and payload."""
    var values = _strings(5)
    var col = Column.from_string(StringArray.from_strings(values))
    var got = copy_column_ref(col, 5)
    assert_true(got.arrow_type == ArrowType.STRING)
    assert_equal(got._length, 5)
    var out = got.as_string()
    for i in range(5):
        assert_equal(out.get(i), values[i])


def test_string_window_rebases_offsets_to_zero() raises:
    """A STRING window at offset 2 starts at its own first byte."""
    var values = _strings(8)
    var col = Column.from_string(StringArray.from_strings(values))
    col._offset = 2
    var got = copy_column_ref(col, 4)
    assert_equal(got._offset, 0)
    assert_equal(got._length, 4)
    var out = got.as_string()
    for i in range(4):
        assert_equal(out.get(i), values[2 + i])
    col._offset = 0


def test_string_long_window_rebases_every_offset() raises:
    """A 70-row window at offset 3 rebases all 71 offsets (SIMD plus tail)."""
    var values = _strings(100)
    var col = Column.from_string(StringArray.from_strings(values))
    col._offset = 3
    var got = copy_column_ref(col, 70)
    var out = got.as_string()
    assert_equal(len(out), 70)
    for i in range(70):
        assert_equal(out.get(i), values[3 + i])
    col._offset = 0


def test_string_zero_rows_has_empty_payload() raises:
    """Zero rows give an empty STRING column."""
    var col = Column.from_string(StringArray.from_strings(_strings(3)))
    var got = copy_column_ref(col, 0)
    assert_equal(got._length, 0)
    assert_equal(len(got.as_string()), 0)


def test_string_window_of_empty_strings_has_empty_payload() raises:
    """A window holding only empty strings copies zero data bytes."""
    var values: List[String] = ["a", "", "", "b"]
    var col = Column.from_string(StringArray.from_strings(values))
    col._offset = 1
    var got = copy_column_ref(col, 2)
    var out = got.as_string()
    assert_equal(len(out), 2)
    assert_equal(out.get(0), "")
    assert_equal(out.get(1), "")
    col._offset = 0


def test_string_nulls_are_carried() raises:
    """Validity and null count of a nullable STRING column survive the copy."""
    var values: List[String] = ["x", "", "zz"]
    var valid: List[Bool] = [True, False, True]
    var col = Column.from_string(
        StringArray.from_strings_with_validity(values, valid)
    )
    var got = copy_column_ref(col, 3)
    assert_equal(got._null_count, 1)
    assert_true(got.is_null_at(1))
    assert_false(got.is_null_at(0))
    assert_equal(got.as_string().get(2), "zz")


def test_large_string_window_uses_int64_offsets() raises:
    """A LARGE_STRING window is copied at the Int64 offset stride."""
    var values = _strings(100)
    var col = Column.from_large_string(LargeStringArray.from_strings(values))
    col._offset = 4
    var got = copy_column_ref(col, 66)
    assert_true(got.arrow_type == ArrowType.LARGE_STRING)
    assert_equal(got._offset, 0)
    var out = got.as_large_string()
    assert_equal(len(out), 66)
    for i in range(66):
        assert_equal(out.get(i), values[4 + i])
    col._offset = 0


def test_large_string_zero_rows() raises:
    """Zero LARGE_STRING rows give an empty LARGE_STRING column."""
    var col = Column.from_large_string(
        LargeStringArray.from_strings(_strings(3))
    )
    var got = copy_column_ref(col, 0)
    assert_true(got.arrow_type == ArrowType.LARGE_STRING)
    assert_equal(got._length, 0)


# ---------------------------------------------------------------------------
# NULL
# ---------------------------------------------------------------------------


def test_null_column_copy_is_all_null_without_buffers() raises:
    """A NULL column copies as a NULL column whose null count is its length."""
    var col = Column[HeapRegion](
        arrow_type=ArrowType.NULL,
        data=OwnedAlignedBuffer(0),
        offsets=None,
        validity=None,
        length=5,
        null_count=5,
        offset=0,
    )
    var got = copy_column_ref(col, 3)
    assert_true(got.arrow_type == ArrowType.NULL)
    assert_equal(got._length, 3)
    assert_equal(got._null_count, 3)
    assert_false(Bool(got._offsets))


# ---------------------------------------------------------------------------
# DICTIONARY
# ---------------------------------------------------------------------------


def test_string_dictionary_full_copy_resolves_same_values() raises:
    """A string dictionary copy keeps codes, dictionary and dictionary size."""
    var col = _str_dict_col()
    var got = copy_column_ref(col, 4)
    assert_true(got.arrow_type == ArrowType.DICTIONARY)
    assert_false(got.is_numeric_dict())
    assert_equal(got.dict_size(), 2)
    var out = got.as_dictionary()
    assert_equal(out.get(0), "cat")
    assert_equal(out.get(1), "dog")
    assert_equal(out.get(2), "dog")
    assert_equal(out.get(3), "cat")


def test_string_dictionary_window_copies_window_codes() raises:
    """A string dictionary window at offset 1 copies codes 1..3, whole dict."""
    var col = _str_dict_col().slice(1, 2)
    var got = copy_column_ref(col, 2)
    assert_equal(got._length, 2)
    assert_equal(got._offset, 0)
    assert_equal(got.dict_size(), 2)
    var out = got.as_dictionary()
    assert_equal(out.get(0), "dog")
    assert_equal(out.get(1), "dog")


def test_string_dictionary_zero_rows_keeps_dictionary() raises:
    """Zero rows of a string dictionary still carry the dictionary."""
    var got = copy_column_ref(_str_dict_col(), 0)
    assert_equal(got._length, 0)
    assert_equal(got.dict_size(), 2)


def test_string_dictionary_with_empty_entry() raises:
    """A dictionary whose only entry is "" (empty packed payload) copies."""
    var codes: List[Scalar[DType.int32]] = [Int32(0), Int32(0)]
    var dict_values: List[String] = [""]
    var arr = StringDictionaryArray.from_parts(
        PrimitiveArray[DType.int32].from_list(codes),
        StringArray.from_strings(dict_values),
    )
    var col = Column.from_dictionary(arr)
    var got = copy_column_ref(col, 2)
    assert_equal(got.dict_size(), 1)
    var out = got.as_dictionary()
    assert_equal(out.get(0), "")
    assert_equal(out.get(1), "")


def test_numeric_dictionary_int32_codes_keep_identity() raises:
    """An int32-coded numeric dictionary stays numeric with its value dtype."""
    var codes: List[Scalar[DType.int32]] = [
        Int32(2),
        Int32(0),
        Int32(1),
        Int32(0),
    ]
    var vals: List[Int64] = [100, 200, 300]
    var col = Column.from_numeric_dict[DType.int32, DType.int64](
        PrimitiveArray[DType.int32].from_list(codes), vals^
    )
    var got = copy_column_ref(col, 4)
    assert_true(got.is_numeric_dict())
    assert_true(got.dict_value_dtype() == DType.int64)
    assert_equal(got._dict_index_byte_width, 4)
    assert_equal(got.dict_size(), 3)
    assert_equal(got.dict_code_at(0), 2)
    assert_equal(got.dict_code_at(3), 0)
    assert_equal(Int(got.dict_value_i64(got.dict_code_at(0))), 300)
    assert_equal(Int(got.dict_value_i64(got.dict_code_at(1))), 100)
    assert_false(Bool(got._offsets))


def test_numeric_dictionary_int64_codes_use_eight_byte_stride() raises:
    """An int64-coded numeric dictionary window is copied at code width 8."""
    var codes: List[Scalar[DType.int64]] = [
        Int64(1),
        Int64(0),
        Int64(2),
        Int64(1),
    ]
    var vals: List[Int64] = [-5, 6, 7]
    var col = Column.from_numeric_dict[DType.int64, DType.int64](
        PrimitiveArray[DType.int64].from_list(codes), vals^
    ).slice(1, 3)
    var got = copy_column_ref(col, 3)
    assert_equal(got._dict_index_byte_width, 8)
    assert_equal(got._offset, 0)
    assert_equal(got.dict_code_at(0), 0)
    assert_equal(got.dict_code_at(1), 2)
    assert_equal(got.dict_code_at(2), 1)
    assert_equal(Int(got.dict_value_i64(got.dict_code_at(0))), -5)
    assert_equal(Int(got.dict_value_i64(got.dict_code_at(1))), 7)


def test_numeric_dictionary_zero_rows_keeps_dictionary() raises:
    """Zero rows of a numeric dictionary keep its identity and values."""
    var codes: List[Scalar[DType.int32]] = [Int32(0), Int32(1)]
    var vals: List[Int64] = [11, 22]
    var col = Column.from_numeric_dict[DType.int32, DType.int64](
        PrimitiveArray[DType.int32].from_list(codes), vals^
    )
    var got = copy_column_ref(col, 0)
    assert_equal(got._length, 0)
    assert_true(got.is_numeric_dict())
    assert_equal(got.dict_size(), 2)
    assert_equal(Int(got.dict_value_i64(1)), 22)


# ---------------------------------------------------------------------------
# Refusals
# ---------------------------------------------------------------------------


def test_list_column_is_refused_by_name() raises:
    """A child-carrying LIST column raises the named fallthrough error."""
    var lists = List[List[Int]]()
    for i in range(4):
        var inner = List[Int]()
        inner.append(i)
        lists.append(inner^)
    var col = Column.from_list(ListArray.from_int_lists(lists))
    with assert_raises(contains="ArrowFixedWidthFallthrough"):
        var out = copy_column_ref(col, 4)
        _ = out^


def test_list_refusal_names_copy_column_ref_site() raises:
    """The refusal message names `copy_column_ref` as the raising site."""
    var lists = List[List[Int]]()
    var inner = List[Int]()
    inner.append(1)
    lists.append(inner^)
    var col = Column.from_list(ListArray.from_int_lists(lists))
    with assert_raises(contains="copy_column_ref"):
        var out = copy_column_ref(col, 1)
        _ = out^


def test_fixed_size_binary_is_refused() raises:
    """FIXED_SIZE_BINARY has no element byte width, so the copy raises."""
    var buf = OwnedAlignedBuffer(8)
    buf.zero()
    buf.set_length(Int64(8))
    var col = Column.from_fixed_size_binary(buf^, 4, 2)
    var raised = False
    try:
        var out = copy_column_ref(col, 2)
        _ = out^
    except:
        raised = True
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

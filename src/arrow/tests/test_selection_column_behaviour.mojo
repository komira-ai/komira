# =============================================================================
# Behaviour tests for arrow.selection_column: which base columns may be served
# through a selection (numeric dictionary) column, how `make_selection_column`
# binds a code buffer to a base (including a sliced base), and the egress that
# flattens selection columns back to plain columns in a batch and a table.
# =============================================================================

from std.testing import (
    TestSuite,
    assert_equal,
    assert_true,
    assert_false,
    assert_raises,
)

from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.dtype_sentinel import DTYPE_NONE
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema
from arrow.selection_column import (
    batch_carries_selection,
    flatten_selection_batch,
    flatten_selection_table,
    make_selection_column,
    selection_admits,
    selection_index_arrow_type,
    selection_value_dtype,
)
from arrow.table import Table


def _i32_col(values: List[Int]) raises -> Column[HeapRegion]:
    var vals = List[Scalar[DType.int32]]()
    for i in range(len(values)):
        vals.append(Int32(values[i]))
    return Column.from_primitive[DType.int32](
        PrimitiveArray[DType.int32].from_list(vals)
    )


def _i64_col(values: List[Int]) raises -> Column[HeapRegion]:
    var vals = List[Scalar[DType.int64]]()
    for i in range(len(values)):
        vals.append(Int64(values[i]))
    return Column.from_primitive[DType.int64](
        PrimitiveArray[DType.int64].from_list(vals)
    )


def _f64_col(values: List[Float64]) raises -> Column[HeapRegion]:
    var vals = List[Scalar[DType.float64]]()
    for i in range(len(values)):
        vals.append(values[i])
    return Column.from_primitive[DType.float64](
        PrimitiveArray[DType.float64].from_list(vals)
    )


def _f32_col(values: List[Float32]) raises -> Column[HeapRegion]:
    var vals = List[Scalar[DType.float32]]()
    for i in range(len(values)):
        vals.append(values[i])
    return Column.from_primitive[DType.float32](
        PrimitiveArray[DType.float32].from_list(vals)
    )


def _codes32(values: List[Int]) -> SharedAlignedBuffer[HeapRegion]:
    var b = SharedAlignedBuffer[HeapRegion].heap_owned(len(values) * 4)
    b.zero()
    for i in range(len(values)):
        b.write_i32_le_at(i * 4, Int32(values[i]))
    return b^


def _codes64(values: List[Int]) -> SharedAlignedBuffer[HeapRegion]:
    var b = SharedAlignedBuffer[HeapRegion].heap_owned(len(values) * 8)
    b.zero()
    for i in range(len(values)):
        b.write_i64_le_at(i * 8, Int64(values[i]))
    return b^


def _raw_col(
    at: ArrowType, nbytes: Int, length: Int, offset: Int
) -> Column[HeapRegion]:
    """A column of tag `at` over `nbytes` zero bytes, with no validity."""
    var data = SharedAlignedBuffer[HeapRegion].heap_owned(nbytes)
    data.zero()
    return Column[HeapRegion](
        arrow_type=at,
        data=data^,
        offsets=Optional[SharedAlignedBuffer[HeapRegion]](None),
        validity=Optional[Bitmap[HeapRegion]](None),
        length=length,
        null_count=0,
        offset=offset,
    )


def _dict_schema() raises -> Schema:
    return Schema.from_fields_1(Field.dictionary("v", ArrowType.INT32, True))


def _flat_i32_schema() -> Schema:
    return Schema.from_fields_1(Field("v", DType.int32, True))


def _selection_batch(
    base_values: List[Int], codes: List[Int]
) raises -> RecordBatch:
    """A one-column batch whose column selects `codes` out of an Int32 base."""
    var base = _i32_col(base_values)
    var col = make_selection_column(base, _codes32(codes), 4, len(codes))
    return RecordBatch.from_typed_columns_1(_dict_schema(), col^)


def _plain_i32_batch(values: List[Int]) raises -> RecordBatch:
    return RecordBatch.from_typed_columns_1(
        _flat_i32_schema(), _i32_col(values)
    )


# --- selection_value_dtype ---------------------------------------------------


def test_value_dtype_maps_the_four_admitted_tags() raises:
    """INT32, INT64, FLOAT32 and FLOAT64 map to their own DType."""
    assert_true(selection_value_dtype(ArrowType.INT32) == DType.int32)
    assert_true(selection_value_dtype(ArrowType.INT64) == DType.int64)
    assert_true(selection_value_dtype(ArrowType.FLOAT32) == DType.float32)
    assert_true(selection_value_dtype(ArrowType.FLOAT64) == DType.float64)


def test_value_dtype_refuses_every_other_tag() raises:
    """DATE32, STRING and DICTIONARY map to DTYPE_NONE."""
    assert_true(selection_value_dtype(ArrowType.DATE32) == DTYPE_NONE)
    assert_true(selection_value_dtype(ArrowType.STRING) == DTYPE_NONE)
    assert_true(selection_value_dtype(ArrowType.DICTIONARY) == DTYPE_NONE)


# --- selection_index_arrow_type ----------------------------------------------


def test_index_arrow_type_for_four_and_eight_byte_codes() raises:
    """A 4-byte code is INT32 and an 8-byte code is INT64."""
    assert_equal(selection_index_arrow_type(4), ArrowType.INT32)
    assert_equal(selection_index_arrow_type(8), ArrowType.INT64)


def test_index_arrow_type_refuses_other_widths() raises:
    """Any other code width raises and names the width."""
    with assert_raises(
        contains="selection_index_arrow_type: code_byte_width must be 4 or 8,"
        " got 2"
    ):
        _ = selection_index_arrow_type(2)
    with assert_raises(contains="got 0"):
        _ = selection_index_arrow_type(0)


# --- selection_admits --------------------------------------------------------


def test_admits_plain_numeric_bases_of_all_four_tags() raises:
    """Non-nullable INT32, INT64, FLOAT32 and FLOAT64 bases are admitted."""
    var ints: List[Int] = [1, 2, 3]
    var floats64: List[Float64] = [1.0, 2.0]
    var floats32: List[Float32] = [1.0, 2.0]
    assert_true(selection_admits(_i32_col(ints)))
    assert_true(selection_admits(_i64_col(ints)))
    assert_true(selection_admits(_f64_col(floats64)))
    assert_true(selection_admits(_f32_col(floats32)))


def test_admits_empty_base() raises:
    """A zero-row base is admitted."""
    var none: List[Int] = []
    assert_true(selection_admits(_i32_col(none)))


def test_admits_refuses_tag_outside_the_four() raises:
    """A DATE32 base would relabel to INT32 on flatten, so it is refused."""
    assert_false(selection_admits(_raw_col(ArrowType.DATE32, 16, 4, 0)))


def test_admits_refuses_a_base_with_a_validity_bitmap() raises:
    """A nullable base is refused whether or not a null is set."""
    var with_null = PrimitiveArray[DType.int32].allocate_nullable(4)
    with_null._set_null(1)
    assert_false(selection_admits(Column.from_primitive[DType.int32](with_null)))
    var no_null = PrimitiveArray[DType.int32].allocate_nullable(4)
    assert_false(selection_admits(Column.from_primitive[DType.int32](no_null)))


def test_admits_sliced_base() raises:
    """A zero-copy sliced base (offset != 0) is admitted."""
    var ints: List[Int] = [10, 20, 30, 40, 50, 60]
    var sliced = _i32_col(ints).slice(2, 3)
    assert_equal(sliced._offset, 2)
    assert_true(selection_admits(sliced))


def test_admits_checks_the_end_of_the_row_window() raises:
    """The buffer must cover offset + length rows: exact fit passes, one short fails."""
    assert_true(selection_admits(_raw_col(ArrowType.INT32, 16, 3, 1)))
    assert_false(selection_admits(_raw_col(ArrowType.INT32, 12, 3, 1)))
    assert_true(selection_admits(_raw_col(ArrowType.INT64, 16, 1, 1)))
    assert_false(selection_admits(_raw_col(ArrowType.INT64, 8, 1, 1)))
    assert_false(selection_admits(_raw_col(ArrowType.FLOAT64, 16, 3, 0)))


def test_admits_refuses_negative_length_or_offset() raises:
    """A negative length or offset is refused."""
    assert_false(selection_admits(_raw_col(ArrowType.INT32, 16, -1, 0)))
    assert_false(selection_admits(_raw_col(ArrowType.INT32, 16, 2, -1)))


# --- make_selection_column ---------------------------------------------------


def test_make_selection_column_int32_base_int32_codes() raises:
    """out[r] resolves to base[codes[r]] and the column reports a numeric dictionary."""
    var base_values: List[Int] = [10, 20, 30, 40]
    var codes: List[Int] = [3, 0, 0, 2]
    var col = make_selection_column(
        _i32_col(base_values), _codes32(codes), 4, 4
    )
    assert_equal(col.arrow_type, ArrowType.DICTIONARY)
    assert_true(col.is_numeric_dict())
    assert_equal(col.length(), 4)
    assert_equal(col.dict_size(), 4)
    assert_true(col.dict_value_dtype() == DType.int32)
    var want: List[Int] = [40, 10, 10, 30]
    for r in range(4):
        assert_equal(col.dict_code_at(r), codes[r])
        assert_equal(Int(col.dict_value_i64(col.dict_code_at(r))), want[r])


def test_make_selection_column_int64_base_int64_codes() raises:
    """Eight-byte codes over an Int64 base resolve to the selected values."""
    var base_values: List[Int] = [5000000000, 6, 7]
    var codes: List[Int] = [0, 2, 1, 0]
    var col = make_selection_column(
        _i64_col(base_values), _codes64(codes), 8, 4
    )
    assert_true(col.dict_value_dtype() == DType.int64)
    assert_equal(col.dict_size(), 3)
    assert_equal(col.dict_code_at(1), 2)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(0))), 5000000000)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(1))), 7)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(2))), 6)


def test_make_selection_column_float_bases() raises:
    """Float32 and Float64 bases resolve through dict_value_f64."""
    var f64_values: List[Float64] = [0.5, -1.25, 9.0]
    var codes: List[Int] = [2, 1]
    var c64 = make_selection_column(
        _f64_col(f64_values), _codes32(codes), 4, 2
    )
    assert_true(c64.dict_value_dtype() == DType.float64)
    assert_equal(c64.dict_value_f64(c64.dict_code_at(0)), Float64(9.0))
    assert_equal(c64.dict_value_f64(c64.dict_code_at(1)), Float64(-1.25))
    var f32_values: List[Float32] = [1.5, 2.5, 3.5]
    var c32 = make_selection_column(
        _f32_col(f32_values), _codes32(codes), 4, 2
    )
    assert_true(c32.dict_value_dtype() == DType.float32)
    assert_equal(c32.dict_value_f64(c32.dict_code_at(0)), Float64(3.5))
    assert_equal(c32.dict_value_f64(c32.dict_code_at(1)), Float64(2.5))


def test_make_selection_column_over_sliced_base_honours_offset() raises:
    """For a sliced base, code c selects the base's row c, not the buffer's element c."""
    var base_values: List[Int] = [10, 20, 30, 40, 50, 60]
    var sliced = _i32_col(base_values).slice(2, 3)
    var codes: List[Int] = [2, 0, 1]
    var col = make_selection_column(sliced, _codes32(codes), 4, 3)
    assert_equal(col.dict_size(), 3)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(0))), 50)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(1))), 30)
    assert_equal(Int(col.dict_value_i64(col.dict_code_at(2))), 40)


def test_make_selection_column_zero_rows() raises:
    """n_rows == 0 yields an empty selection column even over a larger code buffer."""
    var base_values: List[Int] = [1, 2]
    var codes: List[Int] = [0]
    var col = make_selection_column(
        _i32_col(base_values), _codes32(codes), 4, 0
    )
    assert_true(col.is_numeric_dict())
    assert_equal(col.length(), 0)


def test_make_selection_column_uses_only_the_first_n_rows_of_codes() raises:
    """A code buffer longer than n_rows is accepted and only n_rows codes are exposed."""
    var base_values: List[Int] = [7, 8, 9]
    var codes: List[Int] = [1, 2, 0, 0]
    var col = make_selection_column(
        _i32_col(base_values), _codes32(codes), 4, 2
    )
    assert_equal(col.length(), 2)
    assert_equal(col.dict_code_at(1), 2)


def test_make_selection_column_refuses_bad_code_width() raises:
    """A code width other than 4 or 8 raises naming the width."""
    var base_values: List[Int] = [1, 2]
    var codes: List[Int] = [0, 1]
    with assert_raises(
        contains="make_selection_column: code_byte_width must be 4 or 8, got 3"
    ):
        _ = make_selection_column(_i32_col(base_values), _codes32(codes), 3, 2)


def test_make_selection_column_refuses_short_code_buffer() raises:
    """A code buffer too short for n_rows raises with the byte counts."""
    var base_values: List[Int] = [1, 2, 3]
    var codes: List[Int] = [0, 1]
    with assert_raises(
        contains="make_selection_column: code buffer holds 8 bytes but 3 rows"
        " at 4 bytes each need 12"
    ):
        _ = make_selection_column(_i32_col(base_values), _codes32(codes), 4, 3)


def test_make_selection_column_refuses_negative_row_count() raises:
    """A negative n_rows raises as a code-buffer error."""
    var base_values: List[Int] = [1, 2, 3]
    var codes: List[Int] = [0, 1]
    with assert_raises(contains="make_selection_column: code buffer holds"):
        _ = make_selection_column(_i32_col(base_values), _codes32(codes), 4, -1)


def test_make_selection_column_refuses_inadmissible_base() raises:
    """A DATE32 base and a nullable base each raise the not-admissible error."""
    var codes: List[Int] = [0, 1]
    with assert_raises(contains="is not selection-admissible"):
        _ = make_selection_column(
            _raw_col(ArrowType.DATE32, 16, 4, 0), _codes32(codes), 4, 2
        )
    var nullable = PrimitiveArray[DType.int32].allocate_nullable(4)
    with assert_raises(contains="is not selection-admissible"):
        _ = make_selection_column(
            Column.from_primitive[DType.int32](nullable),
            _codes32(codes),
            4,
            2,
        )


# --- batch_carries_selection -------------------------------------------------


def test_batch_carries_selection_detects_a_selection_column() raises:
    """A batch with a selection column carries one; a plain batch does not."""
    var base_values: List[Int] = [1, 2, 3]
    var codes: List[Int] = [2, 1]
    assert_true(batch_carries_selection(_selection_batch(base_values, codes)))
    assert_false(batch_carries_selection(_plain_i32_batch(base_values)))


def test_batch_carries_selection_is_false_for_zero_columns() raises:
    """A batch with no columns carries no selection."""
    assert_false(batch_carries_selection(RecordBatch()))


# --- flatten_selection_batch -------------------------------------------------


def test_flatten_selection_batch_materialises_selection_column() raises:
    """The flat column holds base[codes[r]] with the base's tag and row count."""
    var base_values: List[Int] = [10, 20, 30, 40]
    var codes: List[Int] = [3, 3, 1, 0, 2]
    var flat = flatten_selection_batch(
        _selection_batch(base_values, codes), _flat_i32_schema()
    )
    assert_equal(flat.num_columns(), 1)
    assert_equal(flat.num_rows(), 5)
    assert_false(flat.column_at(0).is_numeric_dict())
    assert_equal(flat.column_at(0).arrow_type, ArrowType.INT32)
    var pa = flat.column_at(0).as_primitive[DType.int32]()
    var want: List[Int] = [40, 40, 20, 10, 30]
    assert_equal(pa.length, 5)
    for r in range(5):
        assert_equal(pa.get(r), Int32(want[r]))


def test_flatten_selection_batch_over_sliced_base() raises:
    """A selection column over a sliced base flattens to the base's window rows."""
    var base_values: List[Int] = [10, 20, 30, 40, 50, 60]
    var sliced = _i32_col(base_values).slice(3, 3)
    var codes: List[Int] = [0, 2, 1]
    var col = make_selection_column(sliced, _codes32(codes), 4, 3)
    var batch = RecordBatch.from_typed_columns_1(_dict_schema(), col^)
    var flat = flatten_selection_batch(batch, _flat_i32_schema())
    var pa = flat.column_at(0).as_primitive[DType.int32]()
    assert_equal(pa.get(0), Int32(40))
    assert_equal(pa.get(1), Int32(60))
    assert_equal(pa.get(2), Int32(50))


def test_flatten_selection_batch_keeps_plain_columns_and_order() raises:
    """A plain column passes through unchanged beside a flattened selection column."""
    var base_values: List[Int] = [100, 200, 300]
    var base = _i32_col(base_values)
    var codes: List[Int] = [2, 0]
    var sel = make_selection_column(base, _codes32(codes), 4, 2)
    var plain_values: List[Int] = [7, 8]
    var batch = RecordBatch.from_typed_columns_2(
        Schema.from_fields_2(
            Field("a", DType.int64, True),
            Field.dictionary("b", ArrowType.INT32, True),
        ),
        _i64_col(plain_values),
        sel^,
    )
    var flat_schema = Schema.from_fields_2(
        Field("a", DType.int64, True), Field("b", DType.int32, True)
    )
    var flat = flatten_selection_batch(batch, flat_schema)
    assert_equal(flat.num_columns(), 2)
    assert_equal(flat.num_rows(), 2)
    var a = flat.column_at(0).as_primitive[DType.int64]()
    assert_equal(a.get(0), Int64(7))
    assert_equal(a.get(1), Int64(8))
    var b = flat.column_at(1).as_primitive[DType.int32]()
    assert_equal(b.get(0), Int32(300))
    assert_equal(b.get(1), Int32(100))


def test_flatten_selection_batch_of_plain_batch_keeps_values() raises:
    """A batch with no selection column flattens to the same values."""
    var values: List[Int] = [4, 5, 6]
    var flat = flatten_selection_batch(
        _plain_i32_batch(values), _flat_i32_schema()
    )
    assert_equal(flat.num_rows(), 3)
    var pa = flat.column_at(0).as_primitive[DType.int32]()
    assert_equal(pa.get(0), Int32(4))
    assert_equal(pa.get(2), Int32(6))


def test_flatten_selection_batch_refuses_column_count_mismatch() raises:
    """A flat schema with a different column count raises naming both counts."""
    var values: List[Int] = [1, 2]
    var two_cols = Schema.from_fields_2(
        Field("a", DType.int32, True), Field("b", DType.int32, True)
    )
    with assert_raises(
        contains="flatten_selection_batch: batch has 1 columns but the flat"
        " schema declares 2"
    ):
        _ = flatten_selection_batch(_plain_i32_batch(values), two_cols)


def test_flatten_selection_batch_refuses_mislabelled_selection_column() raises:
    """A selection column that resolves to INT32 under an INT64 flat schema raises."""
    var base_values: List[Int] = [1, 2, 3]
    var codes: List[Int] = [1, 2]
    var wrong = Schema.from_fields_1(Field("v", DType.int64, True))
    with assert_raises(
        contains="flatten_selection_batch: column 0 ('v') resolved to"
    ):
        _ = flatten_selection_batch(
            _selection_batch(base_values, codes), wrong
        )


def test_flatten_selection_batch_refuses_mismatched_plain_column() raises:
    """A plain column whose tag differs from the flat schema raises."""
    var values: List[Int] = [1, 2]
    var wrong = Schema.from_fields_1(Field("v", DType.int64, True))
    with assert_raises(
        contains="flatten_selection_batch: column 0 ('v') carries"
    ):
        _ = flatten_selection_batch(_plain_i32_batch(values), wrong)


# --- flatten_selection_table -------------------------------------------------


def test_flatten_selection_table_without_selection_returns_table_untouched() raises:
    """With no selection chunk the table comes back as is, keeping its own schema."""
    var values: List[Int] = [1, 2, 3]
    var other = Schema.from_fields_1(Field("other", DType.int32, True))
    var out = flatten_selection_table(
        Table.from_batch(_plain_i32_batch(values)), other
    )
    assert_equal(out.num_chunks(), 1)
    assert_equal(out.num_rows(), 3)
    assert_equal(out.schema().field_name(0), "v")


def test_flatten_selection_table_with_zero_chunks() raises:
    """An empty table is returned unchanged."""
    var out = flatten_selection_table(Table(), _flat_i32_schema())
    assert_equal(out.num_chunks(), 0)
    assert_equal(out.num_rows(), 0)


def test_flatten_selection_table_flattens_every_chunk_in_order() raises:
    """Each selection chunk is materialised and chunk order and row counts are kept."""
    var base_a: List[Int] = [10, 20, 30]
    var codes_a: List[Int] = [2, 0]
    var base_b: List[Int] = [7, 8]
    var codes_b: List[Int] = [1, 1, 0]
    var chunks = List[RecordBatch]()
    chunks.append(_selection_batch(base_a, codes_a))
    chunks.append(_selection_batch(base_b, codes_b))
    var table = Table.from_chunks(chunks^, _dict_schema())
    assert_equal(table.num_chunks(), 2)
    var out = flatten_selection_table(table^, _flat_i32_schema())
    assert_equal(out.num_chunks(), 2)
    assert_equal(out.num_rows(), 5)
    assert_false(batch_carries_selection(out.chunk(0)))
    assert_false(batch_carries_selection(out.chunk(1)))
    var want: List[Int] = [30, 10, 8, 8, 7]
    for r in range(5):
        assert_equal(out.value_i32(0, r), Int32(want[r]))


def test_flatten_selection_table_single_selection_chunk() raises:
    """A one-chunk selection table flattens to one plain chunk."""
    var base_values: List[Int] = [1, 2, 3]
    var codes: List[Int] = [2, 2, 1]
    var out = flatten_selection_table(
        Table.from_batch(_selection_batch(base_values, codes)),
        _flat_i32_schema(),
    )
    assert_equal(out.num_chunks(), 1)
    assert_equal(out.num_rows(), 3)
    assert_equal(out.value_i32(0, 0), Int32(3))
    assert_equal(out.value_i32(0, 2), Int32(2))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

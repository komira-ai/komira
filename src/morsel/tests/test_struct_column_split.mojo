# A STRUCT column through `split_record_batch`: each morsel holds the same
# window of every field and of the struct's own validity, and a window that
# starts past row 0 reads the rows of the source at that position. Also: a
# struct with no validity bitmap (no NULL row), a STRING field, a struct that
# is itself a window of a longer one (offset past 0), and `struct_window`
# refusing a non-STRUCT column and a wrong number of field windows.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from arrow.struct_array import StructArray
from morsel.morsel import split_record_batch
from morsel.struct_slice import struct_window
from containers.slab import Slab


def _is_null_row(i: Int) -> Bool:
    return i % 3 == 2


def _batch(n: Int) raises -> RecordBatch:
    """`id` (INT64) and `s` STRUCT<a INT64, b INT64>: a = 10 i, b = 100 i;
    rows 2, 5, ... are NULL as a whole."""
    var ids = List[Scalar[DType.int64]]()
    var a = List[Scalar[DType.int64]]()
    var b = List[Scalar[DType.int64]]()
    var valid = List[Bool]()
    for i in range(n):
        ids.append(Scalar[DType.int64](i))
        a.append(Scalar[DType.int64](10 * i))
        b.append(Scalar[DType.int64](100 * i))
        valid.append(not _is_null_row(i))
    var names = List[String]()
    names.append("a")
    names.append("b")
    var s = StructArray.from_columns_2_nullable(
        names,
        Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(a^)),
        Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(b^)),
        valid,
    )
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    var f = Field("s", ArrowType.STRUCT, True)
    f.add_child("a", ArrowType.INT64, True)
    f.add_child("b", ArrowType.INT64, True)
    sb.add_field(f^)
    var builder = RecordBatchBuilder()
    builder.add_column(Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(ids^)))
    builder.add_column(s^.to_column())
    var schema = sb.build()
    return builder.build(schema^)


def test_a_struct_column_splits_into_windows_of_its_fields_and_validity() raises:
    comptime N = 8
    comptime M = 3
    var morsels = split_record_batch(_batch(N), M)
    assert_equal(len(morsels), 3)
    for m in range(3):
        var start = m * M
        var rows = min(M, N - start)
        ref mor = morsels[m]
        assert_equal(mor.num_rows(), rows)
        var st = mor.batch.column_at(1).as_struct()
        assert_equal(len(st), rows)
        for r in range(rows):
            var src = start + r
            assert_equal(st.is_null(r), _is_null_row(src), "validity of source row " + String(src))
            assert_equal(Int(st.child_at(0).as_primitive[DType.int64]().get(r)), 10 * src)
            assert_equal(Int(st.child_at(1).as_primitive[DType.int64]().get(r)), 100 * src)


def test_a_struct_column_in_one_morsel_keeps_every_row() raises:
    comptime N = 5
    var morsels = split_record_batch(_batch(N), 100)
    assert_equal(len(morsels), 1)
    var st = morsels[0].batch.column_at(1).as_struct()
    assert_equal(len(st), N)
    for r in range(N):
        assert_equal(st.is_null(r), _is_null_row(r))
        assert_equal(Int(st.child_at(0).as_primitive[DType.int64]().get(r)), 10 * r)


def _plain_batch(var s_col: Column[HeapRegion], n: Int, first_id: Int) raises -> RecordBatch:
    """`id` = first_id .. first_id + n - 1 beside the STRUCT<a INT64, t STRING>
    column `s_col`."""
    var ids = List[Scalar[DType.int64]]()
    for i in range(n):
        ids.append(Scalar[DType.int64](first_id + i))
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    var f = Field("s", ArrowType.STRUCT, True)
    f.add_child("a", ArrowType.INT64, True)
    f.add_child("t", ArrowType.STRING, True)
    sb.add_field(f^)
    var builder = RecordBatchBuilder()
    builder.add_column(Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(ids^)))
    builder.add_column(s_col^)
    var schema = sb.build()
    return builder.build(schema^)


def _no_null_struct(n: Int) raises -> Column[HeapRegion]:
    """STRUCT<a INT64, t STRING> with no validity bitmap: a = 10 i, t = "r<i>"."""
    var a = List[Scalar[DType.int64]]()
    var t = List[String]()
    for i in range(n):
        a.append(Scalar[DType.int64](10 * i))
        t.append(String("r") + String(i))
    var names = List[String]()
    names.append("a")
    names.append("t")
    var s = StructArray.from_columns_2(
        names,
        Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(a^)),
        Column.from_string(StringArray.from_strings(t)),
    )
    return s^.to_column()


def _assert_rows(ref batch: RecordBatch, first_src: Int, rows: Int) raises:
    var st = batch.column_at(1).as_struct()
    assert_equal(len(st), rows)
    for r in range(rows):
        var src = first_src + r
        assert_true(not st.is_null(r), "row " + String(src) + " is not NULL")
        assert_equal(Int(st.child_at(0).as_primitive[DType.int64]().get(r)), 10 * src)
        assert_equal(st.child_at(1).as_string().get(r), String("r") + String(src))


def test_a_struct_with_no_null_row_and_a_string_field_splits() raises:
    comptime N = 7
    comptime M = 3
    var morsels = split_record_batch(_plain_batch(_no_null_struct(N), N, 0), M)
    assert_equal(len(morsels), 3)
    for m in range(3):
        var rows = min(M, N - m * M)
        ref mor = morsels[m]
        assert_equal(mor.batch.column_at(1).null_count(), 0)
        _assert_rows(mor.batch, m * M, rows)


def test_a_struct_that_is_a_window_of_a_longer_one_splits_at_its_rows() raises:
    comptime N = 9
    comptime SKIP = 2
    var shifted = _no_null_struct(N).share()
    shifted._offset = SKIP
    shifted._length = N - SKIP
    var morsels = split_record_batch(_plain_batch(shifted^, N - SKIP, SKIP), 4)
    assert_equal(len(morsels), 2)
    _assert_rows(morsels[0].batch, SKIP, 4)
    _assert_rows(morsels[1].batch, SKIP + 4, N - SKIP - 4)


def test_struct_window_refuses_a_column_that_is_not_a_struct() raises:
    var ints = List[Scalar[DType.int64]]()
    ints.append(Scalar[DType.int64](1))
    var col = Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(ints^))
    var msg = String("not refused")
    try:
        _ = struct_window(col, 0, 1, Slab[Column[HeapRegion]].create(0))
    except e:
        msg = String(e)
    assert_equal(msg, "struct_window: the column is not a STRUCT column")


def test_struct_window_refuses_a_wrong_number_of_field_windows() raises:
    var col = _no_null_struct(3)
    var msg = String("not refused")
    try:
        _ = struct_window(col, 0, 1, Slab[Column[HeapRegion]].create(1))
    except e:
        msg = String(e)
    assert_equal(msg, "struct_window: 0 windows for a struct of 2 fields")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

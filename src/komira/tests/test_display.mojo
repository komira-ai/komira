"""komira's printer and Result, over tables built by hand.

What it holds:
- the exact text of a table: the rules, the names, the short type names,
  numbers aligned right and the rest left, widths counted in code points, and
  the row count;
- the rows are read across chunks, the first 20 by default, with the footer
  naming the rows left out when there are more, and none when there are not;
- a table with no columns is one line;
- every short type name and which types align right;
- a dictionary-encoded string column reads through its dictionary, under a
  STRING field and under a DICTIONARY one; a large string reads as a string;
  every narrow and unsigned integer type reads at its own width;
- a cell of a type with no reader (a date) is refused by name, and the Result
  keeps its rows, readable through `table()`, with the one fixed line as its
  text.
"""

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.dictionary_array import StringDictionaryArray
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from byte_buffer.heap_region import HeapRegion
from containers.slab import Slab

from komira import Result
from komira._display import cell_text, format_result, is_numeric, type_short_name


def _i64(vals: List[Int]) -> Column[HeapRegion]:
    var arr = PrimitiveArray[DType.int64].allocate(len(vals))
    # SAFETY: the array's own buffer of len(vals) int64 slots; every store is
    # inside it, and `arr` outlives the stores.
    var ptr = arr._typed_ptr_mut()
    for i in range(len(vals)):
        ptr.unsafe_store[width=1](i, Scalar[DType.int64](vals[i]))
    return Column.from_primitive[DType.int64](arr)


def _f64(vals: List[Float64]) -> Column[HeapRegion]:
    var arr = PrimitiveArray[DType.float64].allocate(len(vals))
    # SAFETY: as in _i64, for float64 slots.
    var ptr = arr._typed_ptr_mut()
    for i in range(len(vals)):
        ptr.unsafe_store[width=1](i, vals[i])
    return Column.from_primitive[DType.float64](arr)


def _ints[dtype: DType](vals: List[Int]) -> Column[HeapRegion]:
    var arr = PrimitiveArray[dtype].allocate(len(vals))
    # SAFETY: as in _i64, for `dtype` slots.
    var ptr = arr._typed_ptr_mut()
    for i in range(len(vals)):
        ptr.unsafe_store[width=1](i, Scalar[dtype](vals[i]))
    return Column.from_primitive[dtype](arr)


def _strings(vals: List[String]) raises -> Column[HeapRegion]:
    return Column.from_string(StringArray.from_strings(vals))


def _batch(var names: List[String], var types: List[ArrowType], var columns: List[Column[HeapRegion]]) raises -> RecordBatch:
    var sb = SchemaBuilder()
    for i in range(len(names)):
        sb.add_field(Field(names[i], types[i], True))
    var builder = RecordBatchBuilder()
    while len(columns) != 0:
        builder.add_column(columns.pop(0))
    return builder.build(sb.build())


def _city_batch(var cities: List[String], var trips: List[Int]) raises -> RecordBatch:
    var columns = List[Column[HeapRegion]]()
    columns.append(_strings(cities))
    columns.append(_i64(trips))
    return _batch(["city", "trips"], [ArrowType.STRING, ArrowType.INT64], columns^)


def _table(var batch: RecordBatch) -> Table:
    return Table.from_batch(batch^)


def test_the_exact_table() raises:
    var t = _table(_city_batch(["Lyon", "Saint-Étienne"], [12, 7]))
    assert_equal(
        format_result(t),
        String("+---------------+-------+\n")
        + "| city          | trips |\n"
        + "| str           | i64   |\n"
        + "+---------------+-------+\n"
        + "| Lyon          |    12 |\n"
        + "| Saint-Étienne |     7 |\n"
        + "+---------------+-------+\n"
        + "2 rows",
    )


def test_rows_are_read_across_chunks_and_cut() raises:
    var chunks = Slab[RecordBatch]()
    chunks.append(_city_batch(["a", "b"], [1, 2]))
    chunks.append(_city_batch(["c", "d", "e"], [3, 4, 5]))
    var schema = chunks[0].schema.copy()
    var t = Table.from_chunks(chunks^, schema^)
    var all = format_result(t)
    assert_true(all.endswith("| e    |     5 |\n+------+-------+\n5 rows"), all)
    var cut = format_result(t, max_rows=3)
    assert_true(cut.endswith("| c    |     3 |\n+------+-------+\n5 rows (showing 3, ... 2 more rows)"), cut)
    var none = format_result(t, max_rows=0)
    assert_true(none.endswith("+------+-------+\n+------+-------+\n5 rows (showing 0, ... 5 more rows)"), none)


def test_twenty_rows_are_shown_by_default() raises:
    var cities = List[String]()
    var trips = List[Int]()
    for i in range(25):
        cities.append("c")
        trips.append(i)
    var text = format_result(_table(_city_batch(cities^, trips^)))
    assert_true(text.endswith("| c    |    19 |\n+------+-------+\n25 rows (showing 20, ... 5 more rows)"), text)


def test_a_table_with_no_columns_is_one_line() raises:
    assert_equal(format_result(Table()), "(empty: 0 columns, 0 rows)")


def test_every_short_type_name() raises:
    assert_equal(type_short_name(ArrowType.BOOL), "bool")
    assert_equal(type_short_name(ArrowType.INT8), "i8")
    assert_equal(type_short_name(ArrowType.INT16), "i16")
    assert_equal(type_short_name(ArrowType.INT32), "i32")
    assert_equal(type_short_name(ArrowType.INT64), "i64")
    assert_equal(type_short_name(ArrowType.UINT8), "u8")
    assert_equal(type_short_name(ArrowType.UINT16), "u16")
    assert_equal(type_short_name(ArrowType.UINT32), "u32")
    assert_equal(type_short_name(ArrowType.UINT64), "u64")
    assert_equal(type_short_name(ArrowType.FLOAT16), "f16")
    assert_equal(type_short_name(ArrowType.FLOAT32), "f32")
    assert_equal(type_short_name(ArrowType.FLOAT64), "f64")
    assert_equal(type_short_name(ArrowType.STRING), "str")
    assert_equal(type_short_name(ArrowType.LARGE_STRING), "str")
    assert_equal(type_short_name(ArrowType.BINARY), "bin")
    assert_equal(type_short_name(ArrowType.LARGE_BINARY), "bin")
    assert_equal(type_short_name(ArrowType.DATE32), "date")
    assert_equal(type_short_name(ArrowType.DATE64), "date")
    assert_equal(type_short_name(ArrowType.DICTIONARY), "dict")
    assert_equal(type_short_name(ArrowType.DECIMAL128), "dec128")
    assert_equal(type_short_name(ArrowType.TIMESTAMP_US), "?")


def test_which_types_align_right() raises:
    var right: List[ArrowType] = [
        ArrowType.INT8,
        ArrowType.INT16,
        ArrowType.INT32,
        ArrowType.INT64,
        ArrowType.UINT8,
        ArrowType.UINT16,
        ArrowType.UINT32,
        ArrowType.UINT64,
        ArrowType.FLOAT16,
        ArrowType.FLOAT32,
        ArrowType.FLOAT64,
        ArrowType.DECIMAL128,
    ]
    for at in right:
        assert_true(is_numeric(at), type_short_name(at))
    var left: List[ArrowType] = [ArrowType.BOOL, ArrowType.STRING, ArrowType.DATE32, ArrowType.DICTIONARY]
    for at in left:
        assert_true(not is_numeric(at), type_short_name(at))


def _dict_batch() raises -> RecordBatch:
    var idx = PrimitiveArray[DType.int32].allocate(3)
    # SAFETY: the array's own buffer of 3 int32 slots; every store is inside it.
    var p = idx._typed_ptr_mut()
    p.unsafe_store[width=1](0, Int32(1))
    p.unsafe_store[width=1](1, Int32(0))
    p.unsafe_store[width=1](2, Int32(1))
    var arr = StringDictionaryArray(idx^, StringArray.from_strings(["red", "green"]), 3)
    var columns = List[Column[HeapRegion]]()
    columns.append(Column.from_dictionary(arr))
    return _batch(["c"], [ArrowType.STRING], columns^)


def test_a_dictionary_reads_through_its_dictionary() raises:
    var batch = _dict_batch()
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.DICTIONARY, "build types the field DICTIONARY")
    assert_equal(cell_text(batch, 0, 0), "green")
    assert_equal(cell_text(batch, 0, 1), "red")
    batch.schema._arrow_types[0] = ArrowType.STRING.type_id
    assert_equal(cell_text(batch, 0, 2), "green")


def test_a_large_string_reads_as_a_string() raises:
    var col = Column.from_strings_promoting(["x", "yz"], offset_promote_at=1)
    assert_true(col.arrow_type == ArrowType.LARGE_STRING, "promoted")
    var columns = List[Column[HeapRegion]]()
    columns.append(col^)
    var batch = _batch(["s"], [ArrowType.LARGE_STRING], columns^)
    assert_equal(cell_text(batch, 0, 1), "yz")


def _one_int[dtype: DType](at: ArrowType, value: Int) raises -> String:
    var columns = List[Column[HeapRegion]]()
    columns.append(_ints[dtype]([value]))
    return cell_text(_batch(["n"], [at], columns^), 0, 0)


def test_each_integer_type_reads_at_its_width() raises:
    assert_equal(_one_int[DType.int8](ArrowType.INT8, -8), "-8")
    assert_equal(_one_int[DType.int16](ArrowType.INT16, -3), "-3")
    assert_equal(_one_int[DType.uint8](ArrowType.UINT8, 255), "255")
    assert_equal(_one_int[DType.uint16](ArrowType.UINT16, 65535), "65535")
    assert_equal(_one_int[DType.uint32](ArrowType.UINT32, 4000000000), "4000000000")
    assert_equal(_one_int[DType.uint64](ArrowType.UINT64, 9000000000000000000), "9000000000000000000")


def _dates() raises -> Table:
    """An int32 column under a DATE32 field: a type with no reader."""
    var columns = List[Column[HeapRegion]]()
    columns.append(_ints[DType.int32]([19000, 19001]))
    return _table(_batch(["day"], [ArrowType.DATE32], columns^))


def test_a_type_without_a_reader_is_refused_and_keeps_the_rows() raises:
    var t = _dates()
    var why = String("")
    try:
        _ = format_result(t)
    except e:
        why = String(e)
    assert_equal(why, "a cell of type date cannot be printed yet")
    var result = Result(_dates())
    assert_equal(String(result), "komira: the result could not be printed: a cell of type date cannot be printed yet")
    assert_equal(result.num_rows(), 2)
    assert_equal(result.num_columns(), 1)
    assert_equal(result.table().chunk(0).column_at(0).as_primitive[DType.int32]().get(1), 19001)


def test_a_result_names_its_columns() raises:
    var result = Result(_table(_city_batch(["Lyon"], [3])))
    var names = result.column_names()
    assert_equal(len(names), 2)
    assert_equal(names[0], "city")
    assert_equal(names[1], "trips")
    assert_equal(result.num_rows(), 1)
    assert_equal(result.table().num_chunks(), 1)
    assert_true(String(result).endswith("1 rows"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

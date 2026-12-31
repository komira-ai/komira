# =============================================================================
# lowering_facts over real footers: the facts of a scan, and refused replacements
# =============================================================================
#
# A Parquet file written in the test (1000 rows, row groups of 300; x INT64
# not null = 2i+1, y INT64 nullable, s STRING) is read through one
# `ParquetFooters` and its footer's facts are put into `LoweringInputs`.
#
# What each test proves:
#   * test_the_inputs_hold_the_footer_statistics: the scan facts carry the row
#     count 1000, x's min 1 and max 1999 over all four row groups, and y's null
#     count 100.
#   * test_add_read_parquet_scan_appends_the_footer_facts:
#     `add_read_parquet_scan` of the written file appends one scan whose row
#     count is 1000, the footer's, from one read of the file.
#   * test_add_read_parquet_scan_refuses_a_replaced_file: after the footer was
#     read the file is replaced by a 7-row one; `add_read_parquet_scan` is
#     refused naming the file and saying it was replaced, and adds no scan.
#   * test_add_parquet_scan_refuses_a_replaced_file_itself and
#     test_column_null_count_refuses_a_replaced_file_itself: each function called
#     directly on a file replaced after its footer was cached refuses, naming the
#     file and saying it was replaced (no other call refuses first).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from lowering.lowered_plan import LoweringInputs
from parquet_api.types import CompressionCodec
from parquet_footers.lowering_facts import (
    add_parquet_scan,
    add_read_parquet_scan,
)
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer import write_record_batch_to_parquet_bytes
from plan_expr.scalar_value import ScalarValue
from runtime_paths import test_tmpdir


def _batch(n: Int) raises -> RecordBatch:
    var sb = SchemaBuilder()
    var b = RecordBatchBuilder()
    var x = PrimitiveArray[DType.int64].allocate(n)
    var y = PrimitiveArray[DType.int64].allocate_nullable(n)
    var s = List[String]()
    for i in range(n):
        x.set(i, Int64(2 * i + 1))
        y.set(i, Int64(i % 10))
        if i % 10 == 3:
            y._set_null(i)
        s.append(String("k") + String(i % 4))
    sb.add_field(Field("x", ArrowType.INT64, False))
    b.add_column(Column.from_primitive[DType.int64](x))
    sb.add_field(Field("y", ArrowType.INT64, True))
    b.add_column(Column.from_primitive[DType.int64](y))
    sb.add_field(Field("s", ArrowType.STRING, False))
    b.add_column(Column.from_string(StringArray.from_strings(s)))
    return b.build(sb.build())


def _put(file_name: String, data: List[UInt8]) raises -> String:
    var path = test_tmpdir() + "/" + file_name
    var fh = open(path, "w")
    fh.write_bytes(Span(data))
    fh^.close()
    return path^


def _write_table(file_name: String) raises -> String:
    var bytes = write_record_batch_to_parquet_bytes(
        _batch(1000), CompressionCodec.UNCOMPRESSED, max_rows_per_rg=300
    )
    return _put(file_name, bytes)


def test_the_inputs_hold_the_footer_statistics() raises:
    var path = _write_table("bl_stats.parquet")
    var footers = ParquetFooters()
    var schema = footers.footer_schema(path)
    var inputs = LoweringInputs()
    add_parquet_scan(inputs, footers, path, schema)
    assert_equal(len(inputs.scans), 1)
    ref facts = inputs.scans[0]
    assert_true(Bool(facts.stats))
    ref stats = facts.stats.value()
    assert_equal(stats.row_count, 1000)
    var x = stats.find_column("x")
    assert_true(x >= 0)
    ref xs = stats.column_stats[x]
    assert_true(Bool(xs.min_value))
    assert_true(Bool(xs.max_value))
    assert_true(xs.min_value.value() == ScalarValue.from_int64(1))
    assert_true(xs.max_value.value() == ScalarValue.from_int64(1999))
    var y = stats.find_column("y")
    assert_true(y >= 0)
    assert_true(Bool(stats.column_stats[y].null_count))
    assert_equal(stats.column_stats[y].null_count.value(), 100)
    assert_equal(len(facts.dict_encoded_columns), 0)


def test_add_read_parquet_scan_appends_the_footer_facts() raises:
    var path = _write_table("bl_read_scan.parquet")
    var footers = ParquetFooters()
    var inputs = LoweringInputs()
    add_read_parquet_scan(inputs, footers, path)
    assert_equal(len(inputs.scans), 1)
    assert_true(Bool(inputs.scans[0].stats))
    assert_equal(inputs.scans[0].stats.value().row_count, 1000)
    assert_equal(footers.cache().read_count(), 1)


def test_add_read_parquet_scan_refuses_a_replaced_file() raises:
    var path = _write_table("bl_read_scan_replaced.parquet")
    var footers = ParquetFooters()
    _ = footers.footer_schema(path)
    _ = _put(
        "bl_read_scan_replaced.parquet",
        write_record_batch_to_parquet_bytes(
            _batch(7), CompressionCodec.UNCOMPRESSED
        ),
    )
    var inputs = LoweringInputs()
    with assert_raises(contains="bl_read_scan_replaced.parquet"):
        add_read_parquet_scan(inputs, footers, path)
    with assert_raises(contains="replaced after its footer was read"):
        add_read_parquet_scan(inputs, footers, path)
    assert_equal(len(inputs.scans), 0)


def test_add_parquet_scan_refuses_a_replaced_file_itself() raises:
    # Called directly, with the footer already cached and no other call
    # between the replacement and this one.
    var path = _write_table("bl_direct.parquet")
    var footers = ParquetFooters()
    var schema = footers.footer_schema(path)
    _ = _put("bl_direct.parquet", write_record_batch_to_parquet_bytes(
        _batch(7), CompressionCodec.UNCOMPRESSED
    ))
    var inputs = LoweringInputs()
    with assert_raises(contains="replaced after its footer was read"):
        add_parquet_scan(inputs, footers, path, schema)
    assert_equal(len(inputs.scans), 0)


def test_column_null_count_refuses_a_replaced_file_itself() raises:
    var path = _write_table("bl_nulls_replaced.parquet")
    var footers = ParquetFooters()
    assert_equal(footers.column_null_count(path, "y").value(), 100)
    _ = _put("bl_nulls_replaced.parquet", write_record_batch_to_parquet_bytes(
        _batch(7), CompressionCodec.UNCOMPRESSED
    ))
    with assert_raises(contains="bl_nulls_replaced.parquet"):
        _ = footers.column_null_count(path, "y")
    with assert_raises(contains="replaced after its footer was read"):
        _ = footers.column_null_count(path, "y")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

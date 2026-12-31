# =============================================================================
# Parquet tables of a SQL catalog: registration, schema checks, scan facts
# =============================================================================
#
# Real Parquet files written under `test_tmpdir()`, registered with
# `register_parquet_table`, checked with `check_catalog_table` and
# `check_registered_schema`, and put into `LoweringInputs` with
# `add_catalog_scan` and `add_catalog_table_scan`.
#
# What each test proves:
#   * test_register_a_directory_and_a_hive_tree: a directory registers its files
#     and the table checks file by file; a Hive tree adds its partition columns
#     to the table's schema; a glob that matches nothing registers nothing.
#   * test_a_disagreeing_second_file_is_refused_by_name: a table whose second
#     file was rewritten with another schema is refused naming that file, and a
#     fresh reader names the schema difference.
#   * test_a_scan_of_some_files_of_a_table_checks_and_folds_only_those: a scan
#     of one file of a table gets that file's facts even when another file of
#     the table was replaced; a scan of the replaced file is refused naming it,
#     and an unknown table is refused by name.
#   * test_a_registered_time_zone_that_disagrees_is_refused: a file whose
#     timestamp column is adjusted to UTC against a registered naive column
#     (and the reverse) is refused naming the time zones; the matching
#     registration passes.
#   * test_a_scan_of_a_table_that_is_not_parquet_is_refused: an in-memory table
#     is refused by name by `add_catalog_table_scan` and `add_catalog_scan`,
#     and an unknown table by `add_catalog_scan`.
#   * test_a_scan_of_some_files_refuses_a_registered_schema_that_disagrees: a
#     scan of one file of a table whose registered schema names another first
#     column is refused naming the table, the file and the column, and adds no
#     scan.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from file_binding.read_options import HIVE_PARTITIONING_AUTO
from lowering.lowered_plan import LoweringInputs
from parquet_api.types import CompressionCodec
from parquet_footers.parquet_files import PARQUET_GLOB_NO_MATCH
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir
from sql.sql_catalog import SqlCatalog
from sql_parquet_catalog.catalog_tables import (
    add_catalog_scan,
    add_catalog_table_scan,
    check_catalog_table,
    register_parquet_table,
)

# The shape of a test file's columns.
comptime _NORMAL = 0
comptime _RENAMED = 1
comptime _RETYPED = 2
comptime _NULLABLE_X = 3
comptime _NARROW = 4


def _batch(rows: Int, base: Int, shape: Int = _NORMAL) raises -> RecordBatch:
    """x INT64 (base + i, not null), y INT64 (null where i % 5 == 0), f FLOAT64
    (base + i / 2), s STRING; `shape` changes one column."""
    var sb = SchemaBuilder()
    var b = RecordBatchBuilder()
    var x = PrimitiveArray[DType.int64].allocate(rows)
    if shape == _NULLABLE_X:
        x = PrimitiveArray[DType.int64].allocate_nullable(rows)
    for i in range(rows):
        x.set(i, Int64(base + i))
    sb.add_field(Field("x", ArrowType.INT64, shape == _NULLABLE_X))
    b.add_column(Column.from_primitive[DType.int64](x))
    if shape == _NARROW:
        return b.build(sb.build())
    var y_name = String("z") if shape == _RENAMED else String("y")
    if shape == _RETYPED:
        var yf = PrimitiveArray[DType.float64].allocate_nullable(rows)
        for i in range(rows):
            yf.set(i, Float64(i))
            if i % 5 == 0:
                yf._set_null(i)
        sb.add_field(Field(y_name, ArrowType.FLOAT64, True))
        b.add_column(Column.from_primitive[DType.float64](yf))
    else:
        var y = PrimitiveArray[DType.int64].allocate_nullable(rows)
        for i in range(rows):
            y.set(i, Int64(i))
            if i % 5 == 0:
                y._set_null(i)
        sb.add_field(Field(y_name, ArrowType.INT64, True))
        b.add_column(Column.from_primitive[DType.int64](y))
    var f = PrimitiveArray[DType.float64].allocate(rows)
    var s = List[String]()
    for i in range(rows):
        f.set(i, Float64(base) + Float64(i) / 2.0)
        s.append(String("k") + String(i % 3))
    sb.add_field(Field("f", ArrowType.FLOAT64, False))
    b.add_column(Column.from_primitive[DType.float64](f))
    sb.add_field(Field("s", ArrowType.STRING, False))
    b.add_column(Column.from_string(StringArray.from_strings(s)))
    return b.build(sb.build())


def _put(path: String, data: List[UInt8]) raises:
    var fh = open(path, "w")
    fh.write_bytes(Span(data))
    fh^.close()


def _root(name: String) raises -> String:
    var dir = test_tmpdir() + "/mf_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write(
    dir: String, file_name: String, rows: Int, base: Int, shape: Int = _NORMAL
) raises -> String:
    """Write a test file at `dir/file_name` (creating `dir`); its path."""
    makedirs(dir, exist_ok=True)
    var path = dir + "/" + file_name
    _put(
        path,
        write_record_batch_to_parquet_bytes(
            _batch(rows, base, shape), CompressionCodec.UNCOMPRESSED
        ),
    )
    return path^


def test_register_a_directory_and_a_hive_tree() raises:
    var dir = _root("register")
    _ = _write(dir, "a.parquet", 4, 0)
    _ = _write(dir + "/sub", "b.parquet", 5, 100)
    var footers = ParquetFooters()
    var catalog = SqlCatalog()
    register_parquet_table(catalog, "t", dir, footers)
    var table = catalog.table_of("t")
    assert_equal(len(table.source._parquet.value().paths), 2)
    assert_equal(catalog.schema_of("t").num_columns(), 4)
    check_catalog_table(catalog, "t", footers)
    var inputs = LoweringInputs()
    add_catalog_scan(inputs, catalog, "t", footers)
    assert_equal(inputs.scans[0].stats.value().row_count, 9)

    var tree = _root("register_hive")
    _ = _write(tree + "/p=a", "f.parquet", 2, 0)
    _ = _write(tree + "/p=b", "f.parquet", 3, 10)
    register_parquet_table(catalog, "h", tree, footers)
    var schema = catalog.schema_of("h")
    assert_equal(schema.num_columns(), 5)
    assert_equal(schema.field_name(4), "p")
    assert_true(schema.field_arrow_type(4) == ArrowType.STRING)
    check_catalog_table(catalog, "h", footers)
    var hive_inputs = LoweringInputs()
    add_catalog_scan(hive_inputs, catalog, "h", footers)
    ref hive_stats = hive_inputs.scans[0].stats.value()
    assert_equal(hive_stats.row_count, 5)
    assert_equal(hive_stats.find_column("p"), -1)

    var missing = SqlCatalog()
    with assert_raises(contains=PARQUET_GLOB_NO_MATCH):
        register_parquet_table(missing, "n", dir + "/*.nothing", footers)
    assert_false(missing.has("n"))


def test_a_disagreeing_second_file_is_refused_by_name() raises:
    var dir = _root("second_file")
    _ = _write(dir, "a.parquet", 4, 0)
    var second = _write(dir, "b.parquet", 4, 10)
    var footers = ParquetFooters()
    var catalog = SqlCatalog()
    register_parquet_table(catalog, "t", dir + "/*.parquet", footers)
    check_catalog_table(catalog, "t", footers)
    # Rewritten after registration with another schema (and size).
    _ = _write(dir, "b.parquet", 7, 10, _RENAMED)
    var inputs = LoweringInputs()
    with assert_raises(contains="replaced after its footer was read"):
        add_catalog_scan(inputs, catalog, "t", footers)
    assert_equal(len(inputs.scans), 0)
    with assert_raises(contains=second):
        check_catalog_table(catalog, "t", footers)
    # A reader that has not seen the old file names the schema difference.
    var fresh = ParquetFooters()
    with assert_raises(
        contains="the registered schema does not match '" + second
        + "': column 1 is registered as 'y', the file has 'z'"
    ):
        check_catalog_table(catalog, "t", fresh)
    with assert_raises(contains=second):
        add_catalog_scan(inputs, catalog, "t", fresh)
    assert_equal(len(inputs.scans), 0)


def test_a_scan_of_some_files_of_a_table_checks_and_folds_only_those() raises:
    var dir = _root("subset_scan")
    var a = _write(dir, "a.parquet", 4, 0)
    var b = _write(dir, "b.parquet", 6, 10)
    var footers = ParquetFooters()
    var catalog = SqlCatalog()
    register_parquet_table(catalog, "t", dir + "/*.parquet", footers)
    var only_a = footers.parquet_relation(a, HIVE_PARTITIONING_AUTO)
    var only_b = footers.parquet_relation(b, HIVE_PARTITIONING_AUTO)
    _ = _write(dir, "b.parquet", 7, 10, _RENAMED)
    var inputs = LoweringInputs()
    add_catalog_table_scan(inputs, catalog, "t", footers, only_a)
    assert_equal(len(inputs.scans), 1)
    assert_equal(inputs.scans[0].stats.value().row_count, 4)
    with assert_raises(contains="replaced after its footer was read"):
        add_catalog_table_scan(inputs, catalog, "t", footers, only_b)
    assert_equal(len(inputs.scans), 1)
    with assert_raises(contains="unknown table 'missing'"):
        add_catalog_table_scan(inputs, SqlCatalog(), "missing", footers, only_a)


def _timestamp_file(dir: String, file_name: String, tz: String) raises -> String:
    makedirs(dir, exist_ok=True)
    var sb = SchemaBuilder()
    var b = RecordBatchBuilder()
    var t = PrimitiveArray[DType.int64].allocate_nullable(3)
    for i in range(3):
        t.set(i, Int64(i) * 1_000_000)
    sb.add_field(Field.timestamp("t", ArrowType.TIMESTAMP_US, tz, True))
    b.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](
            t^, ArrowType.TIMESTAMP_US
        )
    )
    var path = dir + "/" + file_name
    _put(
        path,
        write_record_batch_to_parquet_bytes(
            b.build(sb.build()), CompressionCodec.UNCOMPRESSED
        ),
    )
    return path^


def _timestamp_catalog(path: String, tz: String) raises -> SqlCatalog:
    var sb = SchemaBuilder()
    sb.add_field(Field.timestamp("t", ArrowType.TIMESTAMP_US, tz, True))
    var catalog = SqlCatalog()
    catalog.add_parquet("t", path, sb.build())
    return catalog^


def test_a_registered_time_zone_that_disagrees_is_refused() raises:
    var dir = _root("time_zone")
    var utc = _timestamp_file(dir, "utc.parquet", "UTC")
    var naive = _timestamp_file(dir, "naive.parquet", "")
    var footers = ParquetFooters()
    check_catalog_table(_timestamp_catalog(utc, "UTC"), "t", footers)
    check_catalog_table(_timestamp_catalog(naive, ""), "t", footers)
    with assert_raises(
        contains="column 't' is registered with time zone '', the file has 'UTC'"
    ):
        check_catalog_table(_timestamp_catalog(utc, ""), "t", footers)
    with assert_raises(
        contains="column 't' is registered with time zone 'UTC', the file has ''"
    ):
        check_catalog_table(_timestamp_catalog(naive, "UTC"), "t", footers)
    var refused = LoweringInputs()
    with assert_raises(contains="registered with time zone"):
        add_catalog_scan(refused, _timestamp_catalog(utc, ""), "t", footers)
    assert_equal(len(refused.scans), 0)


def test_a_scan_of_a_table_that_is_not_parquet_is_refused() raises:
    var dir = _root("not_parquet")
    var a = _write(dir, "a.parquet", 4, 0)
    var footers = ParquetFooters()
    var only_a = footers.parquet_relation(a, HIVE_PARTITIONING_AUTO)
    var catalog = SqlCatalog()
    catalog.add_in_memory("mem", _batch(3, 0))
    var inputs = LoweringInputs()
    with assert_raises(
        contains="parquet table 'mem': the table is not a Parquet table"
    ):
        add_catalog_table_scan(inputs, catalog, "mem", footers, only_a)
    with assert_raises(
        contains="parquet table 'mem': the table is not a Parquet table"
    ):
        add_catalog_scan(inputs, catalog, "mem", footers)
    with assert_raises(contains="unknown table 'missing'"):
        add_catalog_scan(inputs, catalog, "missing", footers)
    assert_equal(len(inputs.scans), 0)


def test_a_scan_of_some_files_refuses_a_registered_schema_that_disagrees() raises:
    var dir = _root("subset_schema")
    var a = _write(dir, "a.parquet", 4, 0)
    var footers = ParquetFooters()
    var sb = SchemaBuilder()
    sb.add_field(Field("w", ArrowType.INT64, False))
    sb.add_field(Field("y", ArrowType.INT64, True))
    sb.add_field(Field("f", ArrowType.FLOAT64, False))
    sb.add_field(Field("s", ArrowType.STRING, False))
    var catalog = SqlCatalog()
    catalog.add_parquet("t", a, sb.build())
    var only_a = footers.parquet_relation(a, HIVE_PARTITIONING_AUTO)
    var inputs = LoweringInputs()
    with assert_raises(
        contains="parquet table 't': the registered schema does not match '" + a
        + "': column 0 is registered as 'w', the file has 'x'"
    ):
        add_catalog_table_scan(inputs, catalog, "t", footers, only_a)
    assert_equal(len(inputs.scans), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

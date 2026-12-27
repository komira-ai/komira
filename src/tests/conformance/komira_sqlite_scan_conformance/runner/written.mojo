# =============================================================================
# written_writer -- writes the database `komira.db` of the SQLite write
# conformance
# =============================================================================
#
# The program behind the `:komira_written` build action:
#
#   written_writer --out-dir <dir>
#
# writes `<dir>/komira.db` through db_sqlite's SqliteTableWriter: one table `t`
# of four rows, a column for each Arrow type the writer holds, holding the
# values oracle/written.sql gives the pinned DuckDB's `sqlite` extension for
# the same column (row 1 ordinary values, row 2 NULLs, row 3 limits and
# negatives, row 4 zeros and text with a line feed, quotes and a non-ASCII
# letter). The test compares the two files column by column. A failed write
# ends the program with an error, so the build action fails.

from std.math import inf, nan
from std.os import makedirs
from std.sys import argv

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from db_sqlite import SqliteTableWriter, TABLE_WRITE_CREATE


def _flag(name: String) raises -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    raise Error("written_writer: missing " + name + " <value>")


struct _Frame(Movable):
    """The columns added so far, as the batch builder and the schema."""

    var columns: RecordBatchBuilder
    var schema: SchemaBuilder

    def __init__(out self):
        self.columns = RecordBatchBuilder()
        self.schema = SchemaBuilder()

    def ints[
        dtype: DType
    ](mut self, name: String, at: ArrowType, values: List[Int], valid: List[Bool]) raises:
        """A column of `dtype` values (row 2 is NULL when `valid` says so),
        its Arrow type forced to `at`."""
        var b = ColumnBuilder[dtype].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(Scalar[dtype](values[r]))
            else:
                b.append_null()
        var col = b^.materialize()
        col.arrow_type = at
        self.columns.add_column(col^)
        self.schema.add_field(Field(name, at, True))

    def timestamps(
        mut self,
        name: String,
        at: ArrowType,
        values: List[Int64],
        valid: List[Bool],
        zone: String,
    ) raises:
        var b = ColumnBuilder[DType.int64].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(values[r])
            else:
                b.append_null()
        var col = b^.materialize()
        col.arrow_type = at
        self.columns.add_column(col^)
        self.schema.add_field(Field.timestamp(name, at, zone, True))

    def floats[
        dtype: DType
    ](mut self, name: String, values: List[Float64], valid: List[Bool]) raises:
        var b = ColumnBuilder[dtype].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(Scalar[dtype](values[r]))
            else:
                b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.from_dtype(dtype), True))

    def bools(mut self, name: String, values: List[Bool], valid: List[Bool]) raises:
        var b = ColumnBuilder[DType.bool].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(values[r])
            else:
                b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.BOOL, True))

    def strings(
        mut self, name: String, values: List[String], valid: List[Bool]
    ) raises:
        var b = ArrowStringBuilder()
        for r in range(len(values)):
            if valid[r]:
                b.push_bytes(Span(values[r].as_bytes()))
            else:
                b.push_null()
        self.columns.add_column(b^.build())
        self.schema.add_field(Field(name, ArrowType.STRING, True))

    def blobs(
        mut self, name: String, values: List[List[UInt8]], valid: List[Bool]
    ) raises:
        var b = ArrowStringBuilder()
        for r in range(len(values)):
            if valid[r]:
                b.push_bytes(Span(values[r]))
            else:
                b.push_null()
        self.columns.add_column(b^.build_binary())
        self.schema.add_field(Field(name, ArrowType.BINARY, True))

    def decimals(
        mut self,
        name: String,
        precision: Int,
        scale: Int,
        values: List[Int128],
        valid: List[Bool],
    ) raises:
        var arr = Decimal128Array.allocate_nullable(len(values), precision, scale)
        for r in range(len(values)):
            if valid[r]:
                arr.set_i128(r, values[r])
            else:
                arr.set_null(r)
        self.columns.add_column(Column.from_decimal128(arr^))
        self.schema.add_field(Field.decimal128(name, precision, scale, True))


def _batch() raises -> RecordBatch:
    var f = _Frame()
    var v: List[Bool] = [True, False, True, True]
    f.ints[DType.int64]("id", ArrowType.INT64, [1, 2, 3, 4], [True, True, True, True])
    f.bools("c_boolean", [True, False, False, True], v)
    f.ints[DType.int8]("c_tinyint", ArrowType.INT8, [1, 0, -128, 0], v)
    f.ints[DType.int16]("c_smallint", ArrowType.INT16, [2, 0, -32768, 0], v)
    f.ints[DType.int32]("c_integer", ArrowType.INT32, [3, 0, -2147483648, 0], v)
    f.ints[DType.int64]("c_bigint", ArrowType.INT64, [4, 0, -9223372036854775807 - 1, 0], v)
    f.ints[DType.uint8]("c_utinyint", ArrowType.UINT8, [5, 0, 255, 0], v)
    f.ints[DType.uint16]("c_usmallint", ArrowType.UINT16, [6, 0, 65535, 0], v)
    f.ints[DType.uint32]("c_uinteger", ArrowType.UINT32, [7, 0, 4294967295, 0], v)
    f.floats[DType.float32]("c_float", [0.1, 0.0, 1e30, 16777216.0], v)
    f.floats[DType.float64]("c_double", [2.5, 0.0, -0.0, 1e300], v)
    f.decimals("c_decimal", 9, 2, [Int128(-150), 0, 0, Int128(999999999)], v)
    f.strings("c_varchar", ["x", "", "", 'a\n"b\' é'], v)
    var ab: List[UInt8] = [97, 98]
    var none = List[UInt8]()
    var edges: List[UInt8] = [0, 255]
    f.blobs("c_blob", [ab^, none.copy(), none^, edges^], v)
    f.ints[DType.int32]("c_date", ArrowType.DATE32, [20698, 0, -1, -719162], v)
    f.ints[DType.int64]("c_time", ArrowType.TIME64_US, [45296500000, 0, 0, 86399999999], v)
    f.timestamps(
        "c_timestamp",
        ArrowType.TIMESTAMP_US,
        [1788310923250000, 0, -1, -62135596800000000],
        v,
        "",
    )
    f.timestamps(
        "c_timestamptz",
        ArrowType.TIMESTAMP_US,
        [1788310923500000, 0, -62135596800000000, 1788310923000000],
        v,
        "UTC",
    )
    f.floats[DType.float64]("c_double_nan", [nan[DType.float64](), 0.0, 1.5, 0.5], v)
    f.floats[DType.float64]("c_double_inf", [inf[DType.float64](), 0.0, 1.5, 0.5], v)
    f.floats[DType.float64]("c_double_ninf", [-inf[DType.float64](), 0.0, 1.5, 0.5], v)
    var big = Int128(123456789012345678) * Int128(1000000000000) + Int128(901234567890)
    f.decimals("c_decimal_big", 38, 10, [big, 0, Int128(-1), 0], v)
    f.decimals("c_decimal0", 18, 0, [Int128(42), 0, Int128(-7), 0], v)
    f.timestamps(
        "c_timestamp_s", ArrowType.TIMESTAMP_S, [1788310923, 0, -1, 0], v, ""
    )
    f.timestamps(
        "c_timestamp_ms", ArrowType.TIMESTAMP_MS, [1788310923123, 0, -1, 1], v, ""
    )
    f.timestamps(
        "c_timestamp_ns",
        ArrowType.TIMESTAMP_NS,
        [1788310923123456789, 0, -1, 1],
        v,
        "",
    )
    return f.columns.build(f.schema.build())


def main() raises:
    var dir = _flag("--out-dir")
    makedirs(dir, exist_ok=True)
    var batch = _batch()
    var w = SqliteTableWriter.begin(
        dir + "/komira.db", "t", TABLE_WRITE_CREATE, batch.schema.copy(), 5000
    )
    w.append(batch)
    _ = w.commit()

# =============================================================================
# test_empty_batch_offsets -- an empty batch gives each variable-length column
# the offsets buffer of no rows
# =============================================================================
#
# `empty_batch_like` and `empty_batch_like_schema` build the zero-row batch an
# operator answers when no row survives (`sink_collect`, the group sinks) and
# the empty input a projection is run over to learn a segment's output schema
# (`pipeline_exec.real_builder._schema_at`). A column of offsets and payload
# holds one offset for no rows, and its readers read it: a LARGE_STRING column
# made without one is refused by `Column.as_large_string` ("missing offsets
# buffer"), and the schema of a segment of no rows that ends in a projection
# of a LARGE_STRING column (komira.pl's `map_elements` of a `-> str` function
# over an empty Parquet file) could not be derived.
#
# What each test proves:
#   * test_empty_batch_like_schema_gives_each_varlen_column_its_offset: from
#     a schema of STRING, BINARY, LARGE_STRING, LARGE_BINARY and INT64, each
#     varlen column has one offset of 0 at its width (4 bytes, or 8 for the
#     large types) and reads back as no values; the INT64 column has no
#     offsets buffer.
#   * test_empty_batch_like_gives_each_varlen_column_its_offset: the same for
#     the zero-row copy of a batch of those columns.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.schema import Field, RecordBatch, Schema, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from column_kernels.compiler_helpers import (
    empty_batch_like,
    empty_batch_like_schema,
)


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("s", ArrowType.STRING, True))
    sb.add_field(Field("b", ArrowType.BINARY, True))
    sb.add_field(Field("ls", ArrowType.LARGE_STRING, True))
    sb.add_field(Field("lb", ArrowType.LARGE_BINARY, True))
    sb.add_field(Field("n", ArrowType.INT64, False))
    return sb.build()


def _offset_of_no_rows(ref col: Column[HeapRegion], width: Int, what: String) raises:
    ref off = col._offsets
    assert_true(off.__bool__(), what + ": no offsets buffer")
    assert_equal(Int(off.value().len()), width, what + ": the offsets buffer's length")
    if width == 8:
        assert_equal(off.value().get_typed[Int64](0), Int64(0), what + ": the offset")
    else:
        assert_equal(off.value().get_typed[Int32](0), Int32(0), what + ": the offset")


def _check(ref empty: RecordBatch) raises:
    assert_equal(empty.num_rows(), 0)
    assert_equal(empty.num_columns(), 5)
    _offset_of_no_rows(empty.column_at(0), 4, "string")
    _offset_of_no_rows(empty.column_at(1), 4, "binary")
    _offset_of_no_rows(empty.column_at(2), 8, "large_string")
    _offset_of_no_rows(empty.column_at(3), 8, "large_binary")
    assert_false(empty.column_at(4)._offsets.__bool__(), "int64: an offsets buffer")
    assert_equal(len(empty.column_at(0).as_string()), 0)
    assert_equal(len(empty.column_at(1).as_binary()), 0)
    assert_equal(len(empty.column_at(2).as_large_string()), 0)
    assert_equal(len(empty.column_at(3).as_large_binary()), 0)
    assert_equal(empty.schema.field_arrow_type(2), ArrowType.LARGE_STRING)


def test_empty_batch_like_schema_gives_each_varlen_column_its_offset() raises:
    var empty = empty_batch_like_schema(_schema())
    _check(empty)


def test_empty_batch_like_gives_each_varlen_column_its_offset() raises:
    var empty = empty_batch_like(empty_batch_like_schema(_schema()))
    _check(empty)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

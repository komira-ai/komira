# =============================================================================
# selection_column egress: batch_carries_selection, flatten_selection_batch and
# flatten_selection_table.
#
# Holds: a batch is reported as carrying selection only when a column is a
# numeric dictionary; flattening resolves a selection column to the plain
# values of its base and passes a plain column through unchanged; a column
# count mismatch, a resolved tag that differs from the flat schema and a plain
# column whose tag differs from the flat schema each raise by name; a table
# with no selection chunk comes back as it was, and a table with selection
# chunks comes back flat with the chunk order kept.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from std.testing import assert_raises

from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema
from arrow.selection_column import (
    batch_carries_selection,
    flatten_selection_batch,
    flatten_selection_table,
    make_selection_column,
)
from arrow.table import Table


def _i64_col(vals: List[Int64]) raises -> Column[HeapRegion]:
    var a = PrimitiveArray[DType.int64].allocate(len(vals))
    for i in range(len(vals)):
        a.set(i, vals[i])
    return Column.from_primitive[DType.int64](a)


def _codes(vals: List[Int32]) raises -> SharedAlignedBuffer[HeapRegion]:
    var a = PrimitiveArray[DType.int32].allocate(len(vals))
    for i in range(len(vals)):
        a.set(i, vals[i])
    var c = Column.from_primitive[DType.int32](a)
    return c._data.share()


def _sel_schema() raises -> Schema:
    return Schema.from_fields_2(
        Field.dictionary("s", ArrowType.INT32, False),
        Field("p", ArrowType.INT64, False),
    )


def _flat_schema() -> Schema:
    return Schema.from_fields_2(
        Field("s", ArrowType.INT64, False), Field("p", ArrowType.INT64, False)
    )


def _sel_batch(codes: List[Int32]) raises -> RecordBatch:
    """Column s selects from [100, 200, 300]; column p is [1, 2, ...]."""
    var base = _i64_col([Int64(100), 200, 300])
    var sel = make_selection_column(base, _codes(codes), 4, len(codes))
    var plain = List[Int64]()
    for i in range(len(codes)):
        plain.append(Int64(i + 1))
    var b = RecordBatchBuilder.with_capacity(2)
    b.add_column(sel^)
    b.add_column(_i64_col(plain))
    return b.build(_sel_schema())


def _plain_batch(vals: List[Int64]) raises -> RecordBatch:
    var b = RecordBatchBuilder.with_capacity(1)
    b.add_column(_i64_col(vals))
    return b.build(Schema.from_fields_1(Field("p", ArrowType.INT64, False)))


def _col_i64(batch: RecordBatch, c: Int, r: Int) raises -> Int64:
    return batch.column_at(c).as_primitive[DType.int64]().get(r)


def test_carries_selection_only_with_a_numeric_dictionary_column() raises:
    assert_true(batch_carries_selection(_sel_batch([Int32(0), 1])))
    assert_false(batch_carries_selection(_plain_batch([Int64(1), 2])))


def test_flatten_batch_resolves_selection_and_keeps_plain_column() raises:
    var batch = _sel_batch([Int32(2), 0, 0, 1])
    var flat = flatten_selection_batch(batch, _flat_schema())
    assert_false(batch_carries_selection(flat))
    assert_equal(flat.num_rows(), 4)
    assert_equal(flat.column_at(0).arrow_type, ArrowType.INT64)
    var want_s = [Int64(300), 100, 100, 200]
    for r in range(4):
        assert_equal(_col_i64(flat, 0, r), want_s[r])
        assert_equal(_col_i64(flat, 1, r), Int64(r + 1))


def test_flatten_batch_without_selection_is_a_value_identity() raises:
    var batch = _plain_batch([Int64(7), 8, 9])
    var schema = Schema.from_fields_1(Field("p", ArrowType.INT64, False))
    var flat = flatten_selection_batch(batch, schema)
    assert_equal(flat.num_rows(), 3)
    for r in range(3):
        assert_equal(_col_i64(flat, 0, r), Int64(7 + r))


def test_flatten_batch_rejects_column_count_mismatch() raises:
    var batch = _sel_batch([Int32(0)])
    var one = Schema.from_fields_1(Field("s", ArrowType.INT64, False))
    with assert_raises(
        contains=(
            "flatten_selection_batch: batch has 2 columns but the flat schema"
            " declares 1"
        )
    ):
        _ = flatten_selection_batch(batch, one)


def test_flatten_batch_rejects_resolved_tag_the_schema_does_not_declare() raises:
    var batch = _sel_batch([Int32(0)])
    var wrong = Schema.from_fields_2(
        Field("s", ArrowType.FLOAT64, False), Field("p", ArrowType.INT64, False)
    )
    with assert_raises(
        contains="flatten_selection_batch: column 0 ('s') resolved to "
    ):
        _ = flatten_selection_batch(batch, wrong)


def test_flatten_batch_rejects_plain_column_tag_mismatch() raises:
    var batch = _plain_batch([Int64(1)])
    var wrong = Schema.from_fields_1(Field("p", ArrowType.INT32, False))
    with assert_raises(
        contains="flatten_selection_batch: column 0 ('p') carries "
    ):
        _ = flatten_selection_batch(batch, wrong)


def test_flatten_table_without_selection_returns_the_table_as_is() raises:
    var schema = Schema.from_fields_1(Field("p", ArrowType.INT64, False))
    var chunks = List[RecordBatch]()
    chunks.append(_plain_batch([Int64(1), 2]))
    chunks.append(_plain_batch([Int64(3)]))
    var t = Table.from_chunks(chunks^, schema.copy())
    var out = flatten_selection_table(t^, schema)
    assert_equal(out.num_chunks(), 2)
    assert_equal(out.num_rows(), 3)
    assert_equal(_col_i64(out.chunks()[0], 0, 1), Int64(2))
    assert_equal(_col_i64(out.chunks()[1], 0, 0), Int64(3))


def test_flatten_table_flattens_every_chunk_in_order() raises:
    var chunks = List[RecordBatch]()
    chunks.append(_sel_batch([Int32(1), 2]))
    chunks.append(_sel_batch([Int32(0)]))
    var t = Table.from_chunks(chunks^, _sel_schema())
    var out = flatten_selection_table(t^, _flat_schema())
    assert_equal(out.num_chunks(), 2)
    assert_equal(out.num_rows(), 3)
    assert_false(batch_carries_selection(out.chunks()[0]))
    assert_false(batch_carries_selection(out.chunks()[1]))
    assert_equal(_col_i64(out.chunks()[0], 0, 0), Int64(200))
    assert_equal(_col_i64(out.chunks()[0], 0, 1), Int64(300))
    assert_equal(_col_i64(out.chunks()[1], 0, 0), Int64(100))
    assert_equal(out.schema().field_arrow_type(0), ArrowType.INT64)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

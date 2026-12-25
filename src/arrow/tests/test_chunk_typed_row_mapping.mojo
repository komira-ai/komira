# =============================================================================
# test_chunk_typed_row_mapping.mojo -- ChunkTyped[bo, Has_Sel]: the logical row
# count and the logical-to-physical row map, with and without a selection.
# =============================================================================
#
# Without a selection (Has_Sel=False) the chunk covers every row of the view
# and logical row k is physical row k. With a selection (Has_Sel=True) the
# chunk covers exactly the selected rows, in selection order, and logical row k
# is the k-th selected physical row. The factories fix the Has_Sel slot.
# =============================================================================

from std.testing import assert_equal, assert_true, TestSuite

from arrow.batch_view import batch_view_over
from arrow.chunk_typed import (
    ChunkTyped,
    chunk_typed_from_view,
    chunk_typed_from_view_with_sel,
)
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema
from arrow.selection_vector_row import RowSelectionVector


def _five_row_batch() raises -> RecordBatch:
    """Int64 batch [10, 20, 30, 40, 50]."""
    var vals = List[Scalar[DType.int64]]()
    for i in range(5):
        vals.append(Scalar[DType.int64](Int64((i + 1) * 10)))
    var arr = PrimitiveArray[DType.int64].from_list(vals^)
    var schema = Schema.from_fields_1(Field("x", DType.int64, True))
    var col = Column.from_primitive[DType.int64](arr^)
    return RecordBatch.from_typed_columns_1(schema^, col^)


def test_unselected_chunk_covers_every_row_identity_map() raises:
    var batch = _five_row_batch()
    var view = batch_view_over(batch)
    var chunk = chunk_typed_from_view(view)
    assert_equal(chunk.n_rows(), 5)
    for k in range(5):
        assert_equal(chunk.row_index(k), k)
    assert_true(not Bool(chunk.sel))


def test_selected_chunk_covers_only_selected_rows_in_order() raises:
    var batch = _five_row_batch()
    var view = batch_view_over(batch)
    var sel = RowSelectionVector(8)
    sel.append(UInt32(4))
    sel.append(UInt32(1))
    sel.append(UInt32(2))
    var chunk = chunk_typed_from_view_with_sel(view, sel^)
    assert_equal(chunk.n_rows(), 3)
    assert_equal(chunk.row_index(0), 4)
    assert_equal(chunk.row_index(1), 1)
    assert_equal(chunk.row_index(2), 2)
    assert_true(Bool(chunk.sel))


def test_empty_selection_gives_zero_rows() raises:
    var batch = _five_row_batch()
    var view = batch_view_over(batch)
    var sel = RowSelectionVector(8)
    var chunk = chunk_typed_from_view_with_sel(view, sel^)
    assert_equal(chunk.n_rows(), 0)


def test_identity_selection_maps_each_row_to_itself() raises:
    var batch = _five_row_batch()
    var view = batch_view_over(batch)
    var chunk = chunk_typed_from_view_with_sel(
        view, RowSelectionVector.identity_selection(5)
    )
    assert_equal(chunk.n_rows(), 5)
    for k in range(5):
        assert_equal(chunk.row_index(k), k)


def test_generic_constructor_with_selection_matches_factory() raises:
    var batch = _five_row_batch()
    var view = batch_view_over(batch)
    var sel = RowSelectionVector(4)
    sel.append(UInt32(3))
    var chunk = ChunkTyped[origin_of(batch), True](
        view, Optional[RowSelectionVector](sel^)
    )
    assert_equal(chunk.n_rows(), 1)
    assert_equal(chunk.row_index(0), 3)
    assert_equal(chunk.view.n_rows(), 5)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

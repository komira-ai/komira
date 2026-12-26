# =============================================================================
# test_chunk_typed_behaviour.mojo — ChunkTyped[bo, Has_Sel] row mapping
# =============================================================================
#
# `ChunkTyped[bo, Has_Sel]` maps a logical row to a physical row of the wrapped
# BatchView: the identity when `Has_Sel` is False, the selection vector entry
# when it is True. The two free-function factories fix `Has_Sel` statically.
#
# Coverage:
#   1. Has_Sel=False: n_rows is the view's row count, row_index is the identity
#      (first, last, and a zero-row batch), and `sel` is empty.
#   2. Has_Sel=True: n_rows is the selection length, row_index reads the
#      selection (unordered, repeated, first and last entry, empty selection),
#      and `sel` is present.
#   3. The generic constructor builds both specialisations, and `view` reads
#      the underlying column at the mapped physical row.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.batch_view import batch_view_over
from arrow.chunk_typed import (
    ChunkTyped,
    chunk_typed_from_view,
    chunk_typed_from_view_with_sel,
)
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, SchemaBuilder
from arrow.selection_vector_row import RowSelectionVector


def _i64_batch(n: Int) raises -> RecordBatch:
    """Single-column Int64 batch with values [0, 10, 20, ..., 10 * (n - 1)]."""
    var arr = PrimitiveArray[DType.int64].allocate(n)
    for i in range(n):
        arr.set(i, Scalar[DType.int64](Int64(i * 10)))
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, False))
    return RecordBatch.from_columns_1(sb.build(), arr^)


def _sel(cap: Int, rows: List[Int]) -> RowSelectionVector:
    var sel = RowSelectionVector(cap)
    for r in rows:
        sel.append(UInt32(r))
    return sel^


# ---------------------------------------------------------------------------
# Has_Sel = False
# ---------------------------------------------------------------------------


def test_no_sel_n_rows_is_view_row_count() raises:
    """Without a selection, n_rows is the batch's row count."""
    var batch = _i64_batch(12)
    var chunk = chunk_typed_from_view(batch_view_over(batch))
    assert_equal(chunk.n_rows(), 12)


def test_no_sel_row_index_is_identity_through_last_row() raises:
    """Without a selection, row_index(k) is k for the first and last rows."""
    var batch = _i64_batch(5)
    var chunk = chunk_typed_from_view(batch_view_over(batch))
    assert_equal(chunk.row_index(0), 0)
    assert_equal(chunk.row_index(4), 4)


def test_no_sel_has_no_selection_vector() raises:
    """The unselected factory leaves the selection slot empty."""
    var batch = _i64_batch(3)
    var chunk = chunk_typed_from_view(batch_view_over(batch))
    assert_false(Bool(chunk.sel))


def test_no_sel_zero_row_batch() raises:
    """A zero-row batch gives a chunk with no rows."""
    var batch = _i64_batch(0)
    var chunk = chunk_typed_from_view(batch_view_over(batch))
    assert_equal(chunk.n_rows(), 0)


# ---------------------------------------------------------------------------
# Has_Sel = True
# ---------------------------------------------------------------------------


def test_with_sel_n_rows_is_selection_length() raises:
    """With a selection, n_rows is the selection length, not the batch's."""
    var batch = _i64_batch(30)
    var sel = _sel(30, [4, 9, 25])
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    assert_equal(chunk.n_rows(), 3)


def test_with_sel_row_index_reads_selection_in_order() raises:
    """row_index(k) returns the k-th selected physical row, unordered."""
    var batch = _i64_batch(30)
    var sel = _sel(30, [25, 3, 3, 17])
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    assert_equal(chunk.n_rows(), 4)
    assert_equal(chunk.row_index(0), 25)
    assert_equal(chunk.row_index(1), 3)
    assert_equal(chunk.row_index(2), 3)
    assert_equal(chunk.row_index(3), 17)


def test_with_sel_identity_selection_maps_to_itself() raises:
    """An identity selection behaves like the unselected chunk."""
    var batch = _i64_batch(6)
    var sel = RowSelectionVector.identity_selection(6)
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    assert_equal(chunk.n_rows(), 6)
    for k in range(6):
        assert_equal(chunk.row_index(k), k)


def test_with_sel_empty_selection_has_no_rows() raises:
    """An empty selection over a non-empty batch gives n_rows 0."""
    var batch = _i64_batch(8)
    var sel = RowSelectionVector(8)
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    assert_equal(chunk.n_rows(), 0)


def test_with_sel_holds_the_selection_vector() raises:
    """The selected factory stores the vector in the `sel` slot."""
    var batch = _i64_batch(8)
    var sel = _sel(8, [2, 7])
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    assert_true(Bool(chunk.sel))
    assert_equal(chunk.sel.value().len(), 2)
    assert_equal(Int(chunk.sel.value().get(1)), 7)


def test_with_sel_view_reads_mapped_physical_row() raises:
    """The wrapped view reads the column value at the mapped physical row."""
    var batch = _i64_batch(20)
    var sel = _sel(20, [19, 0, 7])
    var chunk = chunk_typed_from_view_with_sel(batch_view_over(batch), sel^)
    var want: List[Int64] = [190, 0, 70]
    for k in range(chunk.n_rows()):
        var phys = chunk.row_index(k)
        assert_equal(chunk.view.col_i64(0).load[1](phys)[0], want[k])


# ---------------------------------------------------------------------------
# Generic constructor
# ---------------------------------------------------------------------------


def _generic_ctor_both[
    o: Origin[mut=False]
](ref [o] batch: RecordBatch) raises:
    var plain = ChunkTyped[o, False](
        batch_view_over(batch), Optional[RowSelectionVector](None)
    )
    assert_equal(plain.n_rows(), 4)
    assert_equal(plain.row_index(3), 3)

    var sel = RowSelectionVector(4)
    sel.append(UInt32(2))
    var picked = ChunkTyped[o, True](
        batch_view_over(batch), Optional[RowSelectionVector](sel^)
    )
    assert_equal(picked.n_rows(), 1)
    assert_equal(picked.row_index(0), 2)


def test_generic_constructor_builds_both_specialisations() raises:
    """The generic constructor yields identity rows (False) and selected rows (True)."""
    var batch = _i64_batch(4)
    _generic_ctor_both(batch)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# list_slice -- the copy slice of a LIST column
# =============================================================================
# `split_record_batch` cuts a resident batch into morsels. A LIST column never
# takes the zero-copy view (`Column.supports_zero_copy_slice` is False for it:
# child offsets do not compose with a parent `_offset`), so it lands in
# `morsel._slice_column`, which sends it here. The window
# [start, start + length) is gathered row by row with the column kernels' take
# (`union_compute._take_column_dispatch`): offsets rebased to 0, the child cut
# to the elements of the window, validity rebased to bit 0, the output at
# `_offset == 0`.
# =============================================================================

from arrow.column import Column
from byte_buffer.heap_region import HeapRegion
from column_kernels.union_compute import _take_column_dispatch


def slice_list(
    col: Column[HeapRegion], start: Int, length: Int
) raises -> Column[HeapRegion]:
    """Rows [start, start + length) of the LIST column `col` as a new column
    that owns its offsets, validity and child."""
    var rows = List[Int](capacity=length)
    for r in range(start, start + length):
        rows.append(r)
    return _take_column_dispatch(col, rows)

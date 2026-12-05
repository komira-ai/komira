# The row window of a STRUCT column, for the copy slice of `split_record_batch`.
#
# A STRUCT column holds no values of its own: its rows are the rows of its
# children, and its validity says which rows are NULL as a whole. A window of
# it is the same window of every child plus the same window of its validity,
# rebased to bit 0 (the invariant of every other column the split produces).

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from byte_buffer.heap_region import HeapRegion
from containers.slab import Slab


def struct_window(
    col: Column[HeapRegion],
    start: Int,
    length: Int,
    var children: Slab[Column[HeapRegion]],
) raises -> Column[HeapRegion]:
    """The rows `[start, start + length)` of the STRUCT column `col`, whose
    fields are `children`: the same window already cut from each child of
    `col`, in order.

    Raises:
        If `col` is not a STRUCT column, or `children` is not one column per
        field.
    """
    if col.arrow_type != ArrowType.STRUCT:
        raise Error("struct_window: the column is not a STRUCT column")
    if len(children) != len(col._children):
        raise Error(
            "struct_window: "
            + String(len(children))
            + " windows for a struct of "
            + String(len(col._children))
            + " fields"
        )
    var out = col.share()
    out._children = children^
    out._length = length
    out._offset = 0
    out._validity = Optional[Bitmap[HeapRegion]](None)
    out._null_count = 0
    if col._validity:
        var bm = Bitmap.create(length)
        Bitmap.copy_bits_into(
            bm, 0, col._validity.value(), col._offset + start, length
        )
        out._null_count = length - bm.popcount()
        out._validity = bm^
    return out^

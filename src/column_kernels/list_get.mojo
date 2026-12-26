# =============================================================================
# list_get -- the 1-based element of each row's list, as a new column
# =============================================================================
#
# `list_get_column(list_col, index_col)` returns, for row `i`, the element of
# list `i` at position `index_col[i]`, with DuckDB's subscript rules:
#   * positions are 1-based; a negative position counts from the end, so -1 is
#     the last element;
#   * position 0, a position past either end, an empty list, a NULL list, a
#     NULL position and a NULL element all give NULL.
#
# List element types served: STRING, BINARY, LARGE_STRING, BOOL and every
# fixed-width primitive or temporal type of 1, 2, 4 or 8 bytes. The output has
# the element's arrow type. Any other element type (DECIMAL, DICTIONARY, a
# nested type, NULL) is refused with a named error.
#
# Position column types: INT8, INT16, INT32, INT64, UINT8, UINT16, UINT32;
# any other type is refused with a named error.
#
# The kernel works in two passes. The first resolves each row to the child
# row it reads (or -1 for a NULL result); the second copies those child rows
# into the output buffers.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.offset_overflow import check_int32_offsets
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from std.memory import unsafe_memset

from .cross_batch_gather import _fixed_elem_size


def _is_var_width(at: ArrowType) -> Bool:
    """Whether `at` is a string-like type with an offsets buffer."""
    return (
        at == ArrowType.STRING
        or at == ArrowType.BINARY
        or at == ArrowType.LARGE_STRING
    )


def _is_supported_element(at: ArrowType) -> Bool:
    """Whether `list_get_column` can read elements of type `at`."""
    return _is_var_width(at) or at == ArrowType.BOOL or _fixed_elem_size(at) > 0


def _is_position_type(at: ArrowType) -> Bool:
    """Whether `at` is an integer type `_index_at` can read."""
    return (
        at == ArrowType.INT64
        or at == ArrowType.INT32
        or at == ArrowType.INT16
        or at == ArrowType.INT8
        or at == ArrowType.UINT32
        or at == ArrowType.UINT16
        or at == ArrowType.UINT8
    )


def _index_at(col: Column[HeapRegion], row: Int) -> Int:
    """The integer position stored at logical row `row` of `col`, honouring
    the column's slice offset. The caller has checked the type with
    `_is_position_type` and that the row is not NULL."""
    var at = col.arrow_type
    var i = col._offset + row
    if at == ArrowType.INT64:
        return Int(col._data.get_typed[Int64](i))
    elif at == ArrowType.INT32:
        return Int(col._data.get_typed[Int32](i))
    elif at == ArrowType.INT16:
        return Int(col._data.get_typed[Int16](i))
    elif at == ArrowType.INT8:
        return Int(col._data.get_typed[Int8](i))
    elif at == ArrowType.UINT32:
        return Int(col._data.get_typed[UInt32](i))
    elif at == ArrowType.UINT16:
        return Int(col._data.get_typed[UInt16](i))
    return Int(col._data.get_typed[UInt8](i))


def _child_row(start: Int, length: Int, position: Int) -> Int:
    """The child row a 1-based `position` selects from the list occupying
    child rows `[start, start + length)`, or -1 when it selects none."""
    var k = -1
    if position > 0:
        k = position - 1
    elif position < 0:
        k = length + position
    if k < 0 or k >= length:
        return -1
    return start + k


def _validity_of(src: List[Int]) raises -> Optional[Bitmap[HeapRegion]]:
    """The output validity: None when every row has an element, else a bitmap
    with the NULL rows (`src[i] < 0`) cleared."""
    var nulls = 0
    for i in range(len(src)):
        if src[i] < 0:
            nulls += 1
    if nulls == 0:
        return None
    var bm = Bitmap.create_all_valid(len(src))
    for i in range(len(src)):
        if src[i] < 0:
            bm.clear(i)
    return bm^


def _null_count_of(src: List[Int]) -> Int:
    var nulls = 0
    for i in range(len(src)):
        if src[i] < 0:
            nulls += 1
    return nulls


def _take_fixed(
    ref child: Column[HeapRegion], src: List[Int], at: ArrowType
) raises -> Column[HeapRegion]:
    """Copy the fixed-width child rows named by `src`; a -1 row is zeroed."""
    var elem = _fixed_elem_size(at)
    var n = len(src)
    var cap = max(n * elem, 1)
    var data_buf = OwnedAlignedBuffer(cap)
    # SAFETY: the pointer is the start of `data_buf`'s own capacity span
    # (origin: `data_buf`, alive for the call), and `cap` is that capacity,
    # so the zeroing writes only bytes the buffer owns.
    unsafe_memset(data_buf.into_span_capacity().unsafe_ptr(), 0, cap)
    for i in range(n):
        if src[i] >= 0:
            var at_byte = (child._offset + src[i]) * elem
            data_buf.copy_from_view_at(
                i * elem, child._data.view_range_ro(at_byte, elem)
            )
    data_buf.set_length(Int64(n * elem))
    return Column[HeapRegion](
        arrow_type=at,
        data=data_buf^,
        offsets=None,
        validity=_validity_of(src),
        length=n,
        null_count=_null_count_of(src),
        offset=0,
    )


def _take_bool(
    ref child: Column[HeapRegion], src: List[Int]
) raises -> Column[HeapRegion]:
    """Copy the BOOL child rows named by `src` into a bit-packed column."""
    var n = len(src)
    var nbytes = max((n + 7) >> 3, 1)
    var data_buf = OwnedAlignedBuffer(nbytes)
    # SAFETY: the pointer is the start of `data_buf`'s own capacity span
    # (origin: `data_buf`, alive for the call), and `nbytes` is that
    # capacity, so the zeroing writes only bytes the buffer owns.
    unsafe_memset(data_buf.into_span_capacity().unsafe_ptr(), 0, nbytes)
    for i in range(n):
        if src[i] >= 0:
            var row = child._offset + src[i]
            var byte = child._data.read_u8_at(row >> 3)
            if (byte >> UInt8(row & 7)) & UInt8(1) == UInt8(1):
                var dst = i >> 3
                data_buf.set_typed[UInt8](
                    dst,
                    data_buf.get_typed[UInt8](dst) | (UInt8(1) << UInt8(i & 7)),
                )
    data_buf.set_length(Int64((n + 7) >> 3))
    return Column[HeapRegion](
        arrow_type=ArrowType.BOOL,
        data=data_buf^,
        offsets=None,
        validity=_validity_of(src),
        length=n,
        null_count=_null_count_of(src),
        offset=0,
    )


def _span_at(
    ref child: Column[HeapRegion], row: Int, wide: Bool
) -> Tuple[Int, Int]:
    """The `(start, end)` byte span of child string row `row`."""
    ref offs = child._offsets.value()
    if wide:
        return (
            Int(offs.get_typed[Int64](row)),
            Int(offs.get_typed[Int64](row + 1)),
        )
    return (
        Int(offs.get_typed[Int32](row)),
        Int(offs.get_typed[Int32](row + 1)),
    )


def _take_var(
    ref child: Column[HeapRegion], src: List[Int], at: ArrowType
) raises -> Column[HeapRegion]:
    """Copy the STRING / BINARY / LARGE_STRING child rows named by `src`; a -1
    row is an empty string."""
    if not child._offsets:
        raise Error("list_get: the list's string items have no offsets buffer")
    var wide = at == ArrowType.LARGE_STRING
    var width = 8 if wide else 4
    var n = len(src)
    var total = 0
    for i in range(n):
        if src[i] >= 0:
            var span = _span_at(child, child._offset + src[i], wide)
            total += span[1] - span[0]
    if not wide:
        check_int32_offsets("list_get", total, n)
    var offsets_buf = OwnedAlignedBuffer((n + 1) * width)
    offsets_buf.set_length(Int64((n + 1) * width))
    var data_buf = OwnedAlignedBuffer(max(total, 1))
    data_buf.set_length(Int64(total))
    var cursor = 0
    if wide:
        offsets_buf.set_typed[Int64](0, Int64(0))
    else:
        offsets_buf.set_typed[Int32](0, Int32(0))
    for i in range(n):
        if src[i] >= 0:
            var span = _span_at(child, child._offset + src[i], wide)
            var len_i = span[1] - span[0]
            if len_i > 0:
                data_buf.copy_from_view_at(
                    cursor, child._data.view_range_ro(span[0], len_i)
                )
            cursor += len_i
        if wide:
            offsets_buf.set_typed[Int64](i + 1, Int64(cursor))
        else:
            offsets_buf.set_typed[Int32](i + 1, Int32(cursor))
    return Column[HeapRegion](
        arrow_type=at,
        data=data_buf^,
        offsets=offsets_buf^,
        validity=_validity_of(src),
        length=n,
        null_count=_null_count_of(src),
        offset=0,
    )


def list_get_column(
    list_col: Column[HeapRegion], index_col: Column[HeapRegion]
) raises -> Column[HeapRegion]:
    """Row `i` of the result is element `index_col[i]` (1-based, negative from
    the end) of list `i`; NULL when the list, the position or the element is
    NULL, the list is empty, or the position is 0 or past either end.

    Args:
        list_col: A LIST column with one flat item child.
        index_col: An integer column with one position per list row.

    Returns:
        A column of the list's item type with `list_col.length()` rows.

    Raises:
        If `list_col` is not a LIST column, the item type is not served, the
        position column is not an integer type or the lengths differ.
    """
    if list_col.arrow_type != ArrowType.LIST or list_col.num_children() != 1:
        raise Error(
            "list_get: the first argument must be a LIST column with one item"
            " child, got "
            + String(list_col.arrow_type)
        )
    ref child = list_col.child_at(0)
    var et = child.arrow_type
    if not _is_supported_element(et):
        raise Error(
            "list_get: list element type " + String(et) + " is not supported"
        )
    if not _is_position_type(index_col.arrow_type):
        raise Error(
            "list_get: the position column must be INT8, INT16, INT32, INT64,"
            " UINT8, UINT16 or UINT32, got "
            + String(index_col.arrow_type)
        )
    var n = list_col.length()
    if index_col.length() != n:
        raise Error(
            "list_get: the position column has "
            + String(index_col.length())
            + " rows, the list column has "
            + String(n)
        )
    if not list_col._offsets:
        raise Error("list_get: the LIST column has no offsets buffer")
    var src = List[Int](capacity=n)
    for i in range(n):
        if list_col.is_null_at(i) or index_col.is_null_at(i):
            src.append(-1)
            continue
        var row = list_col._offset + i
        var start = Int(list_col._offsets.value().get_typed[Int32](row))
        var end = Int(list_col._offsets.value().get_typed[Int32](row + 1))
        var k = _child_row(start, end - start, _index_at(index_col, i))
        if k >= 0 and child.is_null_at(k):
            k = -1
        src.append(k)
    if _is_var_width(et):
        return _take_var(child, src, et)
    if et == ArrowType.BOOL:
        return _take_bool(child, src)
    return _take_fixed(child, src, et)

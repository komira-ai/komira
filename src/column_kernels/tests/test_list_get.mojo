# =============================================================================
# list_get_column: the 1-based element of each row's list
# =============================================================================
#
# Cases: positions 1, k, -1, -len, 0, len+1 and -(len+1) over STRING items; a
# NULL list, a NULL position, a NULL element and an empty list each giving
# NULL; a per-row position column; no rows; an INT64, a BOOL, a FLOAT64, a
# DATE32, a TIMESTAMP_US, an INT8 and a LARGE_STRING / BINARY item type; every
# integer position type; a sliced position column and a sliced item column;
# and the refused item types,
# position types, lengths and non-LIST input.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.large_string_array import LargeStringArray
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from column_kernels.list_get import list_get_column


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _strs(*items: String) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(s)
    return out^


def _string_lists_col(lists: List[List[String]], valid: List[Bool]) raises -> Column[HeapRegion]:
    return Column.from_list(ListArray.from_string_lists(lists, valid))


def _wrap_list(
    var child: Column[HeapRegion], ends: List[Int], valid: List[Bool]
) raises -> Column[HeapRegion]:
    """A LIST column over `child`; `ends[i]` is the end offset of list i."""
    var n = len(ends)
    var offs = OwnedAlignedBuffer((n + 1) * 4)
    offs.set_typed[Int32](0, Int32(0))
    for i in range(n):
        offs.set_typed[Int32](i + 1, Int32(ends[i]))
    offs.set_length(Int64((n + 1) * 4))
    var bm = Bitmap.create_all_valid(n)
    var nulls = 0
    for i in range(n):
        if not valid[i]:
            bm.clear(i)
            nulls += 1
    var validity = Optional[Bitmap[HeapRegion]](None)
    if nulls > 0:
        validity = bm^
    return Column.from_list(
        ListArray[HeapRegion](offs^, child^, validity^, n, nulls)
    )


def _all_valid(n: Int) -> List[Bool]:
    var v = List[Bool]()
    for _ in range(n):
        v.append(True)
    return v^


def _i64_idx(vals: List[Int], valid: List[Bool]) raises -> Column[HeapRegion]:
    var arr = PrimitiveArray[DType.int64].from_list(_as_scalars[DType.int64](vals))
    return _with_validity(Column.from_primitive[DType.int64](arr), valid)


def _as_scalars[dt: DType](vals: List[Int]) -> List[Scalar[dt]]:
    var out = List[Scalar[dt]]()
    for v in vals:
        out.append(Scalar[dt](v))
    return out^


def _with_validity(
    var col: Column[HeapRegion], valid: List[Bool]
) raises -> Column[HeapRegion]:
    var bm = Bitmap.create_all_valid(len(valid))
    var nulls = 0
    for i in range(len(valid)):
        if not valid[i]:
            bm.clear(i)
            nulls += 1
    if nulls > 0:
        col._validity = Optional[Bitmap[HeapRegion]](bm^)
        col._null_count = nulls
    return col^


def _typed_idx[dt: DType](vals: List[Int]) raises -> Column[HeapRegion]:
    var arr = PrimitiveArray[dt].from_list(_as_scalars[dt](vals))
    return Column.from_primitive[dt](arr)


def _expect_str(col: Column[HeapRegion], row: Int, want: String) raises:
    assert_false(col.is_null_at(row))
    assert_equal(col.as_string().get(row), want)


def _bool_col(vals: List[Bool]) raises -> Column[HeapRegion]:
    var ba = BooleanArray.allocate(len(vals))
    for i in range(len(vals)):
        ba.set(i, vals[i])
    return Column.from_boolean(ba^)


def _nine_bools() raises -> Column[HeapRegion]:
    return _bool_col([True, False, True, True, False, False, True, False, True])


def _first_error(list_col: Column[HeapRegion], idx: Column[HeapRegion]) -> String:
    try:
        _ = list_get_column(list_col, idx)
    except e:
        return String(e)
    return String("")


def _letters() raises -> Column[HeapRegion]:
    """Rows: [a,b,c], [d], [], NULL, [e,f]."""
    var lists = List[List[String]]()
    lists.append(_strs("a", "b", "c"))
    lists.append(_strs("d"))
    lists.append(List[String]())
    lists.append(List[String]())
    lists.append(_strs("e", "f"))
    var valid = _all_valid(5)
    valid[3] = False
    return _string_lists_col(lists, valid)


# -----------------------------------------------------------------------------
# STRING items: positions
# -----------------------------------------------------------------------------


def test_positive_and_negative_positions_pick_one_based_elements() raises:
    """Position 1 is the first element, k the k-th, -1 the last and -len the
    first, over lists of different lengths."""
    var lists = List[List[String]]()
    lists.append(_strs("a", "b", "c"))
    lists.append(_strs("d", "e", "f"))
    lists.append(_strs("g", "h", "i"))
    lists.append(_strs("j", "k", "l"))
    var idx = _i64_idx([1, 2, -1, -3], _all_valid(4))
    var out = list_get_column(_string_lists_col(lists, _all_valid(4)), idx)
    assert_true(out.arrow_type == ArrowType.STRING)
    assert_equal(out.length(), 4)
    assert_equal(out.null_count(), 0)
    _expect_str(out, 0, "a")
    _expect_str(out, 1, "e")
    _expect_str(out, 2, "i")
    _expect_str(out, 3, "j")


def test_zero_and_out_of_range_positions_give_null() raises:
    """Position 0, len+1 and -(len+1) give NULL rows and the null count
    matches."""
    var lists = List[List[String]]()
    for _ in range(3):
        lists.append(_strs("a", "b"))
    var idx = _i64_idx([0, 3, -3], _all_valid(3))
    var out = list_get_column(_string_lists_col(lists, _all_valid(3)), idx)
    assert_equal(out.length(), 3)
    assert_equal(out.null_count(), 3)
    for i in range(3):
        assert_true(out.is_null_at(i))


def test_null_list_null_index_null_element_and_empty_list_give_null() raises:
    """A NULL list, a NULL position and an empty list each give a NULL row; the
    rows around them keep their values."""
    var lists = _letters()
    var idx = _i64_idx([1, 1, 1, 1, 1], _all_valid(5))
    var out = list_get_column(lists, idx)
    _expect_str(out, 0, "a")
    _expect_str(out, 1, "d")
    assert_true(out.is_null_at(2))
    assert_true(out.is_null_at(3))
    _expect_str(out, 4, "e")
    assert_equal(out.null_count(), 2)
    var valid = _all_valid(5)
    valid[0] = False
    var out2 = list_get_column(_letters(), _i64_idx([1, 1, 1, 1, 2], valid))
    assert_true(out2.is_null_at(0))
    _expect_str(out2, 1, "d")
    _expect_str(out2, 4, "f")
    assert_equal(out2.null_count(), 3)


def test_null_element_gives_null() raises:
    """A NULL item inside a list gives a NULL row, and the neighbouring items
    are still read."""
    var child_arr = StringArray.from_strings(_strs("x", "", "z"))
    var child = Column.from_string(child_arr^)
    var child_v = _with_validity(child^, [True, False, True])
    var lists = _wrap_list(child_v^, [3], _all_valid(1))
    var out = list_get_column(lists, _i64_idx([2], _all_valid(1)))
    assert_true(out.is_null_at(0))
    assert_equal(out.null_count(), 1)
    var lists2 = _wrap_list(
        _with_validity(Column.from_string(StringArray.from_strings(_strs("x", "", "z"))), [True, False, True]),
        [3],
        _all_valid(1),
    )
    var out2 = list_get_column(lists2, _i64_idx([-1], _all_valid(1)))
    _expect_str(out2, 0, "z")


def test_per_row_positions_and_empty_strings() raises:
    """Each row reads its own position, and an empty-string item comes back as
    an empty non-NULL string."""
    var lists = List[List[String]]()
    lists.append(_strs("", "q"))
    lists.append(_strs("p", "r", "s"))
    var idx = _i64_idx([1, 3], _all_valid(2))
    var out = list_get_column(_string_lists_col(lists, _all_valid(2)), idx)
    _expect_str(out, 0, "")
    _expect_str(out, 1, "s")


def test_no_rows_gives_well_formed_empty_column() raises:
    """Zero rows give a zero-length STRING column whose offsets hold the single
    leading zero."""
    var lists = _string_lists_col(List[List[String]](), List[Bool]())
    var out = list_get_column(lists, _i64_idx(List[Int](), List[Bool]()))
    assert_equal(out.length(), 0)
    assert_equal(out.null_count(), 0)
    assert_true(out.arrow_type == ArrowType.STRING)
    assert_equal(out._offsets.value().get_typed[Int32](0), Int32(0))


# -----------------------------------------------------------------------------
# Other item types
# -----------------------------------------------------------------------------


def test_int64_items_with_null_rows() raises:
    """INT64 items are copied with their type; NULL rows have NULL validity."""
    var child = Column.from_primitive[DType.int64](
        PrimitiveArray[DType.int64].from_list(_as_scalars[DType.int64]([10, 20, 30, 40]))
    )
    var lists = _wrap_list(child^, [3, 3, 4], _all_valid(3))
    var out = list_get_column(lists, _i64_idx([-1, 1, 1], _all_valid(3)))
    assert_true(out.arrow_type == ArrowType.INT64)
    assert_equal(out.length(), 3)
    assert_equal(out.null_count(), 1)
    assert_equal(out.as_primitive[DType.int64]().get(0), Int64(30))
    assert_true(out.is_null_at(1))
    assert_equal(out.as_primitive[DType.int64]().get(2), Int64(40))


def test_narrow_and_temporal_items_keep_their_arrow_type() raises:
    """INT8, FLOAT64, DATE32 and TIMESTAMP_US items come back with the item
    column's own arrow type and value."""
    var c8 = Column.from_primitive[DType.int8](
        PrimitiveArray[DType.int8].from_list(_as_scalars[DType.int8]([5, 6]))
    )
    var o8 = list_get_column(_wrap_list(c8^, [2], _all_valid(1)), _i64_idx([2], _all_valid(1)))
    assert_true(o8.arrow_type == ArrowType.INT8)
    assert_equal(o8.as_primitive[DType.int8]().get(0), Int8(6))

    var f = List[Float64]()
    f.append(1.5)
    f.append(2.5)
    var cf = Column.from_primitive[DType.float64](PrimitiveArray[DType.float64].from_list(f))
    var of = list_get_column(_wrap_list(cf^, [2], _all_valid(1)), _i64_idx([1], _all_valid(1)))
    assert_true(of.arrow_type == ArrowType.FLOAT64)
    assert_equal(of.as_primitive[DType.float64]().get(0), 1.5)

    var cd = Column.from_primitive_with_arrow_type[DType.int32](
        PrimitiveArray[DType.int32].from_list(_as_scalars[DType.int32]([100, 200])),
        ArrowType.DATE32,
    )
    var od = list_get_column(_wrap_list(cd^, [2], _all_valid(1)), _i64_idx([-1], _all_valid(1)))
    assert_true(od.arrow_type == ArrowType.DATE32)
    assert_equal(od.as_primitive[DType.int32]().get(0), Int32(200))

    var ct = Column.from_primitive_with_arrow_type[DType.int64](
        PrimitiveArray[DType.int64].from_list(_as_scalars[DType.int64]([7, 8])),
        ArrowType.TIMESTAMP_US,
    )
    var ot = list_get_column(_wrap_list(ct^, [2], _all_valid(1)), _i64_idx([2], _all_valid(1)))
    assert_true(ot.arrow_type == ArrowType.TIMESTAMP_US)
    assert_equal(ot.as_primitive[DType.int64]().get(0), Int64(8))


def test_bool_items() raises:
    """BOOL items are bit-packed: true and false are read at their positions,
    and a NULL row stays NULL."""
    var lists = _wrap_list(_nine_bools(), [3, 9], _all_valid(2))
    var out = list_get_column(lists, _i64_idx([1, -1], _all_valid(2)))
    assert_true(out.arrow_type == ArrowType.BOOL)
    assert_equal(out.length(), 2)
    assert_true(out.as_boolean().get(0))
    assert_true(out.as_boolean().get(1))
    var lists2 = _wrap_list(
        _nine_bools(),
        [3, 9],
        _all_valid(2),
    )
    var out2 = list_get_column(lists2, _i64_idx([2, 0], _all_valid(2)))
    assert_false(out2.as_boolean().get(0))
    assert_true(out2.is_null_at(1))
    assert_equal(out2.null_count(), 1)


def test_large_string_and_binary_items() raises:
    """LARGE_STRING items keep their 8-byte offsets and BINARY items their
    type."""
    var ls = Column.from_large_string(
        LargeStringArray.from_strings(_strs("aa", "b", "ccc"))
    )
    var o1 = list_get_column(
        _wrap_list(ls^, [2, 3], _all_valid(2)),
        _i64_idx([2, 1], _all_valid(2)),
    )
    assert_true(o1.arrow_type == ArrowType.LARGE_STRING)
    assert_equal(o1._offsets.value().get_typed[Int64](1), Int64(1))
    assert_equal(o1._offsets.value().get_typed[Int64](2), Int64(4))
    assert_equal(o1._data.read_u8_at(0), UInt8(ord("b")))
    assert_equal(o1._data.read_u8_at(1), UInt8(ord("c")))
    var bin = Column.from_string(StringArray.from_strings(_strs("xy", "z")))
    bin.arrow_type = ArrowType.BINARY
    var o2 = list_get_column(
        _wrap_list(bin^, [2], _all_valid(1)),
        _i64_idx([-2], _all_valid(1)),
    )
    assert_true(o2.arrow_type == ArrowType.BINARY)
    assert_equal(o2._data.read_u8_at(0), UInt8(ord("x")))


# -----------------------------------------------------------------------------
# Position column types and slicing
# -----------------------------------------------------------------------------


def _third_via[dt: DType](vals: List[Int]) raises -> String:
    var lists = List[List[String]]()
    lists.append(_strs("a", "b", "c"))
    lists.append(_strs("d", "e", "f"))
    var out = list_get_column(
        _string_lists_col(lists, _all_valid(2)), _typed_idx[dt](vals)
    )
    return out.as_string().get(0) + out.as_string().get(1)


def test_every_integer_position_type_is_read() raises:
    """INT8, INT16, INT32, INT64, UINT8, UINT16 and UINT32 position columns
    each select the same elements."""
    assert_equal(_third_via[DType.int8]([3, -1]), "cf")
    assert_equal(_third_via[DType.int16]([3, -1]), "cf")
    assert_equal(_third_via[DType.int32]([3, -1]), "cf")
    assert_equal(_third_via[DType.int64]([3, -1]), "cf")
    assert_equal(_third_via[DType.uint8]([3, 1]), "cd")
    assert_equal(_third_via[DType.uint16]([3, 1]), "cd")
    assert_equal(_third_via[DType.uint32]([3, 1]), "cd")


def test_sliced_position_column_reads_from_its_offset() raises:
    """A zero-copy slice of the position column is read from its own start, not
    from the start of the shared buffer."""
    var base = _i64_idx([9, 2, 3, 9], _all_valid(4))
    var sliced = base.slice(1, 2)
    var lists = List[List[String]]()
    lists.append(_strs("a", "b", "c"))
    lists.append(_strs("d", "e", "f"))
    var out = list_get_column(_string_lists_col(lists, _all_valid(2)), sliced)
    _expect_str(out, 0, "b")
    _expect_str(out, 1, "f")


def test_sliced_item_column_reads_from_its_offset() raises:
    """A zero-copy slice of the item column is read from its own start, values
    and validity both: the lists index the slice's rows, not the shared
    buffer's."""
    var base = _with_validity(
        Column.from_primitive[DType.int64](
            PrimitiveArray[DType.int64].from_list(
                _as_scalars[DType.int64]([9, 1, 2, 3])
            )
        ),
        [True, True, True, False],
    )
    var items = base.slice(1, 3)
    var lists = _wrap_list(items^, [2, 3], _all_valid(2))
    var out = list_get_column(lists, _i64_idx([2, 1], _all_valid(2)))
    assert_equal(out.as_primitive[DType.int64]().get(0), Int64(2))
    assert_true(out.is_null_at(1))
    assert_equal(out.null_count(), 1)
    var first = list_get_column(lists, _i64_idx([1, -1], _all_valid(2)))
    assert_equal(first.as_primitive[DType.int64]().get(0), Int64(1))
    assert_true(first.is_null_at(1))


# -----------------------------------------------------------------------------
# Refusals
# -----------------------------------------------------------------------------


def _retyped_items(at: ArrowType) raises -> Column[HeapRegion]:
    var child = Column.from_primitive[DType.int64](
        PrimitiveArray[DType.int64].from_list(_as_scalars[DType.int64]([1, 2]))
    )
    child.arrow_type = at
    return _wrap_list(child^, [2], _all_valid(1))


def test_unsupported_item_types_are_refused_by_name() raises:
    """DECIMAL128, DICTIONARY, LIST, STRUCT and NULL items raise an error that
    names the element type."""
    var idx = _i64_idx([1], _all_valid(1))
    var types: List[ArrowType] = [
        ArrowType.DECIMAL128,
        ArrowType.DICTIONARY,
        ArrowType.LIST,
        ArrowType.STRUCT,
        ArrowType.NULL,
    ]
    for t in types:
        assert_equal(
            _first_error(_retyped_items(t), idx),
            "list_get: list element type " + String(t) + " is not supported",
        )


def test_non_integer_position_types_are_refused_by_name() raises:
    """FLOAT64, STRING and UINT64 position columns raise an error naming the
    type."""
    var lists = _string_lists_col([_strs("a")], _all_valid(1))
    var f = Column.from_primitive[DType.float64](
        PrimitiveArray[DType.float64].from_list([1.0])
    )
    var want = "list_get: the position column must be INT8, INT16, INT32, INT64, UINT8, UINT16 or UINT32, got "
    assert_equal(_first_error(lists, f), want + String(ArrowType.FLOAT64))
    var u = _typed_idx[DType.uint64]([1])
    assert_equal(_first_error(lists, u), want + String(ArrowType.UINT64))


def test_non_list_and_mismatched_lengths_are_refused() raises:
    """A non-LIST first argument and a position column of the wrong length are
    refused with their own messages."""
    var strs = Column.from_string(StringArray.from_strings(_strs("a")))
    var idx1 = _i64_idx([1], _all_valid(1))
    assert_equal(
        _first_error(strs, idx1),
        "list_get: the first argument must be a LIST column with one item child, got "
        + String(ArrowType.STRING),
    )
    var lists = _string_lists_col([_strs("a"), _strs("b")], _all_valid(2))
    assert_equal(
        _first_error(lists, idx1),
        "list_get: the position column has 1 rows, the list column has 2",
    )


def test_position_type_is_checked_before_any_row_is_read() raises:
    """A non-integer position column is refused even when it has no rows or
    every row is NULL."""
    var want = "list_get: the position column must be INT8, INT16, INT32, INT64, UINT8, UINT16 or UINT32, got " + String(ArrowType.FLOAT64)
    var empty_lists = _string_lists_col(List[List[String]](), List[Bool]())
    var empty_f = Column.from_primitive[DType.float64](
        PrimitiveArray[DType.float64].from_list(List[Float64]())
    )
    assert_equal(_first_error(empty_lists, empty_f), want)
    var lists = _string_lists_col([_strs("a")], [False])
    var f = Column.from_primitive[DType.float64](
        PrimitiveArray[DType.float64].from_list([1.0])
    )
    assert_equal(_first_error(lists, f), want)


def test_columns_missing_offsets_buffers_are_refused() raises:
    """A LIST column without offsets and a STRING item column without
    offsets each raise a named error."""
    var idx = _i64_idx([1], _all_valid(1))
    var no_list_offsets = _string_lists_col([_strs("a")], _all_valid(1))
    no_list_offsets._offsets = None
    assert_equal(
        _first_error(no_list_offsets, idx),
        "list_get: the LIST column has no offsets buffer",
    )
    var bare = Column[HeapRegion](
        arrow_type=ArrowType.STRING,
        data=OwnedAlignedBuffer(1),
        offsets=None,
        validity=None,
        length=1,
        null_count=0,
        offset=0,
    )
    assert_equal(
        _first_error(_wrap_list(bare^, [1], _all_valid(1)), idx),
        "list_get: the list's string items have no offsets buffer",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

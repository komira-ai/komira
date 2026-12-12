# =============================================================================
# Behaviour tests for arrow.selection_vector: SelectionVector construction from
# a boolean mask, `all`, `gather`, `compose_mask` and `compose`.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.boolean_array import BooleanArray
from arrow.primitive_array import PrimitiveArray
from arrow.selection_vector import SelectionVector


def _mask(length: Int, set_bits: List[Int]) -> BooleanArray:
    """A mask of `length` bits with exactly `set_bits` set."""
    var m = BooleanArray.allocate(length)
    for i in range(len(set_bits)):
        m.set(set_bits[i], True)
    return m^


def _i32_array(values: List[Int]) -> PrimitiveArray[DType.int32]:
    var vals = List[Scalar[DType.int32]]()
    for i in range(len(values)):
        vals.append(Int32(values[i]))
    return PrimitiveArray[DType.int32].from_list(vals)


def _sel(values: List[Int]) -> SelectionVector:
    return SelectionVector(_i32_array(values))


def _contents(sel: SelectionVector) raises -> List[Int]:
    var out = List[Int]()
    for i in range(sel.length()):
        out.append(Int(sel.indices.get(i)))
    return out^


def _assert_indices(sel: SelectionVector, want: List[Int]) raises:
    var got = _contents(sel)
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def test_from_bool_mask_lists_set_bits_across_bytes_and_tail() raises:
    """from_bool_mask returns the ascending indices of set bits over full bytes and a partial tail."""
    var bits: List[Int] = [0, 3, 7, 8, 15, 16, 19]
    var sel = SelectionVector.from_bool_mask(_mask(20, bits))
    _assert_indices(sel, bits)
    assert_equal(sel.length(), 7)


def test_from_bool_mask_all_clear_is_empty() raises:
    """A mask with no bit set selects nothing."""
    var none: List[Int] = []
    var sel = SelectionVector.from_bool_mask(_mask(5, none))
    assert_equal(sel.length(), 0)


def test_from_bool_mask_every_bit_set_is_identity() raises:
    """A mask with every bit set selects every row in order."""
    var bits: List[Int] = []
    for i in range(19):
        bits.append(i)
    var sel = SelectionVector.from_bool_mask(_mask(19, bits))
    _assert_indices(sel, bits)
    assert_true(sel.is_all(19))


def test_from_bool_mask_single_bit_at_last_index() raises:
    """The last bit of a partial byte is reported at its index."""
    var bits: List[Int] = [10]
    var sel = SelectionVector.from_bool_mask(_mask(11, bits))
    _assert_indices(sel, bits)


def test_scalar_path_matches_public_entry_point() raises:
    """The scalar reference path gives the same indices as from_bool_mask."""
    var bits: List[Int] = [1, 2, 9, 13, 17]
    var m = _mask(18, bits)
    var scalar = SelectionVector._from_bool_mask_scalar(m)
    var entry = SelectionVector.from_bool_mask(m)
    _assert_indices(scalar, _contents(entry))
    _assert_indices(scalar, bits)


def test_all_builds_ascending_identity() raises:
    """all(n) holds 0..n-1 and is_all(n) is true."""
    var sel = SelectionVector.all(5)
    var want: List[Int] = [0, 1, 2, 3, 4]
    _assert_indices(sel, want)
    assert_true(sel.is_all(5))
    assert_false(sel.is_all(6))


def test_all_of_zero_rows_is_empty() raises:
    """all(0) is empty and counts as selecting all of zero rows."""
    var sel = SelectionVector.all(0)
    assert_equal(sel.length(), 0)
    assert_true(sel.is_all(0))


def test_length_and_is_all_track_the_index_count() raises:
    """length() is the number of indices and is_all compares it to the row total."""
    var values: List[Int] = [2, 4, 6]
    var sel = _sel(values)
    assert_equal(sel.length(), 3)
    assert_true(sel.is_all(3))
    assert_false(sel.is_all(10))


def test_gather_copies_selected_rows_in_selection_order() raises:
    """gather() writes source[idx] for each index, in the selection's order."""
    var src_vals: List[Int] = [10, 20, 30, 40, 50]
    var idx: List[Int] = [4, 0, 2]
    var out = _sel(idx).gather[DType.int32](_i32_array(src_vals))
    assert_equal(out.length, 3)
    assert_equal(out.get(0), Int32(50))
    assert_equal(out.get(1), Int32(10))
    assert_equal(out.get(2), Int32(30))


def test_gather_with_empty_selection_is_empty() raises:
    """gather() over an empty selection yields a zero-length array."""
    var src_vals: List[Int] = [1, 2, 3]
    var out = SelectionVector.all(0).gather[DType.int32](_i32_array(src_vals))
    assert_equal(out.length, 0)


def test_gather_is_generic_over_dtype() raises:
    """gather() instantiates for float64 sources as well."""
    var vals = List[Scalar[DType.float64]]()
    vals.append(Float64(0.5))
    vals.append(Float64(1.5))
    vals.append(Float64(2.5))
    var idx: List[Int] = [2, 1]
    var out = _sel(idx).gather[DType.float64](
        PrimitiveArray[DType.float64].from_list(vals)
    )
    assert_equal(out.length, 2)
    assert_equal(out.get(0), Float64(2.5))
    assert_equal(out.get(1), Float64(1.5))


def test_gather_reads_through_a_sliced_source() raises:
    """gather() indexes relative to a sliced source's own first element."""
    var src_vals: List[Int] = [10, 20, 30, 40, 50]
    var sliced = _i32_array(src_vals).slice(1, 3)
    var idx: List[Int] = [0, 2]
    var out = _sel(idx).gather[DType.int32](sliced)
    assert_equal(out.get(0), Int32(20))
    assert_equal(out.get(1), Int32(40))


def test_compose_mask_keeps_positions_where_mask_is_set() raises:
    """compose_mask keeps self.indices[i] for each set mask bit i, across full bytes and tail."""
    var base: List[Int] = []
    for i in range(19):
        base.append(100 + i)
    var keep: List[Int] = [0, 3, 8, 9, 16, 18]
    var out = _sel(base).compose_mask(_mask(19, keep))
    var want: List[Int] = [100, 103, 108, 109, 116, 118]
    _assert_indices(out, want)


def test_compose_mask_with_no_set_bit_is_empty() raises:
    """An all-clear sub-mask narrows the selection to nothing."""
    var base: List[Int] = [5, 6, 7]
    var none: List[Int] = []
    var out = _sel(base).compose_mask(_mask(3, none))
    assert_equal(out.length(), 0)


def test_compose_mask_with_lone_leading_bit() raises:
    """A mask whose only set bit is bit 0 keeps exactly the first index."""
    var base: List[Int] = [30, 31, 32, 33, 34, 35, 36, 37]
    var keep: List[Int] = [0]
    var out = _sel(base).compose_mask(_mask(8, keep))
    var want: List[Int] = [30]
    _assert_indices(out, want)


def test_compose_mask_with_every_bit_set_returns_all_indices() raises:
    """An all-set sub-mask keeps every index."""
    var base: List[Int] = []
    var keep: List[Int] = []
    for i in range(16):
        base.append(i * 2)
        keep.append(i)
    var out = _sel(base).compose_mask(_mask(16, keep))
    _assert_indices(out, base)


def test_compose_mask_only_tail_bits_set() raises:
    """Set bits in the partial last byte alone are honoured."""
    var base: List[Int] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    var keep: List[Int] = [8, 9]
    var out = _sel(base).compose_mask(_mask(10, keep))
    var want: List[Int] = [9, 10]
    _assert_indices(out, want)


def test_compose_mask_result_is_exactly_pass_count_long() raises:
    """The result reports exactly pass_count elements, not the scratch slot."""
    var base: List[Int] = [4, 8, 12, 16, 20, 24, 28, 32]
    var keep: List[Int] = [7]
    var out = _sel(base).compose_mask(_mask(8, keep))
    assert_equal(out.length(), 1)
    assert_equal(out.indices.length, 1)
    assert_equal(out.indices.get(0), Int32(32))


def test_compose_intersects_ascending_selections() raises:
    """compose keeps only the indices present in both selections."""
    var a: List[Int] = [1, 3, 5, 7]
    var b: List[Int] = [3, 4, 5, 8]
    var out = SelectionVector.compose(_sel(a), _sel(b))
    var want: List[Int] = [3, 5]
    _assert_indices(out, want)


def test_compose_of_disjoint_selections_is_empty() raises:
    """Selections with no common index compose to an empty selection."""
    var a: List[Int] = [0, 2, 4]
    var b: List[Int] = [1, 3, 5]
    var out = SelectionVector.compose(_sel(a), _sel(b))
    assert_equal(out.length(), 0)


def test_compose_with_an_empty_operand_is_empty() raises:
    """Composing with an empty selection on either side is empty."""
    var a: List[Int] = [0, 1, 2]
    assert_equal(SelectionVector.compose(_sel(a), SelectionVector.all(0)).length(), 0)
    assert_equal(SelectionVector.compose(SelectionVector.all(0), _sel(a)).length(), 0)


def test_compose_of_identical_selections_is_that_selection() raises:
    """A selection composed with itself is unchanged."""
    var a: List[Int] = [2, 9, 11]
    var out = SelectionVector.compose(_sel(a), _sel(a))
    _assert_indices(out, a)


def test_compose_with_all_returns_the_other_selection() raises:
    """Intersecting with the all-rows selection returns the other operand."""
    var a: List[Int] = [1, 4]
    var out = SelectionVector.compose(SelectionVector.all(6), _sel(a))
    _assert_indices(out, a)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

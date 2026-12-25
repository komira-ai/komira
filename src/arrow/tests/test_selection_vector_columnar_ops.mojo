# =============================================================================
# SelectionVector behaviour: building from a boolean mask, the all-rows
# selection, gathering rows, narrowing with a sub-mask, and intersecting two
# selections. Indices are always ascending int32 row numbers.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.boolean_array import BooleanArray
from arrow.primitive_array import PrimitiveArray
from arrow.selection_vector import SelectionVector


def _mask(length: Int, set_bits: List[Int]) -> BooleanArray:
    var m = BooleanArray.allocate(length)
    for i in range(len(set_bits)):
        m.set(set_bits[i], True)
    return m^


def _sel(values: List[Int]) -> SelectionVector:
    var l = List[Scalar[DType.int32]]()
    for i in range(len(values)):
        l.append(Scalar[DType.int32](values[i]))
    return SelectionVector(PrimitiveArray[DType.int32].from_list(l))


def _at(sel: SelectionVector, i: Int) -> Int:
    return Int(sel.indices.get_typed[Scalar[DType.int32]](i))


def _assert_indices(sel: SelectionVector, expected: List[Int]) raises:
    assert_equal(sel.length(), len(expected))
    for i in range(len(expected)):
        assert_equal(_at(sel, i), expected[i])


def test_from_bool_mask_lists_set_bits_in_order() raises:
    var sv = SelectionVector.from_bool_mask(_mask(8, [0, 2, 7]))
    _assert_indices(sv, [0, 2, 7])


def test_from_bool_mask_covers_every_bit_of_a_byte() raises:
    var sv = SelectionVector.from_bool_mask(
        _mask(16, [0, 1, 2, 3, 4, 5, 6, 7, 9, 15])
    )
    _assert_indices(sv, [0, 1, 2, 3, 4, 5, 6, 7, 9, 15])


def test_from_bool_mask_partial_trailing_byte() raises:
    # length 11: one full byte plus 3 trailing bits (8, 9, 10).
    var sv = SelectionVector.from_bool_mask(_mask(11, [3, 8, 10]))
    _assert_indices(sv, [3, 8, 10])


def test_from_bool_mask_only_trailing_bits() raises:
    var sv = SelectionVector.from_bool_mask(_mask(5, [1, 4]))
    _assert_indices(sv, [1, 4])


def test_from_bool_mask_all_false_is_empty() raises:
    var sv = SelectionVector.from_bool_mask(_mask(20, []))
    assert_equal(sv.length(), 0)


def test_from_bool_mask_empty_mask_is_empty() raises:
    var sv = SelectionVector.from_bool_mask(BooleanArray.allocate(0))
    assert_equal(sv.length(), 0)


def test_all_builds_identity_indices() raises:
    var sv = SelectionVector.all(5)
    _assert_indices(sv, [0, 1, 2, 3, 4])


def test_all_zero_rows_is_empty() raises:
    assert_equal(SelectionVector.all(0).length(), 0)


def test_is_all_compares_selected_count_with_total() raises:
    var sv = _sel([1, 4, 6])
    assert_true(sv.is_all(3))
    assert_false(sv.is_all(4))
    assert_false(sv.is_all(2))


def test_length_reports_number_of_indices() raises:
    assert_equal(_sel([]).length(), 0)
    assert_equal(_sel([9, 10]).length(), 2)


def test_gather_copies_selected_rows_in_selection_order() raises:
    var src = PrimitiveArray[DType.int64].from_list(
        [Int64(100), Int64(101), Int64(102), Int64(103), Int64(104)]
    )
    var out = _sel([0, 2, 4]).gather[DType.int64](src)
    assert_equal(out.length, 3)
    assert_equal(out.get_typed[Scalar[DType.int64]](0), Int64(100))
    assert_equal(out.get_typed[Scalar[DType.int64]](1), Int64(102))
    assert_equal(out.get_typed[Scalar[DType.int64]](2), Int64(104))


def test_gather_empty_selection_gives_empty_array() raises:
    var src = PrimitiveArray[DType.int32].from_list([Int32(7), Int32(8)])
    var out = _sel([]).gather[DType.int32](src)
    assert_equal(out.length, 0)


def test_gather_with_repeated_index_repeats_the_row() raises:
    var src = PrimitiveArray[DType.int32].from_list([Int32(7), Int32(8)])
    var out = _sel([1, 1]).gather[DType.int32](src)
    assert_equal(out.length, 2)
    assert_equal(out.get_typed[Scalar[DType.int32]](0), Int32(8))
    assert_equal(out.get_typed[Scalar[DType.int32]](1), Int32(8))


def test_compose_mask_keeps_indices_at_set_positions() raises:
    # active rows [10, 20, 30, 40, 50]; keep positions 0, 3, 4.
    var sv = _sel([10, 20, 30, 40, 50]).compose_mask(_mask(5, [0, 3, 4]))
    _assert_indices(sv, [10, 40, 50])


def test_compose_mask_full_byte_and_tail() raises:
    # 10 active rows 100..109; mask keeps positions 0, 1, 7, 8, 9.
    var rows = List[Int]()
    for i in range(10):
        rows.append(100 + i)
    var sv = _sel(rows).compose_mask(_mask(10, [0, 1, 7, 8, 9]))
    _assert_indices(sv, [100, 101, 107, 108, 109])


def test_compose_mask_lone_first_bit_of_a_byte() raises:
    var rows = List[Int]()
    for i in range(8):
        rows.append(i * 2)
    var sv = _sel(rows).compose_mask(_mask(8, [0]))
    _assert_indices(sv, [0])


def test_compose_mask_all_false_is_empty() raises:
    var sv = _sel([3, 4, 5]).compose_mask(_mask(3, []))
    assert_equal(sv.length(), 0)


def test_compose_mask_skips_zero_bytes() raises:
    var rows = List[Int]()
    for i in range(16):
        rows.append(i + 1)
    var sv = _sel(rows).compose_mask(_mask(16, [12]))
    _assert_indices(sv, [13])


def test_compose_mask_result_array_reports_exactly_the_kept_rows() raises:
    var sv = _sel([5, 6, 7, 8]).compose_mask(_mask(4, [1]))
    assert_equal(sv.length(), 1)
    assert_equal(sv.indices.length, 1)


def test_compose_intersects_ascending_selections() raises:
    var out = SelectionVector.compose(
        _sel([1, 3, 5, 7, 9]), _sel([2, 3, 4, 7, 10])
    )
    _assert_indices(out, [3, 7])


def test_compose_disjoint_is_empty() raises:
    var out = SelectionVector.compose(_sel([1, 2]), _sel([3, 4]))
    assert_equal(out.length(), 0)


def test_compose_with_empty_side_is_empty() raises:
    assert_equal(SelectionVector.compose(_sel([]), _sel([1])).length(), 0)
    assert_equal(SelectionVector.compose(_sel([1]), _sel([])).length(), 0)


def test_compose_with_all_returns_the_other_selection() raises:
    var out = SelectionVector.compose(SelectionVector.all(10), _sel([2, 5]))
    _assert_indices(out, [2, 5])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

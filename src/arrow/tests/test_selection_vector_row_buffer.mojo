# =============================================================================
# RowSelectionVector behaviour: a reusable fixed-capacity buffer of UInt32 row
# indices (append, bulk append, reset, SIMD load, identity selection) and the
# load_via_sel gather through it.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.primitive_array import PrimitiveArray
from arrow.selection_vector_row import (
    HIGH_SELECTIVITY_THRESHOLD,
    RowSelectionVector,
    STANDARD_VECTOR_SIZE,
    load_via_sel,
)


def test_default_capacity_is_standard_vector_size() raises:
    var sel = RowSelectionVector()
    assert_equal(sel.capacity(), 2048)
    assert_equal(STANDARD_VECTOR_SIZE, 2048)
    assert_equal(sel.len(), 0)
    assert_true(sel.is_empty())


def test_explicit_capacity_is_kept() raises:
    var sel = RowSelectionVector(37)
    assert_equal(sel.capacity(), 37)
    assert_equal(sel.len(), 0)


def test_non_positive_capacity_is_clamped_to_one() raises:
    assert_equal(RowSelectionVector(0).capacity(), 1)
    assert_equal(RowSelectionVector(-5).capacity(), 1)


def test_high_selectivity_threshold_is_ninety_five_percent() raises:
    assert_equal(HIGH_SELECTIVITY_THRESHOLD, Float32(0.95))


def test_append_stores_indices_in_order() raises:
    var sel = RowSelectionVector(4)
    sel.append(UInt32(7))
    sel.append(UInt32(3))
    sel.append(UInt32(4000000000))
    assert_equal(sel.len(), 3)
    assert_false(sel.is_empty())
    assert_equal(sel.get(0), UInt32(7))
    assert_equal(sel.get(1), UInt32(3))
    assert_equal(sel.get(2), UInt32(4000000000))


def test_append_fills_to_capacity() raises:
    var sel = RowSelectionVector(3)
    for i in range(3):
        sel.append(UInt32(i + 10))
    assert_equal(sel.len(), 3)
    assert_equal(sel.get(2), UInt32(12))


def test_reset_empties_selection_and_keeps_capacity() raises:
    var sel = RowSelectionVector(8)
    sel.append(UInt32(1))
    sel.append(UInt32(2))
    sel.reset()
    assert_equal(sel.len(), 0)
    assert_true(sel.is_empty())
    assert_equal(sel.capacity(), 8)
    sel.append(UInt32(9))
    assert_equal(sel.len(), 1)
    assert_equal(sel.get(0), UInt32(9))


def test_set_len_commits_externally_filled_length() raises:
    var sel = RowSelectionVector.identity_selection(6)
    sel.set_len(3)
    assert_equal(sel.len(), 3)
    assert_equal(sel.get(2), UInt32(2))
    sel.set_len(6)
    assert_equal(sel.len(), 6)
    assert_equal(sel.get(5), UInt32(5))
    sel.set_len(0)
    assert_true(sel.is_empty())


def test_append_vec_first_k_appends_only_first_k_lanes() raises:
    var sel = RowSelectionVector(16)
    sel.append(UInt32(99))
    var v = SIMD[DType.uint32, 4](10, 20, 30, 40)
    sel.append_vec_first_k[4](v, 3)
    assert_equal(sel.len(), 4)
    assert_equal(sel.get(0), UInt32(99))
    assert_equal(sel.get(1), UInt32(10))
    assert_equal(sel.get(2), UInt32(20))
    assert_equal(sel.get(3), UInt32(30))


def test_append_vec_first_k_zero_is_a_no_op() raises:
    var sel = RowSelectionVector(4)
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](1, 2, 3, 4), 0)
    assert_equal(sel.len(), 0)


def test_append_vec_first_k_all_lanes() raises:
    var sel = RowSelectionVector(8)
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](5, 6, 7, 8), 4)
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](1, 2, 3, 4), 4)
    assert_equal(sel.len(), 8)
    assert_equal(sel.get(3), UInt32(8))
    assert_equal(sel.get(4), UInt32(1))
    assert_equal(sel.get(7), UInt32(4))


def test_load_simd_reads_contiguous_lanes_from_k() raises:
    var sel = RowSelectionVector(8)
    for i in range(8):
        sel.append(UInt32(i * 3))
    var v = sel.load_simd[4](2)
    assert_equal(v[0], UInt32(6))
    assert_equal(v[1], UInt32(9))
    assert_equal(v[2], UInt32(12))
    assert_equal(v[3], UInt32(15))
    var first = sel.load_simd[8](0)
    assert_equal(first[7], UInt32(21))


def test_identity_selection_counts_up_from_zero() raises:
    var sel = RowSelectionVector.identity_selection(5)
    assert_equal(sel.len(), 5)
    assert_equal(sel.capacity(), 5)
    for i in range(5):
        assert_equal(sel.get(i), UInt32(i))


def test_identity_selection_of_zero_or_negative_is_empty() raises:
    var zero = RowSelectionVector.identity_selection(0)
    assert_equal(zero.len(), 0)
    assert_equal(zero.capacity(), 1)
    var neg = RowSelectionVector.identity_selection(-3)
    assert_equal(neg.len(), 0)
    assert_true(neg.is_empty())


def test_identity_selection_larger_than_default_capacity() raises:
    var sel = RowSelectionVector.identity_selection(3000)
    assert_equal(sel.len(), 3000)
    assert_equal(sel.capacity(), 3000)
    assert_equal(sel.get(2999), UInt32(2999))


def test_load_via_sel_reads_array_at_selected_rows() raises:
    var arr = PrimitiveArray[DType.int64].from_list(
        [Int64(-5), Int64(10), Int64(20), Int64(30), Int64(40)]
    )
    var sel = RowSelectionVector(3)
    sel.append(UInt32(4))
    sel.append(UInt32(0))
    sel.append(UInt32(2))
    assert_equal(load_via_sel[DType.int64](arr, sel, 0), Int64(40))
    assert_equal(load_via_sel[DType.int64](arr, sel, 1), Int64(-5))
    assert_equal(load_via_sel[DType.int64](arr, sel, 2), Int64(20))


def test_load_via_sel_through_identity_returns_the_column() raises:
    var arr = PrimitiveArray[DType.int32].from_list(
        [Int32(3), Int32(1), Int32(4), Int32(1)]
    )
    var sel = RowSelectionVector.identity_selection(4)
    var expected = [3, 1, 4, 1]
    for k in range(4):
        assert_equal(Int(load_via_sel[DType.int32](arr, sel, k)), expected[k])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

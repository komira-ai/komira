# =============================================================================
# Behaviour tests for arrow.selection_vector_row: RowSelectionVector (capacity,
# append / get / reset / set_len, SIMD bulk append and load, identity
# selection), `load_via_sel`, and the two module constants.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.primitive_array import PrimitiveArray
from arrow.selection_vector_row import (
    HIGH_SELECTIVITY_THRESHOLD,
    RowSelectionVector,
    STANDARD_VECTOR_SIZE,
    load_via_sel,
)


def test_constants_hold_documented_values() raises:
    """STANDARD_VECTOR_SIZE is 2048 and the selectivity escape is 0.95."""
    assert_equal(STANDARD_VECTOR_SIZE, 2048)
    assert_equal(HIGH_SELECTIVITY_THRESHOLD, Float32(0.95))


def test_default_constructor_uses_standard_vector_size() raises:
    """The argument-less constructor is empty with capacity 2048."""
    var sel = RowSelectionVector()
    assert_equal(sel.capacity(), STANDARD_VECTOR_SIZE)
    assert_equal(sel.len(), 0)
    assert_true(sel.is_empty())


def test_explicit_capacity_is_kept() raises:
    """An explicit positive capacity is the capacity, and the vector starts empty."""
    var sel = RowSelectionVector(37)
    assert_equal(sel.capacity(), 37)
    assert_equal(sel.len(), 0)
    assert_true(sel.is_empty())


def test_non_positive_capacity_is_clamped_to_one() raises:
    """Capacity 0 and a negative capacity both allocate a one-entry buffer."""
    var zero = RowSelectionVector(0)
    assert_equal(zero.capacity(), 1)
    var negative = RowSelectionVector(-5)
    assert_equal(negative.capacity(), 1)
    negative.append(UInt32(9))
    assert_equal(negative.len(), 1)
    assert_equal(negative.get(0), UInt32(9))


def test_append_get_len_round_trip() raises:
    """Appended indices are read back in order and len() counts them."""
    var sel = RowSelectionVector(8)
    sel.append(UInt32(7))
    sel.append(UInt32(0))
    sel.append(UInt32(4000000000))
    assert_equal(sel.len(), 3)
    assert_false(sel.is_empty())
    assert_equal(sel.get(0), UInt32(7))
    assert_equal(sel.get(1), UInt32(0))
    assert_equal(sel.get(2), UInt32(4000000000))


def test_fill_to_capacity_reads_last_index() raises:
    """A vector filled exactly to capacity returns every entry, including the last."""
    var sel = RowSelectionVector(5)
    for i in range(5):
        sel.append(UInt32(i * 10))
    assert_equal(sel.len(), sel.capacity())
    assert_equal(sel.get(4), UInt32(40))
    assert_equal(sel.get(0), UInt32(0))


def test_reset_empties_and_allows_reuse() raises:
    """reset() drops the length to 0, keeps the capacity and accepts new appends."""
    var sel = RowSelectionVector(4)
    sel.append(UInt32(1))
    sel.append(UInt32(2))
    sel.reset()
    assert_equal(sel.len(), 0)
    assert_true(sel.is_empty())
    assert_equal(sel.capacity(), 4)
    sel.append(UInt32(99))
    assert_equal(sel.len(), 1)
    assert_equal(sel.get(0), UInt32(99))


def test_set_len_commits_written_entries() raises:
    """set_len() commits a length and can shrink it back down."""
    var sel = RowSelectionVector(4)
    sel.append(UInt32(5))
    sel.append(UInt32(6))
    sel.append(UInt32(7))
    sel.set_len(2)
    assert_equal(sel.len(), 2)
    assert_equal(sel.get(1), UInt32(6))
    sel.set_len(4)
    assert_equal(sel.len(), 4)
    sel.set_len(0)
    assert_true(sel.is_empty())


def test_append_vec_first_k_appends_only_k_lanes() raises:
    """append_vec_first_k appends the first k lanes in order and ignores the rest."""
    var sel = RowSelectionVector(8)
    sel.append(UInt32(1))
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](10, 20, 30, 40), 3)
    assert_equal(sel.len(), 4)
    assert_equal(sel.get(0), UInt32(1))
    assert_equal(sel.get(1), UInt32(10))
    assert_equal(sel.get(2), UInt32(20))
    assert_equal(sel.get(3), UInt32(30))


def test_append_vec_first_k_zero_is_noop() raises:
    """k == 0 leaves the selection unchanged."""
    var sel = RowSelectionVector(4)
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](1, 2, 3, 4), 0)
    assert_equal(sel.len(), 0)


def test_append_vec_first_k_full_width_fills_capacity() raises:
    """k == W appends every lane and may fill the vector exactly."""
    var sel = RowSelectionVector(4)
    sel.append_vec_first_k[4](SIMD[DType.uint32, 4](4, 3, 2, 1), 4)
    assert_equal(sel.len(), 4)
    assert_equal(sel.get(0), UInt32(4))
    assert_equal(sel.get(3), UInt32(1))


def test_load_simd_returns_contiguous_lanes() raises:
    """load_simd[W](k) returns the entries at k .. k+W-1 as lanes."""
    var sel = RowSelectionVector(8)
    for i in range(8):
        sel.append(UInt32(100 + i))
    var first = sel.load_simd[4](0)
    assert_equal(first[0], UInt32(100))
    assert_equal(first[3], UInt32(103))
    var last = sel.load_simd[4](4)
    assert_equal(last[0], UInt32(104))
    assert_equal(last[3], UInt32(107))


def test_identity_selection_counts_up_from_zero() raises:
    """identity_selection(n) holds 0..n-1 with capacity exactly n."""
    var sel = RowSelectionVector.identity_selection(6)
    assert_equal(sel.len(), 6)
    assert_equal(sel.capacity(), 6)
    for i in range(6):
        assert_equal(sel.get(i), UInt32(i))


def test_identity_selection_of_one_row() raises:
    """identity_selection(1) is the single index 0."""
    var sel = RowSelectionVector.identity_selection(1)
    assert_equal(sel.len(), 1)
    assert_equal(sel.get(0), UInt32(0))


def test_identity_selection_of_zero_or_negative_is_empty() raises:
    """identity_selection(0) and a negative size are empty with the minimum capacity."""
    var zero = RowSelectionVector.identity_selection(0)
    assert_equal(zero.len(), 0)
    assert_true(zero.is_empty())
    assert_equal(zero.capacity(), 1)
    var negative = RowSelectionVector.identity_selection(-3)
    assert_equal(negative.len(), 0)
    assert_equal(negative.capacity(), 1)


def test_load_via_sel_gathers_int32_rows() raises:
    """load_via_sel reads array[sel[k]] for each k, in selection order."""
    var vals = List[Scalar[DType.int32]]()
    for v in range(5):
        vals.append(Int32(10 * (v + 1)))
    var array = PrimitiveArray[DType.int32].from_list(vals)
    var sel = RowSelectionVector(3)
    sel.append(UInt32(4))
    sel.append(UInt32(0))
    sel.append(UInt32(2))
    assert_equal(load_via_sel[DType.int32](array, sel, 0), Int32(50))
    assert_equal(load_via_sel[DType.int32](array, sel, 1), Int32(10))
    assert_equal(load_via_sel[DType.int32](array, sel, 2), Int32(30))


def test_load_via_sel_gathers_float64_rows() raises:
    """load_via_sel is generic over the element dtype."""
    var vals = List[Scalar[DType.float64]]()
    vals.append(Float64(1.5))
    vals.append(Float64(-2.25))
    vals.append(Float64(8.0))
    var array = PrimitiveArray[DType.float64].from_list(vals)
    var sel = RowSelectionVector.identity_selection(3)
    assert_equal(load_via_sel[DType.float64](array, sel, 1), Float64(-2.25))
    assert_equal(load_via_sel[DType.float64](array, sel, 2), Float64(8.0))


def test_load_via_sel_honours_sliced_array_offset() raises:
    """Selection indices are relative to the array's own window, not its buffer."""
    var vals = List[Scalar[DType.int64]]()
    for v in range(6):
        vals.append(Int64(v * 100))
    var whole = PrimitiveArray[DType.int64].from_list(vals)
    var array = whole.slice(2, 3)
    var sel = RowSelectionVector(2)
    sel.append(UInt32(0))
    sel.append(UInt32(2))
    assert_equal(load_via_sel[DType.int64](array, sel, 0), Int64(200))
    assert_equal(load_via_sel[DType.int64](array, sel, 1), Int64(400))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

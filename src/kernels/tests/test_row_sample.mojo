# =============================================================================
# row_sample: the column kernels of EXPR_ROW_SAMPLE.
#
# THE ORACLE: the known-answer values below are the hashes of upstream xxHash
# v0.8.3 XXH3-64 over the little-endian bytes of the id (and, for MIX, of the
# pair), computed outside this repository; the scalar functions of
# `hashing.row_sample` are the per-row reference for every other row.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from std.testing import assert_raises

from arrow.boolean_array import BooleanArray
from arrow.primitive_array import PrimitiveArray
from hashing import ROW_SAMPLE_VERSION
from hashing import row_sample_in_range, row_sample_key, row_sample_mix
from kernels.row_sample import (
    row_sample_in_range_array,
    row_sample_key_array,
    row_sample_mix_array,
)
from plan_expr.expr import Expr

comptime _PRIME64: UInt64 = 0x9E3779B185EBCA8D


def _plain(values: List[Int64]) raises -> PrimitiveArray[DType.int64]:
    var arr = PrimitiveArray[DType.int64].allocate(len(values))
    for i in range(len(values)):
        arr.set(i, values[i])
    return arr^


def _nullable(
    values: List[Int64], nulls: List[Int]
) raises -> PrimitiveArray[DType.int64]:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(values))
    for i in range(len(values)):
        arr.set(i, values[i])
    for j in range(len(nulls)):
        arr._set_null(nulls[j])
    return arr^


# ---- KEY ---------------------------------------------------------------


def test_key_matches_published_hash_vectors() raises:
    var ids: List[Int64] = [0, 1, -1, 7, 1000]
    var out = row_sample_key_array(0, _plain(ids))
    assert_equal(out.length, 5)
    assert_equal(out.get(0), Int64(5150775175532752089))
    assert_equal(out.get(1), Int64(-5783649735590315730))
    assert_equal(out.get(2), Int64(-3381702061007027181))
    assert_equal(out.get(3), Int64(101082883547305647))
    assert_equal(out.get(4), Int64(797856424871273869))


def test_key_depends_on_the_seed() raises:
    var ids: List[Int64] = [0, -1]
    var seven = row_sample_key_array(7, _plain(ids))
    assert_equal(seven.get(0), Int64(-4089782428211319831))
    assert_equal(seven.get(1), Int64(-4708170761812154943))
    var all_ones = row_sample_key_array(UInt64.MAX, _plain(ids))
    assert_equal(all_ones.get(0), Int64(-6372901345099631924))
    assert_equal(all_ones.get(1), Int64(6525565934927845866))
    var prime = row_sample_key_array(_PRIME64, _plain(ids))
    assert_equal(prime.get(0), Int64(1728868288510067166))
    assert_equal(prime.get(1), Int64(380286696276720277))


def test_key_of_the_extreme_ids_hashes_their_twos_complement_bytes() raises:
    var ids: List[Int64] = [Int64.MIN, Int64.MAX, 4611686018427387904]
    var out = row_sample_key_array(0, _plain(ids))
    assert_equal(out.get(0), Int64(184406200993582687))
    assert_equal(out.get(0), row_sample_key(0, Int64.MIN))
    assert_equal(out.get(1), row_sample_key(0, Int64.MAX))
    assert_equal(out.get(2), Int64(4908261164468503021))


def test_key_without_nulls_has_no_validity() raises:
    var ids: List[Int64] = [3, 4]
    var out = row_sample_key_array(5, _plain(ids))
    assert_false(Bool(out.validity))
    assert_equal(out.null_count, 0)


def test_key_of_a_null_id_is_null_with_data_zero() raises:
    var ids: List[Int64] = [1, 99, -1]
    var out = row_sample_key_array(0, _nullable(ids, [1]))
    assert_equal(out.length, 3)
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_equal(out.get(0), Int64(-5783649735590315730))
    assert_equal(out.get(1), Int64(0))
    assert_equal(out.get(2), Int64(-3381702061007027181))


def test_key_of_a_sliced_input_keeps_its_validity_window() raises:
    # Parent rows: 0 null, 1, -1, 3 null, 7. slice(2, 3) is -1, NULL, 7.
    var ids: List[Int64] = [0, 1, -1, 3, 7]
    var parent = _nullable(ids, [0, 3])
    var out = row_sample_key_array(0, parent.slice(2, 3))
    assert_equal(out.length, 3)
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_equal(out.get(0), Int64(-3381702061007027181))
    assert_equal(out.get(2), Int64(101082883547305647))


def test_key_of_a_sliced_input_without_validity_reads_from_the_offset() raises:
    var ids: List[Int64] = [0, 1, -1, 3, 7]
    var parent = _plain(ids)
    var out = row_sample_key_array(0, parent.slice(1, 2))
    assert_equal(out.length, 2)
    assert_equal(out.get(0), Int64(-5783649735590315730))
    assert_equal(out.get(1), Int64(-3381702061007027181))


def test_key_of_an_empty_input_is_empty() raises:
    var out = row_sample_key_array(0, _plain(List[Int64]()))
    assert_equal(out.length, 0)
    assert_equal(out.null_count, 0)


def test_key_signed_order_is_the_unsigned_order_of_the_hash() raises:
    # H(seed 0): id 1 = 0x2fbc..., id -1 = 0x5111..., id 7 = 0x8167...,
    # id 0 = 0xc77b...: ascending unsigned H is ascending signed key.
    var ids: List[Int64] = [1, -1, 7, 0]
    var out = row_sample_key_array(0, _plain(ids))
    for i in range(3):
        assert_true(out.get(i) < out.get(i + 1))


# ---- IN_RANGE ------------------------------------------------------------

comptime _H_SEED0_ID0: UInt64 = 0xC77B3ABB6F87ACD9


def _in_range_one(lo: UInt64, hi: UInt64, has_hi: Bool) raises -> Bool:
    var ids: List[Int64] = [0]
    return row_sample_in_range_array(0, lo, hi, has_hi, _plain(ids)).get(0)


def test_in_range_keeps_a_hash_equal_to_lo() raises:
    assert_true(_in_range_one(_H_SEED0_ID0, UInt64.MAX, True))


def test_in_range_drops_a_hash_just_below_lo() raises:
    assert_false(_in_range_one(_H_SEED0_ID0 + 1, UInt64.MAX, True))


def test_in_range_excludes_a_hash_equal_to_hi() raises:
    assert_false(_in_range_one(0, _H_SEED0_ID0, True))


def test_in_range_keeps_a_hash_just_below_hi() raises:
    assert_true(_in_range_one(0, _H_SEED0_ID0 + 1, True))


def test_in_range_with_lo_equal_hi_is_empty() raises:
    assert_false(_in_range_one(_H_SEED0_ID0, _H_SEED0_ID0, True))


def test_in_range_zero_is_a_real_upper_bound_when_has_hi() raises:
    assert_false(_in_range_one(0, 0, True))


def test_in_range_without_an_upper_bound_ignores_hi() raises:
    assert_true(_in_range_one(_H_SEED0_ID0, 0, False))
    assert_true(_in_range_one(0, 0, False))
    assert_false(_in_range_one(_H_SEED0_ID0 + 1, 0, False))


def test_in_range_compares_unsigned_for_hashes_with_the_top_bit_set() raises:
    # 0xc77b... has the top bit set: it is above 2^63 and below UInt64.MAX.
    assert_true(_in_range_one(0x8000000000000000, UInt64.MAX, True))
    assert_false(_in_range_one(0, 0x8000000000000000, True))


def test_in_range_matches_the_scalar_hash_for_every_row() raises:
    var ids: List[Int64] = [0, 1, -1, 7, 1000, Int64.MIN, Int64.MAX]
    var lo: UInt64 = 0x2000000000000000
    var hi: UInt64 = 0xA000000000000000
    var out = row_sample_in_range_array(7, lo, hi, True, _plain(ids))
    assert_equal(out.length, len(ids))
    assert_false(Bool(out.validity))
    var kept = 0
    for i in range(len(ids)):
        var want = row_sample_in_range(7, lo, hi, True, ids[i])
        assert_equal(out.get(i), want)
        if want:
            kept += 1
    assert_equal(out.true_count(), kept)


def test_in_range_known_rows_under_seed_seven() raises:
    # Seed 7 hashes: id 0 = 0x473e..., id 1 = 0xa6b5..., id -1 = 0x3ea9...,
    # id 7 = 0xd73a...; the window [0x4000..., 0xc000...) holds ids 0 and 1.
    var ids: List[Int64] = [0, 1, -1, 7]
    var out = row_sample_in_range_array(
        7, 0x4000000000000000, 0xC000000000000000, True, _plain(ids)
    )
    assert_true(out.get(0))
    assert_true(out.get(1))
    assert_false(out.get(2))
    assert_false(out.get(3))


def test_in_range_of_a_null_id_is_null_with_data_false() raises:
    var ids: List[Int64] = [0, 5, 0]
    var out = row_sample_in_range_array(
        0, 0, 0, False, _nullable(ids, [1])
    )
    assert_equal(out.length, 3)
    assert_equal(out.null_count, 1)
    assert_true(out.get(0))
    assert_true(out.is_null(1))
    assert_false(out.get(1))
    assert_true(out.get(2))
    assert_false(out.is_null(0))
    assert_false(out.is_null(2))


def test_in_range_of_a_sliced_input_keeps_its_validity_window() raises:
    var ids: List[Int64] = [9, 9, 0, 9, 1]
    var parent = _nullable(ids, [0, 3])
    var out = row_sample_in_range_array(0, 0, 0, False, parent.slice(2, 3))
    assert_equal(out.length, 3)
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_true(out.get(0))
    assert_true(out.get(2))


def test_in_range_of_an_empty_input_is_empty() raises:
    var out = row_sample_in_range_array(
        0, 0, 0, False, _plain(List[Int64]())
    )
    assert_equal(out.length, 0)


# ---- MIX -----------------------------------------------------------------


def test_mix_matches_published_hash_vectors() raises:
    var a: List[Int64] = [0, 0, 1, 1, -1, 2, Int64.MAX, -1]
    var b: List[Int64] = [0, 1, 0, 2, -1, 1, Int64.MIN, 0]
    var out = row_sample_mix_array(_plain(a), _plain(b))
    assert_equal(out.length, 8)
    assert_equal(out.get(0), Int64(-3411922682318255768))
    assert_equal(out.get(1), Int64(935533381143019749))
    assert_equal(out.get(2), Int64(2806482627441532945))
    assert_equal(out.get(3), Int64(571542372673154031))
    assert_equal(out.get(4), Int64(8226423055709418259))
    assert_equal(out.get(5), Int64(-336420445500852088))
    assert_equal(out.get(6), Int64(-8201361829718769286))
    assert_equal(out.get(7), Int64(2930962154396670229))


def test_mix_is_ordered_not_symmetric() raises:
    var a: List[Int64] = [1]
    var b: List[Int64] = [2]
    var ab = row_sample_mix_array(_plain(a), _plain(b))
    var ba = row_sample_mix_array(_plain(b), _plain(a))
    assert_equal(ab.get(0), row_sample_mix(1, 2))
    assert_equal(ba.get(0), row_sample_mix(2, 1))
    assert_true(ab.get(0) != ba.get(0))


def test_mix_without_nulls_has_no_validity() raises:
    var a: List[Int64] = [1, 2]
    var out = row_sample_mix_array(_plain(a), _plain(a))
    assert_false(Bool(out.validity))


def test_mix_is_null_when_the_left_side_is_null() raises:
    var a: List[Int64] = [0, 1, 2]
    var b: List[Int64] = [0, 2, 1]
    var out = row_sample_mix_array(_nullable(a, [1]), _plain(b))
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_equal(out.get(0), Int64(-3411922682318255768))
    assert_equal(out.get(1), Int64(0))
    assert_equal(out.get(2), Int64(-336420445500852088))


def test_mix_is_null_when_the_right_side_is_null() raises:
    var a: List[Int64] = [0, 1, 2]
    var b: List[Int64] = [0, 2, 1]
    var out = row_sample_mix_array(_plain(a), _nullable(b, [1]))
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_equal(out.get(1), Int64(0))


def test_mix_counts_a_row_null_on_both_sides_once() raises:
    var a: List[Int64] = [0, 1]
    var b: List[Int64] = [0, 2]
    var out = row_sample_mix_array(_nullable(a, [0]), _nullable(b, [0, 1]))
    assert_equal(out.null_count, 2)
    assert_true(out.is_null(0))
    assert_true(out.is_null(1))


def test_mix_of_sliced_inputs_keeps_both_validity_windows() raises:
    var a: List[Int64] = [9, 0, 1, 2]
    var b: List[Int64] = [9, 0, 2, 1]
    var pa = _nullable(a, [0])
    var pb = _nullable(b, [0, 2])
    var out = row_sample_mix_array(pa.slice(1, 3), pb.slice(1, 3))
    assert_equal(out.length, 3)
    assert_equal(out.null_count, 1)
    assert_false(out.is_null(0))
    assert_true(out.is_null(1))
    assert_false(out.is_null(2))
    assert_equal(out.get(0), Int64(-3411922682318255768))
    assert_equal(out.get(2), Int64(-336420445500852088))


def test_mix_of_empty_inputs_is_empty() raises:
    var out = row_sample_mix_array(_plain(List[Int64]()), _plain(List[Int64]()))
    assert_equal(out.length, 0)


def test_mix_refuses_operands_of_different_lengths() raises:
    var a: List[Int64] = [1, 2, 3]
    var b: List[Int64] = [1, 2]
    with assert_raises(
        contains="row_sample_mix_array: operand lengths differ (3 vs 2)"
    ):
        _ = row_sample_mix_array(_plain(a), _plain(b))


# ---- the sample version -------------------------------------------------


def test_the_expression_factories_stamp_the_version_these_kernels_compute() raises:
    # plan_expr cannot import hashing, so the factories write their own copy
    # of the sample version; this holds the copy to the hash's constant.
    var id = Expr.col_ref(String("id"))
    assert_equal(
        Expr.row_sample_key(UInt64(1), id.copy()).row_sample_version(),
        ROW_SAMPLE_VERSION,
    )
    assert_equal(
        Expr.row_sample_in_range(
            UInt64(1), UInt64(0), UInt64(8), True, id.copy()
        ).row_sample_version(),
        ROW_SAMPLE_VERSION,
    )
    assert_equal(
        Expr.row_sample_mix(id.copy(), id.copy()).row_sample_version(),
        ROW_SAMPLE_VERSION,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

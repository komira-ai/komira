# =============================================================================
# test_simd_helpers_edges — the simd_helpers paths test_simd_helpers misses
# =============================================================================
#
# H1  `_simd_min` / `_simd_max` over several SIMD chunks: the extreme value is
#     put at EVERY position of an array of 4 native widths plus 3, so the
#     chunk-fold loop (chunks 2..4), the first chunk and the scalar tail each
#     hold it in some row. The other tests use at most 7 elements, which is one
#     chunk or none. The values do not depend on the width (the array of a
#     one-byte dtype is 259 elements long at a 64-byte width), so they fit an
#     int8 at any width; a second sweep uses the dtype's own lowest and highest
#     values as the extremes.
# H2  `_simd_max` with n = 1.
# H3  `simd_min_arrays` / `simd_max_arrays` with n = 0 leave dst alone, and
#     n = 1 still folds.
# H4  `_simd_sum`, `_simd_count_if`, `_simd_iota` and `simd_add_arrays` /
#     `simd_min_arrays` / `simd_max_arrays` over 4 native widths plus 3
#     elements, each against a scalar loop, so their SIMD loop and their
#     scalar tail both run at any width. The cases of test_simd_helpers have
#     at most 11 elements: no whole chunk of an int32 or int64 at a 64-byte
#     width.
# =============================================================================

from std.sys import simd_width_of
from std.testing import TestSuite, assert_equal

from simd_ops.simd_helpers import (
    _simd_count_if,
    _simd_iota,
    _simd_min,
    _simd_sum,
    simd_add_arrays,
    _simd_max,
    simd_min_arrays,
    simd_max_arrays,
)
from std.memory.alloc import unsafe_alloc


def _sweep_min_max[
    dtype: DType
](low: Scalar[dtype], high: Scalar[dtype]) raises:
    """Puts `low`, then `high`, at each position of 4 native widths plus 3
    elements whose other values lie in 10..110, and checks that `_simd_min`
    finds `low` and `_simd_max` finds `high`. Needs low < 10 and high > 110."""
    comptime width = simd_width_of[dtype]()
    comptime n = 4 * width + 3
    var ptr = unsafe_alloc[Scalar[dtype]](n)
    for pos in range(n):
        for i in range(n):
            # 10..110 at any width, so the values fit an int8; 7 and 101 are
            # coprime, so neighbouring values differ and no chunk is uniform.
            ptr.unsafe_store[width=1](i, Scalar[dtype](10 + (i * 7) % 101))
        ptr.unsafe_store[width=1](pos, low)
        assert_equal(
            _simd_min[dtype](ptr, n),
            low,
            String(dtype) + " min at " + String(pos) + " of " + String(n),
        )
        ptr.unsafe_store[width=1](pos, high)
        assert_equal(
            _simd_max[dtype](ptr, n),
            high,
            String(dtype) + " max at " + String(pos) + " of " + String(n),
        )
    ptr.unsafe_free()


def _sweep_min_max_small_and_extreme[dtype: DType]() raises:
    """Both sweeps for one dtype: extremes just outside the fill values, and
    the dtype's lowest and highest finite values."""
    _sweep_min_max[dtype](Scalar[dtype](1), Scalar[dtype](120))
    _sweep_min_max[dtype](
        Scalar[dtype].MIN_FINITE, Scalar[dtype].MAX_FINITE
    )


def test_min_max_every_position() raises:
    _sweep_min_max_small_and_extreme[DType.int32]()
    _sweep_min_max_small_and_extreme[DType.int64]()
    _sweep_min_max_small_and_extreme[DType.int8]()
    _sweep_min_max_small_and_extreme[DType.float64]()
    _sweep_min_max_small_and_extreme[DType.uint8]()


def test_max_single() raises:
    var ptr = unsafe_alloc[Scalar[DType.int64]](1)
    ptr.unsafe_store[width=1](0, Scalar[DType.int64](-42))
    assert_equal(_simd_max[DType.int64](ptr, 1), Scalar[DType.int64](-42))
    ptr.unsafe_free()


def test_min_max_arrays_zero_and_one() raises:
    var dst = unsafe_alloc[Scalar[DType.int32]](1)
    var src = unsafe_alloc[Scalar[DType.int32]](1)
    # n = 0: neither fold may touch dst, whichever way src compares.
    dst.unsafe_store[width=1](0, Scalar[DType.int32](5))
    src.unsafe_store[width=1](0, Scalar[DType.int32](1))
    simd_min_arrays[DType.int32](dst, src, 0)
    assert_equal(dst.unsafe_load[width=1](0), Scalar[DType.int32](5), "min n=0")
    src.unsafe_store[width=1](0, Scalar[DType.int32](9))
    simd_max_arrays[DType.int32](dst, src, 0)
    assert_equal(dst.unsafe_load[width=1](0), Scalar[DType.int32](5), "max n=0")
    # n = 1: one scalar-tail element.
    src.unsafe_store[width=1](0, Scalar[DType.int32](1))
    simd_min_arrays[DType.int32](dst, src, 1)
    assert_equal(dst.unsafe_load[width=1](0), Scalar[DType.int32](1), "min n=1")
    src.unsafe_store[width=1](0, Scalar[DType.int32](9))
    simd_max_arrays[DType.int32](dst, src, 1)
    assert_equal(dst.unsafe_load[width=1](0), Scalar[DType.int32](9), "max n=1")
    dst.unsafe_free()
    src.unsafe_free()


def _width_loops[dtype: DType]() raises:
    """H4 for one dtype: every value is at most 4 * n (the sum), so an int32
    holds it at any width."""
    comptime width = simd_width_of[dtype]()
    comptime n = 4 * width + 3
    var a = unsafe_alloc[Scalar[dtype]](n)
    var b = unsafe_alloc[Scalar[dtype]](n)
    var dst = unsafe_alloc[Scalar[dtype]](n)
    var what = String(dtype) + " n=" + String(n)

    # a cycles 0..4 and b 0..6, so a < b, a == b and a > b all occur, in every
    # chunk and in the tail.
    var want_sum = 0
    var want_count = 0
    for i in range(n):
        a.unsafe_store[width=1](i, Scalar[dtype](i % 5))
        b.unsafe_store[width=1](i, Scalar[dtype]((i * 3) % 7))
        want_sum += i % 5
        if i % 5 > 2:
            want_count += 1
    assert_equal(
        _simd_sum[dtype](a, n), Scalar[dtype](want_sum), what + " sum"
    )
    assert_equal(
        _simd_count_if[dtype](a, n, Scalar[dtype](2)),
        want_count,
        what + " count_if > 2",
    )

    _simd_iota[dtype](dst, n, Scalar[dtype](5))
    for i in range(n):
        assert_equal(
            dst.unsafe_load[width=1](i),
            Scalar[dtype](5 + i),
            what + " iota at " + String(i),
        )

    for i in range(n):
        dst.unsafe_store[width=1](i, a.unsafe_load[width=1](i))
    simd_add_arrays[dtype](dst, b, n)
    for i in range(n):
        assert_equal(
            dst.unsafe_load[width=1](i),
            Scalar[dtype](i % 5 + (i * 3) % 7),
            what + " add at " + String(i),
        )

    for i in range(n):
        dst.unsafe_store[width=1](i, a.unsafe_load[width=1](i))
    simd_min_arrays[dtype](dst, b, n)
    for i in range(n):
        assert_equal(
            dst.unsafe_load[width=1](i),
            Scalar[dtype](min(i % 5, (i * 3) % 7)),
            what + " min at " + String(i),
        )

    for i in range(n):
        dst.unsafe_store[width=1](i, a.unsafe_load[width=1](i))
    simd_max_arrays[dtype](dst, b, n)
    for i in range(n):
        assert_equal(
            dst.unsafe_load[width=1](i),
            Scalar[dtype](max(i % 5, (i * 3) % 7)),
            what + " max at " + String(i),
        )
    a.unsafe_free()
    b.unsafe_free()
    dst.unsafe_free()


def test_width_loops() raises:
    _width_loops[DType.int32]()
    _width_loops[DType.int64]()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

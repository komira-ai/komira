# =============================================================================
# row_sample — the EXPR_ROW_SAMPLE kernels over INT64 id columns
# =============================================================================
#
# Three column kernels over the scalar hash of `hashing.row_sample`:
#
#   * `row_sample_key_array(seed, ids)`        -> INT64, the row's sort key
#     (`hashing.row_sample_key`: the signed order of keys is the unsigned order
#     of the hash);
#   * `row_sample_in_range_array(seed, lo, hi, has_hi, ids)` -> BOOLEAN, whether
#     the row's hash lies in `[lo, hi)` (`has_hi` False: no upper bound);
#   * `row_sample_mix_array(a, b)`             -> INT64, the hash of the pair
#     (`hashing.row_sample_mix`).
#
# NULL IN, NULL OUT: a row whose id is NULL (for MIX: whose `a` or `b` is NULL)
# comes back NULL with data 0 / false; its payload is never hashed. A sliced
# input keeps its validity window: the arrays are read through the offset-aware
# `get` / `is_null`, and the answer starts at offset 0. The output carries a
# validity bitmap only when an input does.
#
# Ids are Int64 whose bits are the identity, so a negative id hashes its
# two's-complement bytes (the scalar functions bitcast, never convert).
# =============================================================================

from arrow.boolean_array import BooleanArray
from arrow.primitive_array import PrimitiveArray
from hashing import row_sample_in_range, row_sample_key, row_sample_mix


def _i64_out(n: Int, nullable: Bool) -> PrimitiveArray[DType.int64]:
    if nullable:
        return PrimitiveArray[DType.int64].allocate_nullable(n)
    return PrimitiveArray[DType.int64].allocate(n)


def row_sample_key_array(
    seed: UInt64, ids: PrimitiveArray[DType.int64]
) raises -> PrimitiveArray[DType.int64]:
    """The sort key of each id under `seed`; a NULL id gives a NULL key."""
    var n = ids.length
    var out = _i64_out(n, Bool(ids.validity))
    for i in range(n):
        if ids.is_null(i):
            out._set_null(i)
            continue
        out.set(i, row_sample_key(seed, ids.get(i)))
    return out^


def row_sample_in_range_array(
    seed: UInt64,
    lo: UInt64,
    hi: UInt64,
    has_hi: Bool,
    ids: PrimitiveArray[DType.int64],
) raises -> BooleanArray:
    """Whether each id's hash under `seed` lies in `[lo, hi)` (no upper bound
    when `has_hi` is False); a NULL id gives NULL (data bit 0)."""
    var n = ids.length
    var out: BooleanArray
    if ids.validity:
        out = BooleanArray.allocate_nullable(n)
    else:
        out = BooleanArray.allocate(n)
    for i in range(n):
        if ids.is_null(i):
            out._set_null(i)
            continue
        out.set(i, row_sample_in_range(seed, lo, hi, has_hi, ids.get(i)))
    return out^


def row_sample_mix_array(
    a: PrimitiveArray[DType.int64], b: PrimitiveArray[DType.int64]
) raises -> PrimitiveArray[DType.int64]:
    """The mix of each pair `(a[i], b[i])`; NULL when either side is NULL.
    Raises when the two arrays differ in length."""
    if a.length != b.length:
        raise Error(
            "row_sample_mix_array: operand lengths differ ("
            + String(a.length)
            + " vs "
            + String(b.length)
            + ")"
        )
    var n = a.length
    var out = _i64_out(n, Bool(a.validity) or Bool(b.validity))
    for i in range(n):
        if a.is_null(i) or b.is_null(i):
            out._set_null(i)
            continue
        out.set(i, row_sample_mix(a.get(i), b.get(i)))
    return out^

# =============================================================================
# row_sample.mojo — the hash behind the row sample, sample version 1
# =============================================================================
#
# The row-sample expression (`EXPR_ROW_SAMPLE`) keeps a row when a 64-bit hash
# of its id falls in a range. This file holds that hash and the three things
# built on it. Sample version 1 is this file's behaviour; the version is part
# of the format, because a persisted plan and a persisted sample name the rows
# they kept by these bits. Changing ANY bit of any function here (the hash, the
# byte order, the seed handling, the key flip, the range rule) is sample
# version 2, never an edit of version 1: a reader of a plan that declares
# version 1 must keep getting version 1's rows.
#
# Definitions (all integers; ids are `Int64` whose bits are the `UInt64`
# identity, so every Int64 <-> UInt64 step is a BITCAST, never a value
# conversion: a negative id hashes its two's-complement bytes):
#
#   * `row_sample_hash(seed, id)` is H = xxh3_64(seed, le64(id)): xxh3-64 with
#     the 64-bit `seed` over the 8 little-endian bytes of `id`.
#   * `row_sample_key(seed, id)` is H xor 2^63 read as Int64. Flipping the top
#     bit maps unsigned order of H onto signed order of the key, so a sort by
#     key is a sort by H.
#   * `row_sample_in_range(seed, lo, hi, has_hi, id)` is `lo <= H` and, when
#     `has_hi`, `H < hi`, compared unsigned. `has_hi` False means no upper
#     bound (the last split of a range), because `hi = 0` is a real bound that
#     keeps nothing and so cannot stand for "none".
#   * `row_sample_mix(a, b)` is xxh3_64(0, le64(a) || le64(b)) read as Int64:
#     16 bytes, seed 0, order-sensitive.
#
# None of these raises: the inputs are 8 or 16 bytes, below the 240-byte cap
# of the xxh3 entries. The bytes are built in a small buffer and hashed
# through the module-private dispatcher, so no refusal path exists.
# =============================================================================

from std.memory import bitcast

from .xxh3 import _xxh3_64_dispatch


comptime ROW_SAMPLE_VERSION: UInt32 = 1
"""The sample version of this file's behaviour; a change of any bit is version 2."""

comptime ROW_SAMPLE_KEY_FLIP: UInt64 = 0x8000000000000000
"""2^63: xor-ed into H so that the signed order of keys is the unsigned order of H."""


def _put_le64(mut buf: List[UInt8], at: Int, value: UInt64):
    """Write `value` as 8 little-endian bytes into `buf[at..at+8]`."""
    for i in range(8):
        buf[at + i] = UInt8(Int((value >> UInt64(8 * i)) & UInt64(0xFF)))


def _xxh3_of_buffer(buf: List[UInt8], seed: UInt64) -> UInt64:
    """xxh3-64 of the whole of `buf` (8 or 16 bytes here) with `seed`."""
    # SAFETY: `buf.unsafe_ptr()` is valid for the borrow of `buf`, which
    # outlives this call; the dispatcher reads exactly `len(buf)` bytes from
    # offset 0, and every caller passes 8 or 16 bytes (at most 240, the
    # dispatcher's cap). The pointer has the concrete origin of `buf`.
    return _xxh3_64_dispatch(buf.unsafe_ptr(), len(buf), seed)


def row_sample_hash(seed: UInt64, id: Int64) -> UInt64:
    """H = xxh3_64(seed, le64(id)); the id's bits are hashed as they are."""
    var buf = List[UInt8](length=8, fill=0)
    _put_le64(buf, 0, bitcast[DType.uint64](id))
    return _xxh3_of_buffer(buf, seed)


def row_sample_key(seed: UInt64, id: Int64) -> Int64:
    """H xor 2^63 as Int64: the signed order of keys is the unsigned order of H."""
    return bitcast[DType.int64](row_sample_hash(seed, id) ^ ROW_SAMPLE_KEY_FLIP)


def row_sample_in_range(
    seed: UInt64, lo: UInt64, hi: UInt64, has_hi: Bool, id: Int64
) -> Bool:
    """`lo <= H` and, when `has_hi`, `H < hi`, compared unsigned.

    `has_hi` False means no upper bound, and then `hi` is not read.
    """
    var h = row_sample_hash(seed, id)
    if h < lo:
        return False
    return (not has_hi) or h < hi


def row_sample_mix(a: Int64, b: Int64) -> Int64:
    """xxh3_64(0, le64(a) || le64(b)) as Int64: 16 bytes, order-sensitive."""
    var buf = List[UInt8](length=16, fill=0)
    _put_le64(buf, 0, bitcast[DType.uint64](a))
    _put_le64(buf, 8, bitcast[DType.uint64](b))
    return bitcast[DType.int64](_xxh3_of_buffer(buf, UInt64(0)))

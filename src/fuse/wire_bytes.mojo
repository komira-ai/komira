# =============================================================================
# fuse/wire_bytes.mojo — the integers of a wire struct, read from and written
# to bytes, little-endian.
# =============================================================================
#
# The kernel reads and writes the structs of `fuse.h` in the host's byte
# order. komira's Linux release platforms (x86_64 and arm64) are
# little-endian, so the package reads and writes little-endian explicitly,
# one byte at a time: a struct needs no alignment and no pointer cast.
#
# The readers take the offset of the field; the caller has checked that the
# struct's bytes are there (`_need`). The writers append.
# =============================================================================

from fuse.error import FuseError, FuseRefusal


def _need(bytes: Span[UInt8, _], size: Int, what: StaticString) raises FuseError:
    """Refuses `SHORT_BODY` when `bytes` is shorter than the `size` bytes of
    the struct `what` (its `fuse.h` name)."""
    if len(bytes) < size:
        raise FuseError(
            FuseRefusal.SHORT_BODY,
            String(what)
            + " has "
            + String(len(bytes))
            + " bytes; it needs "
            + String(size),
        )


def _u16(bytes: Span[UInt8, _], at: Int) -> UInt16:
    return UInt16(bytes[at]) | (UInt16(bytes[at + 1]) << 8)


def _u32(bytes: Span[UInt8, _], at: Int) -> UInt32:
    return (
        UInt32(bytes[at])
        | (UInt32(bytes[at + 1]) << 8)
        | (UInt32(bytes[at + 2]) << 16)
        | (UInt32(bytes[at + 3]) << 24)
    )


def _u64(bytes: Span[UInt8, _], at: Int) -> UInt64:
    return UInt64(_u32(bytes, at)) | (UInt64(_u32(bytes, at + 4)) << 32)


def _i32(bytes: Span[UInt8, _], at: Int) -> Int32:
    return _u32(bytes, at).cast[DType.int32]()


def _put_u16(mut out: List[UInt8], value: UInt16):
    out.append(UInt8(value & 0xFF))
    out.append(UInt8(value >> 8))


def _put_u32(mut out: List[UInt8], value: UInt32):
    for i in range(4):
        out.append(UInt8((value >> UInt32(8 * i)) & 0xFF))


def _put_u64(mut out: List[UInt8], value: UInt64):
    for i in range(8):
        out.append(UInt8((value >> UInt64(8 * i)) & 0xFF))


def _put_i32(mut out: List[UInt8], value: Int32):
    _put_u32(out, value.cast[DType.uint32]())


def _put_zeros(mut out: List[UInt8], count: Int):
    """Padding and unused fields: written as zeros."""
    for _ in range(count):
        out.append(0)

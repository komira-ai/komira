# =============================================================================
# komira_corpus_answer/_reads.mojo -- checked reads of a column's buffers.
# =============================================================================
#
# The answer writer reads the Arrow buffers itself (the values buffer through
# `values_view_native`, offsets through the column's offsets buffer, honouring
# the column's slice offset). Every offset and length is checked against its
# buffer before a read, so a malformed column is a named error, not a stray
# read.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from byte_buffer.heap_region import HeapRegion


def _text_of(bytes: List[UInt8]) -> String:
    """The string whose UTF-8 bytes these are (an Arrow string column holds
    well-formed UTF-8)."""
    return String(unsafe_from_utf8=Span(bytes))


def _phys(col: Column[HeapRegion], row: Int) -> Int:
    """The physical index of logical row `row`: the one place a column's slice
    offset is applied (validity applies it inside `is_null_at`)."""
    return col.offset() + row


def _need_values(col: Column[HeapRegion], nbytes: Int, name: String) raises:
    var have = col.values_view_native().len()
    if have < nbytes:
        raise Error(
            'column "' + name + '": values buffer holds ' + String(have)
            + " bytes, the rows need " + String(nbytes)
        )


def _offset_at(col: Column[HeapRegion], i: Int, wide: Bool, name: String) raises -> Int:
    """Entry `i` (physical) of the offsets buffer: Int32, or Int64 when
    `wide`. A RecordBatch holds an offsets buffer long enough for its rows
    (RecordBatchBuilder refuses one that is not)."""
    if not col._offsets:
        raise Error('column "' + name + '": no offsets buffer')
    ref buf = col._offsets.value()
    var w = 8 if wide else 4
    if wide:
        return Int(buf.read_i64_le_at(i * w))
    return Int(buf.read_i32_le_at(i * w))


def _span(
    col: Column[HeapRegion], row: Int, wide: Bool, limit: Int, name: String
) raises -> Tuple[Int, Int]:
    """[start, end) of logical row `row` by the offsets buffer, checked to be
    ordered and within `limit`."""
    var p = _phys(col, row)
    var start = _offset_at(col, p, wide, name)
    var end = _offset_at(col, p + 1, wide, name)
    if start < 0 or end < start or end > limit:
        raise Error(
            'column "' + name + '" row ' + String(row) + ": offsets ["
            + String(start) + ", " + String(end) + ") out of bounds "
            + String(limit)
        )
    return (start, end)


def _width(t: ArrowType) -> Int:
    """Bytes per value of a fixed-width type the corpus spells (an integer,
    float32/64, a date, a time, a timestamp, a decimal), 0 for any other."""
    if t == ArrowType.INT8 or t == ArrowType.UINT8:
        return 1
    if t == ArrowType.INT16 or t == ArrowType.UINT16:
        return 2
    if (
        t == ArrowType.INT32 or t == ArrowType.UINT32 or t == ArrowType.FLOAT32
        or t == ArrowType.DATE32 or t == ArrowType.TIME32_S
        or t == ArrowType.TIME32_MS
    ):
        return 4
    if (
        t == ArrowType.INT64 or t == ArrowType.UINT64 or t == ArrowType.FLOAT64
        or t == ArrowType.DATE64 or t == ArrowType.TIME64_US
        or t == ArrowType.TIME64_NS or t.is_timestamp()
    ):
        return 8
    if t == ArrowType.DECIMAL128:
        return 16
    if t == ArrowType.DECIMAL256:
        return 32
    return 0

# =============================================================================
# test_ipc_temporal_types.mojo: the Arrow IPC readers give a temporal column
# the type its Schema names (unit, bit width, timezone), not a default one.
# =============================================================================
#
# One batch of every temporal type a file can carry is written with the
# `arrow_ipc` encoders (File and Stream grammars) and read back through each
# reader entry module of the package: the bytes File reader, the codec File
# reader, the memory-mapped File reader and the Stream reader. For each reader
# the result must carry, per column, the exact ArrowType and timezone that
# were written, and every cell and validity bit must equal the batch that was
# written. A reader that mapped every Date to DATE32, every Time to TIME32_MS,
# every Timestamp to TIMESTAMP_US or every Duration to DURATION_US fails the
# type check, and would decode 8-byte values as 4-byte ones.
#
# Interval: a YEAR_MONTH column (4-byte cells) and a DAY_TIME column (8-byte
# cells) read back at the unit the file states.
# =============================================================================

from std.io import FileHandle
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from containers.slab import Slab
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_eos_bytes,
    arrow_ipc_file_magic_header,
    arrow_ipc_message_metadata_length,
    encode_footer_message,
    encode_record_batch_message,
    encode_schema_message,
)
from arrow_ipc.ipc_flatbuf import Block
from runtime_paths import test_tmpdir

from op_sources.arrow_file_reader import decode_arrow_ipc_auto
from op_sources.arrow_file_reader_codec import (
    decode_arrow_ipc_file_with_observed_codec,
)
from op_sources.arrow_file_reader_mmap import (
    decode_arrow_ipc_file_path_mmap,
    decode_arrow_ipc_file_path_mmap_chunked,
)
from op_sources.arrow_stream_reader import decode_arrow_ipc_stream
from op_sources.ipc_dict_cache import IpcDictCache

comptime _ROWS = 6
comptime _NO_STRICT = Int8(-2)


# ---------------------------------------------------------------------------
# Data. Row r of an int64-storage column holds 1_000_000_007 * (r + 1) + k, k
# the column's own offset, so a unit that is read as another one changes the
# bytes the comparison sees. Row 2 of every column is NULL.
# ---------------------------------------------------------------------------


def _col64(arrow_type: ArrowType, k: Int) raises -> Column[HeapRegion]:
    var a = PrimitiveArray[DType.int64].allocate_nullable(_ROWS)
    for r in range(_ROWS):
        if r == 2:
            a._set_null(r)
        else:
            a.set(r, Int64(1000000007 * (r + 1) + k))
    return Column.from_primitive_with_arrow_type[DType.int64](a^, arrow_type)


def _col32(arrow_type: ArrowType, k: Int) raises -> Column[HeapRegion]:
    var a = PrimitiveArray[DType.int32].allocate_nullable(_ROWS)
    for r in range(_ROWS):
        if r == 2:
            a._set_null(r)
        else:
            a.set(r, Int32(70000 * (r + 1) + k))
    return Column.from_primitive_with_arrow_type[DType.int32](a^, arrow_type)


def _columns() raises -> Slab[Column[HeapRegion]]:
    var cols = Slab[Column[HeapRegion]]()
    cols.append(_col64(ArrowType.TIMESTAMP_NS, 1))
    cols.append(_col64(ArrowType.TIMESTAMP_NS, 2))
    cols.append(_col64(ArrowType.TIMESTAMP_US, 3))
    cols.append(_col64(ArrowType.TIMESTAMP_MS, 4))
    cols.append(_col64(ArrowType.TIMESTAMP_S, 5))
    cols.append(_col32(ArrowType.DATE32, 6))
    cols.append(_col64(ArrowType.DATE64, 7))
    cols.append(_col32(ArrowType.TIME32_S, 8))
    cols.append(_col32(ArrowType.TIME32_MS, 9))
    cols.append(_col64(ArrowType.TIME64_US, 10))
    cols.append(_col64(ArrowType.TIME64_NS, 11))
    cols.append(_col64(ArrowType.DURATION_S, 12))
    cols.append(_col64(ArrowType.DURATION_MS, 13))
    cols.append(_col64(ArrowType.DURATION_US, 14))
    cols.append(_col64(ArrowType.DURATION_NS, 15))
    cols.append(_col32(ArrowType.INTERVAL_YEAR_MONTH, 16))
    cols.append(_col64(ArrowType.INTERVAL_DAY_TIME, 17))
    return cols^


def _names() -> List[String]:
    return [
        String("ts_ns_utc"),
        String("ts_ns"),
        String("ts_us"),
        String("ts_ms"),
        String("ts_s"),
        String("d32"),
        String("d64"),
        String("t32_s"),
        String("t32_ms"),
        String("t64_us"),
        String("t64_ns"),
        String("dur_s"),
        String("dur_ms"),
        String("dur_us"),
        String("dur_ns"),
        String("iv_ym"),
        String("iv_dt"),
    ]


def _types() -> List[ArrowType]:
    return [
        ArrowType.TIMESTAMP_NS,
        ArrowType.TIMESTAMP_NS,
        ArrowType.TIMESTAMP_US,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_S,
        ArrowType.DATE32,
        ArrowType.DATE64,
        ArrowType.TIME32_S,
        ArrowType.TIME32_MS,
        ArrowType.TIME64_US,
        ArrowType.TIME64_NS,
        ArrowType.DURATION_S,
        ArrowType.DURATION_MS,
        ArrowType.DURATION_US,
        ArrowType.DURATION_NS,
        ArrowType.INTERVAL_YEAR_MONTH,
        ArrowType.INTERVAL_DAY_TIME,
    ]


def _tz(index: Int) -> String:
    if index == 0:
        return String("UTC")
    if index == 3:
        return String("America/Los_Angeles")
    return String("")


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    var names = _names()
    var types = _types()
    for i in range(len(names)):
        if types[i].is_timestamp():
            sb.add_field(Field.timestamp(names[i], types[i], _tz(i), True))
        else:
            sb.add_field(Field(names[i], types[i], True))
    return sb.build()


def _expected() raises -> RecordBatch:
    var cols = _columns()
    var bb = RecordBatchBuilder()
    while len(cols) > 0:
        bb.add_column(cols.take_at(0))
    return bb.build(_schema())


# ---------------------------------------------------------------------------
# Writers: the Stream and File grammars from the encoder's pieces.
# ---------------------------------------------------------------------------


def _append(mut out: List[UInt8], b: SharedAlignedBuffer[HeapRegion]):
    for i in range(b.len()):
        out.append(b.read_u8_at(i))


def _stream_bytes() raises -> List[UInt8]:
    var out = List[UInt8]()
    _append(out, encode_schema_message(_schema()))
    _append(out, encode_record_batch_message(_columns()))
    _append(out, arrow_ipc_eos_bytes())
    return out^


def _file_bytes() raises -> List[UInt8]:
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    _append(out, encode_schema_message(_schema()))
    var frame = encode_record_batch_message(_columns())
    var meta = Int(arrow_ipc_message_metadata_length(frame))
    var blocks = List[Block]()
    blocks.append(
        Block(
            offset=Int64(len(out)),
            meta_data_length=Int32(meta),
            body_length=Int64(frame.len() - meta),
        )
    )
    _append(out, frame)
    _append(out, encode_footer_message(_schema(), List[Block](), blocks^))
    return out^


def _write(name: String, bytes: List[UInt8]) raises -> String:
    var path = test_tmpdir() + "/" + name
    var h = FileHandle(path, "w")
    h.write_bytes(Span(bytes))
    h^.close()
    return path^


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------


def _cells_differ[
    dtype: DType
](want: RecordBatch, got: RecordBatch, c: Int) raises -> String:
    """The first cell of column `c` whose validity or value differs, or ""."""
    var a = want.column_at(c).as_primitive[dtype]()
    var b = got.column_at(c).as_primitive[dtype]()
    for r in range(want.num_rows()):
        if a.is_null(r) != b.is_null(r):
            return "validity differs at row " + String(r)
        if not a.is_null(r) and a.get(r) != b.get(r):
            return (
                "value differs at row " + String(r) + ": wrote "
                + String(a.get(r)) + ", read " + String(b.get(r))
            )
    return String("")


def _check(got: RecordBatch, what: String) raises:
    var types = _types()
    var names = _names()
    var want = _expected()
    assert_equal(got.num_columns(), len(names), what + ": column count")
    assert_equal(got.num_rows(), _ROWS, what + ": row count")
    for i in range(len(names)):
        assert_equal(got.schema.field_name(i), names[i], what + ": name")
        assert_true(
            got.column_arrow_type(i) == types[i],
            what + ": '" + names[i] + "' read as "
            + String(got.column_arrow_type(i)) + ", written as "
            + String(types[i]),
        )
        assert_equal(
            got.schema.field_tz(i), _tz(i), what + ": timezone of " + names[i]
        )
        var diff: String
        if (
            types[i] == ArrowType.DATE32
            or types[i] == ArrowType.TIME32_S
            or types[i] == ArrowType.TIME32_MS
            or types[i] == ArrowType.INTERVAL_YEAR_MONTH
        ):
            diff = _cells_differ[DType.int32](want, got, i)
        else:
            diff = _cells_differ[DType.int64](want, got, i)
        assert_equal(diff, "", what + ": column '" + names[i] + "'")


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------


def test_bytes_file_reader_keeps_unit_width_and_timezone() raises:
    _check(decode_arrow_ipc_auto(_file_bytes()), "bytes file reader")


def test_codec_file_reader_keeps_unit_width_and_timezone() raises:
    var cache = IpcDictCache()
    var observed = Int8(-3)
    _check(
        decode_arrow_ipc_file_with_observed_codec(
            _file_bytes(), cache, observed, _NO_STRICT
        ),
        "codec file reader",
    )


def test_mmap_file_reader_keeps_unit_width_and_timezone() raises:
    var path = _write("temporal_types.arrow", _file_bytes())
    var cache = IpcDictCache()
    _check(decode_arrow_ipc_file_path_mmap(path, cache), "mmap file reader")


def test_mmap_chunked_reader_keeps_unit_width_and_timezone() raises:
    var path = _write("temporal_types_chunked.arrow", _file_bytes())
    var cache = IpcDictCache()
    var blocks = decode_arrow_ipc_file_path_mmap_chunked(path, cache)
    assert_equal(len(blocks), 1)
    _check(blocks.take_at(0), "mmap chunked reader")


def test_stream_reader_keeps_unit_width_and_timezone() raises:
    _check(decode_arrow_ipc_stream(_stream_bytes()), "stream reader")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# arrow_ipc_file_facts.mojo -- what a scan needs to know about one Arrow IPC
# File before it binds it: the columns it can read, and the body codec.
# =============================================================================
#
# `read_arrow_ipc_file_facts(path)` reads the head magic, the footer and the
# metadata of the first record batch, and nothing of any body. It answers:
#
#   - `schema`: the footer's schema at exact types (unit, bit width, timezone),
#     every column one a scan can read;
#   - `codec_id`: the body codec of the first record batch, as Arrow's
#     CompressionType: -1 none, 0 LZ4_FRAME, 1 ZSTD; -1 when the file has no
#     record batch.
#
# It refuses, by name, a file that is not an Arrow IPC File (an Arrow IPC
# stream, a Parquet file, a truncated file) and a column of a type a scan does
# not serve. The types a scan serves are listed in `_served`; a type not listed
# there is refused, so a new Arrow type is never read until it is added here
# after the decoder (`arrow_ipc.ipc_decoder_dispatch`) is known to decode it.
#
# Served: bool, int8..int64, uint8..uint64, float32, float64, utf8,
# large_utf8 (served as string: the scan narrows its offsets to 32 bits),
# binary, date32, date64, timestamp (s, ms, us, ns,
# with or without a timezone), time32 (s, ms), time64 (us, ns), and a
# dictionary of utf8 values with 32- or 64-bit indices (served as string: the
# readers expand it).
# Refused: large_binary (the engine cannot cut it into morsels yet), null,
# float16, duration, interval, decimal, every nested, view,
# fixed-size, union, map and run-end type, a dictionary of any other value
# type, and a dictionary whose indices are not 32 or 64 bits wide (the decoder
# expands those two widths only).
# =============================================================================

from std.io import FileHandle

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow_ipc.ipc_decoder_dispatch import peek_record_batch_codec_from_frame
from arrow_ipc.ipc_flatbuf import (
    FieldDescriptor,
    flatbuf_reader_over,
    read_footer,
    read_schema,
    read_type_decimal,
    read_type_floating_point,
    TYPE_BINARY,
    TYPE_BINARY_VIEW,
    TYPE_BOOL,
    TYPE_DATE,
    TYPE_DECIMAL,
    TYPE_DURATION,
    TYPE_FIXED_SIZE_BINARY,
    TYPE_FIXED_SIZE_LIST,
    TYPE_FLOATING_POINT,
    TYPE_INT,
    TYPE_INTERVAL,
    TYPE_LARGE_BINARY,
    TYPE_LARGE_LIST,
    TYPE_LARGE_LIST_VIEW,
    TYPE_LARGE_UTF8,
    TYPE_LIST,
    TYPE_LIST_VIEW,
    TYPE_MAP,
    TYPE_NULL,
    TYPE_RUN_END_ENCODED,
    TYPE_STRUCT_,
    TYPE_TIME,
    TYPE_TIMESTAMP,
    TYPE_UNION,
    TYPE_UTF8,
    TYPE_UTF8_VIEW,
)
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from op_sources.ipc_stream_frames import (
    _ipc_field_to_arrow_type,
    _ipc_schema_desc_to_komira_schema,
)

comptime _HEAD_BYTES = 8
comptime _TAIL_BYTES = 10  # i32 footer length + the 6-byte ARROW1 trailer
comptime _FRAME_PREFIX_BYTES = 8  # continuation marker + i32 metadata length


struct ArrowIpcFileFacts(Movable):
    """The schema and first-batch body codec of one Arrow IPC File.

    `schema` holds the footer's columns at exact types; `codec_id` is Arrow's
    CompressionType of the first record batch (-1 none, 0 LZ4_FRAME, 1 ZSTD),
    -1 when the file has no record batch.
    """

    var schema: Schema
    var codec_id: Int8

    def __init__(out self, var schema: Schema, codec_id: Int8):
        self.schema = schema^
        self.codec_id = codec_id


def read_arrow_ipc_file_facts(path: String) raises -> ArrowIpcFileFacts:
    """Read the schema and the first batch's body codec of the Arrow IPC File
    at `path`, refusing by name a file or a column a scan does not serve.

    Raises:
        `arrow ipc: '<path>' cannot be opened: <reason>` for a file that does
        not open; `... is not an Arrow IPC file ...` for a file that does not
        start and end with ARROW1 (an Arrow IPC stream among them);
        `... has a footer that cannot be read: <reason>`;
        `... has a first record batch that ...`;
        `... has column '<name>' of type <type>, which komira does not read`.
    """
    var fh = _open(path)
    var facts = _facts_of(path, fh)
    fh^.close()
    return facts^


def _facts_of(path: String, mut fh: FileHandle) raises -> ArrowIpcFileFacts:
    var head = String("arrow ipc: '") + path + "' "
    var size = _file_size(fh)
    if size < _HEAD_BYTES + _TAIL_BYTES or not _has_magic(fh, size):
        raise Error(_not_a_file(path))

    var tail = _read_at(fh, size - _TAIL_BYTES, _TAIL_BYTES)
    var footer_len = (
        Int(tail[0])
        | (Int(tail[1]) << 8)
        | (Int(tail[2]) << 16)
        | (Int(tail[3]) << 24)
    )
    if footer_len <= 0 or footer_len > size - _TAIL_BYTES - _HEAD_BYTES:
        raise Error(
            head
            + "has a footer that cannot be read: its length "
            + String(footer_len)
            + " does not fit a file of "
            + String(size)
            + " bytes"
        )
    var footer_start = size - _TAIL_BYTES - footer_len
    var footer_fb = _heap_buffer(_read_at(fh, footer_start, footer_len))
    var footer = _parse_footer(path, footer_fb)

    var codec = Int8(-1)
    if footer.first_block_offset >= 0:
        if (
            footer.first_block_offset < _HEAD_BYTES
            or footer.first_block_meta < _FRAME_PREFIX_BYTES
            or footer.first_block_offset + footer.first_block_meta > footer_start
        ):
            raise Error(
                head + "has a first record batch that lies outside the file"
            )
        var frame = _heap_buffer(
            _read_at(fh, footer.first_block_offset, footer.first_block_meta)
        )
        try:
            codec = peek_record_batch_codec_from_frame(frame)
        except e:
            raise Error(
                head
                + "has a first record batch whose metadata cannot be read: "
                + String(e)
            )
    return footer^.into_facts(codec)


struct _ParsedFooter(Movable):
    var schema: Schema
    var first_block_offset: Int  # -1 when the file has no record batch
    var first_block_meta: Int

    def __init__(
        out self, var schema: Schema, first_block_offset: Int, first_block_meta: Int
    ):
        self.schema = schema^
        self.first_block_offset = first_block_offset
        self.first_block_meta = first_block_meta

    def into_facts(deinit self, codec: Int8) -> ArrowIpcFileFacts:
        return ArrowIpcFileFacts(self.schema^, codec)


def _parse_footer(
    path: String, footer_fb: SharedAlignedBuffer[HeapRegion]
) raises -> _ParsedFooter:
    """The footer's schema, every column checked as served, and the first
    record batch's block. Any failure names the path."""
    try:
        var reader = flatbuf_reader_over(footer_fb)
        var footer = read_footer(reader, reader.read_root_offset())
        var desc = read_schema(reader, footer.schema_table_pos)
        for i in range(len(desc.fields)):
            _check_served(path, desc.fields[i], footer_fb)
        var schema = _large_strings_as_strings(
            _ipc_schema_desc_to_komira_schema(desc, footer_fb)
        )
        if len(footer.record_batches) == 0:
            return _ParsedFooter(schema^, -1, 0)
        ref first = footer.record_batches[0]
        return _ParsedFooter(
            schema^, Int(first.offset), Int(first.meta_data_length)
        )
    except e:
        var msg = String(e)
        if msg.startswith("arrow ipc: "):
            raise Error(msg)
        raise Error(
            "arrow ipc: '"
            + path
            + "' has a footer that cannot be read: "
            + msg
        )


def _open(path: String) raises -> FileHandle:
    try:
        return FileHandle(path, "r")
    except e:
        raise Error(
            "arrow ipc: '" + path + "' cannot be opened: " + String(e)
        )


# ---------------------------------------------------------------------------
# File reads
# ---------------------------------------------------------------------------


def _not_a_file(path: String) -> String:
    return (
        "arrow ipc: '"
        + path
        + "' is not an Arrow IPC file (it does not start and end with ARROW1);"
        " an Arrow IPC stream is not read"
    )


def _file_size(mut fh: FileHandle) raises -> Int:
    _ = fh.seek(0, 2)  # SEEK_END
    return Int(fh.seek(0, 1))  # SEEK_CUR is the position, the size here


def _read_at(mut fh: FileHandle, offset: Int, count: Int) raises -> List[UInt8]:
    _ = fh.seek(offset, 0)  # SEEK_SET
    return fh.read_bytes(count)


def _has_magic(mut fh: FileHandle, size: Int) raises -> Bool:
    var head = _read_at(fh, 0, 6)
    var tail = _read_at(fh, size - 6, 6)
    if len(head) != 6 or len(tail) != 6:
        return False
    var magic = String("ARROW1").as_bytes()
    for i in range(6):
        if head[i] != magic[i] or tail[i] != magic[i]:
            return False
    return True


def _heap_buffer(bytes: List[UInt8]) -> SharedAlignedBuffer[HeapRegion]:
    var n = len(bytes)
    var buf = SharedAlignedBuffer[HeapRegion].heap_owned(max(n, 1))
    if n > 0:
        buf.copy_from_span_at(0, Span(bytes))
    buf.set_length(n)
    return buf^


# ---------------------------------------------------------------------------
# The columns a scan serves
# ---------------------------------------------------------------------------


def _large_strings_as_strings(schema: Schema) raises -> Schema:
    """`schema` with every large_string field bound as string: the scan
    narrows such a column to 32-bit offsets, and refuses a batch whose data
    does not fit them."""
    var sb = SchemaBuilder()
    for i in range(schema.num_columns()):
        if schema.field_arrow_type(i) == ArrowType.LARGE_STRING:
            sb.add_field(
                Field(
                    schema.field_name(i),
                    ArrowType.STRING,
                    schema.field_nullable(i),
                )
            )
        else:
            sb.add_field(schema.field_at(i))
    return sb.build()


def _check_served(
    path: String,
    field: FieldDescriptor,
    metadata: SharedAlignedBuffer[HeapRegion],
) raises:
    """Raise `has column '<name>' of type <type>, which komira does not read`
    unless a scan serves the field."""
    if field.dictionary_encoding:
        ref de = field.dictionary_encoding.value()
        if field.type_tag != TYPE_UTF8:
            raise _refused(path, field, "dictionary<" + _type_name(field, metadata) + ">")
        if de.index_type_bit_width != 32 and de.index_type_bit_width != 64:
            raise _refused(
                path,
                field,
                "dictionary<utf8> with int"
                + String(de.index_type_bit_width)
                + " indices",
            )
        return
    if not _served(field.type_tag):
        raise _refused(path, field, _type_name(field, metadata))
    if field.type_tag == TYPE_FLOATING_POINT:
        var reader = flatbuf_reader_over(metadata)
        if Int(read_type_floating_point(reader, field.type_table_pos).precision) == 0:
            raise _refused(path, field, "float16")


def _served(tag: UInt8) -> Bool:
    """The type tags a scan serves; a tag not listed is refused. The units of
    Date, Time and Timestamp are checked by `_ipc_field_to_arrow_type`, which
    raises by name for a unit Arrow does not define."""
    return (
        tag == TYPE_BOOL
        or tag == TYPE_INT
        or tag == TYPE_FLOATING_POINT
        or tag == TYPE_UTF8
        or tag == TYPE_LARGE_UTF8
        or tag == TYPE_BINARY
        or tag == TYPE_DATE
        or tag == TYPE_TIME
        or tag == TYPE_TIMESTAMP
    )


def _refused(path: String, field: FieldDescriptor, type_name: String) -> Error:
    return Error(
        "arrow ipc: '"
        + path
        + "' has column '"
        + field.name
        + "' of type "
        + type_name
        + ", which komira does not read"
    )


def _type_name(
    field: FieldDescriptor, metadata: SharedAlignedBuffer[HeapRegion]
) raises -> String:
    """A readable Arrow name of the field's type (the value type for a
    dictionary field)."""
    var tag = field.type_tag
    if tag == TYPE_NULL:
        return "null"
    if tag == TYPE_DECIMAL:
        var reader = flatbuf_reader_over(metadata)
        if read_type_decimal(reader, field.type_table_pos).bit_width == 256:
            return "decimal256"
        return "decimal128"
    if tag == TYPE_DURATION:
        return "duration"
    if tag == TYPE_INTERVAL:
        return "interval"
    if tag == TYPE_LIST:
        return "list"
    if tag == TYPE_LARGE_LIST:
        return "large_list"
    if tag == TYPE_LIST_VIEW:
        return "list_view"
    if tag == TYPE_LARGE_LIST_VIEW:
        return "large_list_view"
    if tag == TYPE_FIXED_SIZE_LIST:
        return "fixed_size_list"
    if tag == TYPE_FIXED_SIZE_BINARY:
        return "fixed_size_binary"
    if tag == TYPE_STRUCT_:
        return "struct"
    if tag == TYPE_MAP:
        return "map"
    if tag == TYPE_UNION:
        return "union"
    if tag == TYPE_RUN_END_ENCODED:
        return "run_end_encoded"
    if tag == TYPE_LARGE_BINARY:
        return "large_binary"
    if tag == TYPE_UTF8_VIEW:
        return "utf8_view"
    if tag == TYPE_BINARY_VIEW:
        return "binary_view"
    if tag == TYPE_FLOATING_POINT:
        var reader = flatbuf_reader_over(metadata)
        if Int(read_type_floating_point(reader, field.type_table_pos).precision) == 0:
            return "float16"
    if _served(tag):
        return String(_ipc_field_to_arrow_type(field, metadata))
    return "type " + String(Int(tag))

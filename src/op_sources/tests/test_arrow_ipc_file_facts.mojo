# =============================================================================
# test_arrow_ipc_file_facts.mojo: what `read_arrow_ipc_file_facts` says about an
# Arrow IPC file, and what it refuses, by name.
# =============================================================================
#
# Files come from two places:
#   - files written with the `arrow_ipc` encoders (every served type with the
#     timezone, a file of no record batch, one batch at each body codec, an
#     Arrow IPC stream);
#   - footers written by hand with the flatbuffer writer, for the column types
#     the encoder cannot write (decimal, list, struct, view, union, map, a
#     dictionary of integers, ...), so each refusal names the type the file
#     states.
# Every refusal message is asserted by exact equality.
# =============================================================================

from std.io import FileHandle
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, Schema, SchemaBuilder
from compression.compression_codecs import Lz4Frame, Zstd
from containers.slab import Slab
from arrow_ipc.ipc_body_compression import encode_record_batch_message_compressed
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_eos_bytes,
    arrow_ipc_file_magic_header,
    arrow_ipc_message_metadata_length,
    encode_footer_message,
    encode_record_batch_message,
    encode_schema_message,
)
from arrow_ipc.ipc_flatbuf import (
    Block,
    ENDIANNESS_LITTLE,
    FlatbufWriter,
    METADATA_VERSION_V5,
    TIME_UNIT_NANOSECOND,
    INTERVAL_UNIT_DAY_TIME,
    TYPE_BINARY_VIEW,
    TYPE_DECIMAL,
    TYPE_DURATION,
    TYPE_FIXED_SIZE_BINARY,
    TYPE_FIXED_SIZE_LIST,
    TYPE_FLOATING_POINT,
    TYPE_INT,
    TYPE_INTERVAL,
    TYPE_LARGE_LIST,
    TYPE_LARGE_LIST_VIEW,
    TYPE_LIST,
    TYPE_LIST_VIEW,
    TYPE_MAP,
    TYPE_NULL,
    TYPE_RUN_END_ENCODED,
    TYPE_STRUCT_,
    TYPE_UNION,
    TYPE_UTF8,
    TYPE_UTF8_VIEW,
    UNION_MODE_SPARSE,
    write_dictionary_encoding,
    write_field,
    write_footer,
    write_schema,
    write_type_binary_view,
    write_type_decimal,
    write_type_duration,
    write_type_fixed_size_binary,
    write_type_fixed_size_list,
    write_type_floating_point,
    write_type_int,
    write_type_interval,
    write_type_large_list,
    write_type_large_list_view,
    write_type_list,
    write_type_list_view,
    write_type_map,
    write_type_null,
    write_type_run_end_encoded,
    write_type_struct,
    write_type_union,
    write_type_utf8,
    write_type_utf8_view,
)
from runtime_paths import test_tmpdir

from op_sources.arrow_ipc_file_facts import (
    ArrowIpcFileFacts,
    read_arrow_ipc_file_facts,
)

comptime _NONE = Int8(-1)
comptime _LZ4 = Int8(0)
comptime _ZSTD = Int8(1)


# ---------------------------------------------------------------------------
# Writers
# ---------------------------------------------------------------------------


def _append(mut out: List[UInt8], b: SharedAlignedBuffer[HeapRegion]):
    for i in range(b.len()):
        out.append(b.read_u8_at(i))


def _write(name: String, bytes: List[UInt8]) raises -> String:
    var path = test_tmpdir() + "/" + name
    var h = FileHandle(path, "w")
    h.write_bytes(Span(bytes))
    h^.close()
    return path^


def _file_of_schema(schema: Schema) raises -> List[UInt8]:
    """An Arrow IPC File with this schema and no record batch."""
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    _append(out, encode_schema_message(schema))
    _append(out, encode_footer_message(schema, List[Block](), List[Block]()))
    return out^


def _id_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    return sb.build()


def _id_columns() raises -> Slab[Column[HeapRegion]]:
    var ids = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        ids.set(i, Int64(i))
    var cols = Slab[Column[HeapRegion]]()
    cols.append(Column.from_primitive[DType.int64](ids^))
    return cols^


def _id_frame(codec: Int8) raises -> SharedAlignedBuffer[HeapRegion]:
    if codec == _LZ4:
        return encode_record_batch_message_compressed[Lz4Frame](_id_columns())
    if codec == _ZSTD:
        return encode_record_batch_message_compressed[Zstd[3]](_id_columns())
    return encode_record_batch_message(_id_columns())


def _id_file(codec: Int8) raises -> List[UInt8]:
    """An Arrow IPC File of one INT64 column and two record batches at the
    body codec."""
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    _append(out, encode_schema_message(_id_schema()))
    var blocks = List[Block]()
    for _ in range(2):
        var frame = _id_frame(codec)
        var meta = Int(arrow_ipc_message_metadata_length(frame))
        blocks.append(
            Block(
                offset=Int64(len(out)),
                meta_data_length=Int32(meta),
                body_length=Int64(frame.len() - meta),
            )
        )
        _append(out, frame)
    _append(out, encode_footer_message(_id_schema(), List[Block](), blocks^))
    return out^


def _id_stream() raises -> List[UInt8]:
    var out = List[UInt8]()
    _append(out, encode_schema_message(_id_schema()))
    _append(out, _id_frame(_NONE))
    _append(out, arrow_ipc_eos_bytes())
    return out^


def _footer_file(var footer: SharedAlignedBuffer[HeapRegion]) -> List[UInt8]:
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    var n = footer.len()
    _append(out, footer)
    out.append(UInt8(n & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 24) & 0xFF))
    for c in String("ARROW1").as_bytes():
        out.append(c)
    return out^


def _bad_field(
    mut w: FlatbufWriter, kind: String
) raises -> Tuple[Int, UInt8, Int]:
    """The type table, the type tag and the dictionary table position (-1 for
    none) of one column of the named kind."""
    if kind == "decimal128":
        return (write_type_decimal(w, 10, 2, 128), TYPE_DECIMAL, -1)
    if kind == "decimal256":
        return (write_type_decimal(w, 40, 2, 256), TYPE_DECIMAL, -1)
    if kind == "list":
        return (write_type_list(w), TYPE_LIST, -1)
    if kind == "large_list":
        return (write_type_large_list(w), TYPE_LARGE_LIST, -1)
    if kind == "list_view":
        return (write_type_list_view(w), TYPE_LIST_VIEW, -1)
    if kind == "large_list_view":
        return (write_type_large_list_view(w), TYPE_LARGE_LIST_VIEW, -1)
    if kind == "fixed_size_list":
        return (write_type_fixed_size_list(w, 3), TYPE_FIXED_SIZE_LIST, -1)
    if kind == "fixed_size_binary":
        return (write_type_fixed_size_binary(w, 4), TYPE_FIXED_SIZE_BINARY, -1)
    if kind == "struct":
        return (write_type_struct(w), TYPE_STRUCT_, -1)
    if kind == "map":
        return (write_type_map(w, False), TYPE_MAP, -1)
    if kind == "union":
        var ids = List[Int32]()
        return (write_type_union(w, UNION_MODE_SPARSE, ids^), TYPE_UNION, -1)
    if kind == "run_end_encoded":
        return (write_type_run_end_encoded(w), TYPE_RUN_END_ENCODED, -1)
    if kind == "utf8_view":
        return (write_type_utf8_view(w), TYPE_UTF8_VIEW, -1)
    if kind == "binary_view":
        return (write_type_binary_view(w), TYPE_BINARY_VIEW, -1)
    if kind == "float16":
        return (write_type_floating_point(w, 0), TYPE_FLOATING_POINT, -1)
    if kind == "null":
        return (write_type_null(w), TYPE_NULL, -1)
    if kind == "duration":
        return (
            write_type_duration(w, TIME_UNIT_NANOSECOND),
            TYPE_DURATION,
            -1,
        )
    if kind == "interval":
        return (
            write_type_interval(w, INTERVAL_UNIT_DAY_TIME),
            TYPE_INTERVAL,
            -1,
        )
    if kind == "dictionary<int64>":
        var tp = write_type_int(w, 64, True)
        return (tp, TYPE_INT, write_dictionary_encoding(w, 0, 32, True, False))
    if kind == "dictionary<utf8>int32":
        var tp = write_type_utf8(w)
        return (tp, TYPE_UTF8, write_dictionary_encoding(w, 0, 32, True, False))
    if kind == "dictionary<utf8>int8":
        var tp = write_type_utf8(w)
        return (tp, TYPE_UTF8, write_dictionary_encoding(w, 0, 8, True, False))
    if kind == "dictionary<utf8>int16":
        var tp = write_type_utf8(w)
        return (tp, TYPE_UTF8, write_dictionary_encoding(w, 0, 16, True, False))
    if kind == "dictionary<utf8>int64":
        var tp = write_type_utf8(w)
        return (tp, TYPE_UTF8, write_dictionary_encoding(w, 0, 64, True, False))
    raise Error("test: no such column kind " + kind)


def _hand_file(kind: String, var blocks: List[Block]) raises -> List[UInt8]:
    """An Arrow IPC File whose footer states one INT64 column 'ok' and one
    column 'bad' of the named kind."""
    var w = FlatbufWriter(8192)
    var ok_type = write_type_int(w, 64, True)
    var ok = write_field(w, "ok", True, TYPE_INT, ok_type)
    var bad = _bad_field(w, kind)
    var bad_field = write_field(
        w, "bad", True, bad[1], bad[0], dictionary_pos=bad[2]
    )
    var fields = List[Int]()
    fields.append(ok)
    fields.append(bad_field)
    var schema_pos = write_schema(w, ENDIANNESS_LITTLE, fields)
    var footer_pos = write_footer(
        w,
        Int16(Int(METADATA_VERSION_V5)),
        schema_pos,
        List[Block](),
        blocks^,
    )
    return _footer_file(w^.finalize(footer_pos))


def _refusal(path: String) -> String:
    try:
        _ = read_arrow_ipc_file_facts(path)
    except e:
        return String(e)
    return String("")


def _refused_type(path: String, kind: String) -> String:
    return (
        "arrow ipc: '"
        + path
        + "' has column 'bad' of type "
        + kind
        + ", which komira does not read"
    )


def _not_a_file(path: String) -> String:
    return (
        "arrow ipc: '"
        + path
        + "' is not an Arrow IPC file (it does not start and end with ARROW1);"
        " an Arrow IPC stream is not read"
    )


# ---------------------------------------------------------------------------
# Every served type
# ---------------------------------------------------------------------------


def _served_names() -> List[String]:
    return [
        String("c_bool"),
        String("c_i8"),
        String("c_i16"),
        String("c_i32"),
        String("c_i64"),
        String("c_u8"),
        String("c_u16"),
        String("c_u32"),
        String("c_u64"),
        String("c_f32"),
        String("c_f64"),
        String("c_str"),
        String("c_bin"),
        String("c_d32"),
        String("c_d64"),
        String("c_ts_s"),
        String("c_ts_ms"),
        String("c_ts_us"),
        String("c_ts_ns"),
        String("c_ts_ns_utc"),
        String("c_ts_ms_la"),
        String("c_t32_s"),
        String("c_t32_ms"),
        String("c_t64_us"),
        String("c_t64_ns"),
    ]


def _served_types() -> List[ArrowType]:
    return [
        ArrowType.BOOL,
        ArrowType.INT8,
        ArrowType.INT16,
        ArrowType.INT32,
        ArrowType.INT64,
        ArrowType.UINT8,
        ArrowType.UINT16,
        ArrowType.UINT32,
        ArrowType.UINT64,
        ArrowType.FLOAT32,
        ArrowType.FLOAT64,
        ArrowType.STRING,
        ArrowType.BINARY,
        ArrowType.DATE32,
        ArrowType.DATE64,
        ArrowType.TIMESTAMP_S,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_US,
        ArrowType.TIMESTAMP_NS,
        ArrowType.TIMESTAMP_NS,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIME32_S,
        ArrowType.TIME32_MS,
        ArrowType.TIME64_US,
        ArrowType.TIME64_NS,
    ]


def _served_tz(index: Int) -> String:
    if index == 19:
        return String("UTC")
    if index == 20:
        return String("America/Los_Angeles")
    return String("")


def _served_schema() raises -> Schema:
    var sb = SchemaBuilder()
    var names = _served_names()
    var types = _served_types()
    for i in range(len(names)):
        if types[i].is_timestamp():
            sb.add_field(Field.timestamp(names[i], types[i], _served_tz(i), i % 2 == 0))
        else:
            sb.add_field(Field(names[i], types[i], i % 2 == 0))
    return sb.build()


def test_every_served_type_is_named_exactly() raises:
    var path = _write("served.arrow", _file_of_schema(_served_schema()))
    var facts = read_arrow_ipc_file_facts(path)
    var names = _served_names()
    var types = _served_types()
    assert_equal(facts.schema.num_columns(), len(names))
    for i in range(len(names)):
        assert_equal(facts.schema.field_name(i), names[i])
        assert_true(
            facts.schema.field_arrow_type(i) == types[i],
            names[i] + " read as " + String(facts.schema.field_arrow_type(i)),
        )
        assert_equal(facts.schema.field_tz(i), _served_tz(i), names[i])
        assert_equal(facts.schema.field_nullable(i), i % 2 == 0, names[i])


def test_a_file_of_no_record_batch_has_codec_minus_one() raises:
    var path = _write("no_batch.arrow", _file_of_schema(_served_schema()))
    assert_equal(read_arrow_ipc_file_facts(path).codec_id, Int8(-1))


# ---------------------------------------------------------------------------
# Body codec and dictionaries
# ---------------------------------------------------------------------------


def test_the_first_batch_codec_is_reported_for_each_body_codec() raises:
    for codec in [_NONE, _LZ4, _ZSTD]:
        var path = _write("codec_" + String(Int(codec)) + ".arrow", _id_file(codec))
        var facts = read_arrow_ipc_file_facts(path)
        assert_equal(facts.codec_id, codec)
        assert_equal(facts.schema.num_columns(), 1)
        assert_equal(facts.schema.field_name(0), "id")
        assert_true(facts.schema.field_arrow_type(0) == ArrowType.INT64)
        assert_equal(facts.schema.field_nullable(0), False)


def test_a_dictionary_of_utf8_is_served_as_string() raises:
    for kind in ["dictionary<utf8>int32", "dictionary<utf8>int64"]:
        var path = _write("dict_ok.arrow", _hand_file(kind, List[Block]()))
        var facts = read_arrow_ipc_file_facts(path)
        assert_equal(facts.schema.num_columns(), 2)
        assert_equal(facts.schema.field_name(1), "bad")
        assert_true(facts.schema.field_arrow_type(1) == ArrowType.STRING, kind)
        assert_equal(facts.codec_id, _NONE)


# ---------------------------------------------------------------------------
# Refusals, by exact message
# ---------------------------------------------------------------------------


def test_an_arrow_ipc_stream_is_refused() raises:
    var path = _write("stream.arrows", _id_stream())
    assert_equal(_refusal(path), _not_a_file(path))


def test_a_parquet_file_is_refused() raises:
    var bytes = List[UInt8]()
    for c in String("PAR1").as_bytes():
        bytes.append(c)
    for _ in range(64):
        bytes.append(UInt8(7))
    for c in String("PAR1").as_bytes():
        bytes.append(c)
    var path = _write("not_arrow.parquet", bytes)
    assert_equal(_refusal(path), _not_a_file(path))


def test_an_empty_and_a_truncated_file_are_refused() raises:
    var empty = _write("empty.arrow", List[UInt8]())
    assert_equal(_refusal(empty), _not_a_file(empty))

    var whole = _file_of_schema(_served_schema())
    var cut = List[UInt8]()
    for i in range(len(whole) - 3):
        cut.append(whole[i])
    var truncated = _write("truncated.arrow", cut^)
    assert_equal(_refusal(truncated), _not_a_file(truncated))


def test_a_missing_file_is_refused_with_the_open_error() raises:
    var path = test_tmpdir() + "/no_such_file.arrow"
    var msg = _refusal(path)
    var prefix = "arrow ipc: '" + path + "' cannot be opened: "
    assert_true(msg.startswith(prefix), msg)
    assert_true(msg.byte_length() > prefix.byte_length(), msg)


def test_a_footer_length_that_does_not_fit_is_refused() raises:
    var bytes = List[UInt8]()
    _append(bytes, arrow_ipc_file_magic_header())
    for _ in range(8):
        bytes.append(UInt8(0))
    # footer length 1000 in a file of 8 + 8 + 4 + 6 bytes
    bytes.append(UInt8(0xE8))
    bytes.append(UInt8(0x03))
    bytes.append(UInt8(0))
    bytes.append(UInt8(0))
    for c in String("ARROW1").as_bytes():
        bytes.append(c)
    var path = _write("bad_footer_length.arrow", bytes)
    assert_equal(
        _refusal(path),
        "arrow ipc: '"
        + path
        + "' has a footer that cannot be read: its length 1000 does not fit a"
        " file of 26 bytes",
    )


def test_a_footer_that_does_not_parse_names_the_path() raises:
    var bytes = List[UInt8]()
    _append(bytes, arrow_ipc_file_magic_header())
    for _ in range(16):
        bytes.append(UInt8(0xFF))
    bytes.append(UInt8(16))
    bytes.append(UInt8(0))
    bytes.append(UInt8(0))
    bytes.append(UInt8(0))
    for c in String("ARROW1").as_bytes():
        bytes.append(c)
    var path = _write("garbage_footer.arrow", bytes)
    var msg = _refusal(path)
    var prefix = "arrow ipc: '" + path + "' has a footer that cannot be read: "
    assert_true(msg.startswith(prefix), msg)
    assert_true(msg.byte_length() > prefix.byte_length(), msg)


def test_a_record_batch_block_outside_the_file_is_refused() raises:
    var blocks = List[Block]()
    blocks.append(
        Block(offset=Int64(100000), meta_data_length=Int32(8), body_length=Int64(8))
    )
    var path = _write("block_outside.arrow", _hand_file("dictionary<utf8>int64", blocks^))
    assert_equal(
        _refusal(path),
        "arrow ipc: '"
        + path
        + "' has a first record batch that lies outside the file",
    )


def test_every_unserved_column_type_is_refused_by_name() raises:
    var kinds: List[String] = [
        "decimal128",
        "decimal256",
        "list",
        "large_list",
        "list_view",
        "large_list_view",
        "fixed_size_list",
        "fixed_size_binary",
        "struct",
        "map",
        "union",
        "run_end_encoded",
        "utf8_view",
        "binary_view",
        "float16",
        "null",
        "duration",
        "interval",
    ]
    for k in range(len(kinds)):
        var kind = kinds[k]
        var path = _write("refused_" + kind + ".arrow", _hand_file(kind, List[Block]()))
        assert_equal(_refusal(path), _refused_type(path, kind))


def test_a_dictionary_of_another_value_type_is_refused_by_name() raises:
    var path = _write("dict_int64.arrow", _hand_file("dictionary<int64>", List[Block]()))
    assert_equal(_refusal(path), _refused_type(path, "dictionary<int64>"))


def test_a_dictionary_with_narrow_indices_is_refused_by_name() raises:
    var p8 = _write("dict8.arrow", _hand_file("dictionary<utf8>int8", List[Block]()))
    assert_equal(
        _refusal(p8), _refused_type(p8, "dictionary<utf8> with int8 indices")
    )
    var p16 = _write("dict16.arrow", _hand_file("dictionary<utf8>int16", List[Block]()))
    assert_equal(
        _refusal(p16), _refused_type(p16, "dictionary<utf8> with int16 indices")
    )


def test_the_first_unserved_column_is_the_one_named() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field.decimal128("d", 10, 2, True))
    sb.add_field(Field("z", ArrowType.DURATION_NS, True))
    var path = _write("two_bad.arrow", _file_of_schema(sb.build()))
    assert_equal(
        _refusal(path),
        "arrow ipc: '"
        + path
        + "' has column 'd' of type decimal128, which komira does not read",
    )


def test_a_large_string_column_is_bound_as_string() raises:
    # The scan narrows a large_string column to 32-bit offsets, so the bound
    # schema names it string; nullability is kept.
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field("l", ArrowType.LARGE_STRING, False))
    sb.add_field(Field("m", ArrowType.LARGE_STRING, True))
    var path = _write("large_string.arrow", _file_of_schema(sb.build()))
    var facts = read_arrow_ipc_file_facts(path)
    assert_equal(facts.schema.num_columns(), 3)
    assert_equal(facts.schema.field_arrow_type(0), ArrowType.INT64)
    assert_equal(facts.schema.field_name(1), "l")
    assert_equal(facts.schema.field_arrow_type(1), ArrowType.STRING)
    assert_equal(facts.schema.field_nullable(1), False)
    assert_equal(facts.schema.field_name(2), "m")
    assert_equal(facts.schema.field_arrow_type(2), ArrowType.STRING)
    assert_equal(facts.schema.field_nullable(2), True)


def test_a_large_binary_column_is_refused_by_name() raises:
    # The engine cannot cut a large_binary column into morsels yet, so a file
    # holding one is refused when it is bound, not when the plan runs.
    var sb = SchemaBuilder()
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field("b", ArrowType.LARGE_BINARY, False))
    var path = _write("large_binary.arrow", _file_of_schema(sb.build()))
    assert_equal(
        _refusal(path),
        "arrow ipc: '"
        + path
        + "' has column 'b' of type large_binary, which komira does not read",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

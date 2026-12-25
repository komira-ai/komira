# arrow_binding_bytes: the scan binding of one Arrow IPC file, on values.
#
# Rows: the bytes are exactly the `komira.arrow.ipc` binding of an ArrowSource
# over the file's path, the footer's schema and the file's mtime, spelled with
# the codec of the first record batch (an uncompressed, an lz4 and a zstd file
# give three different bindings); a file of no record batch binds as
# uncompressed; an Arrow IPC stream and a file that is not Arrow at all are
# refused with the not-an-IPC-file message naming the path, and a missing file
# with the open error naming it (the refusal of an unserved column type is
# held by op_sources' file facts). Files are written with the arrow_ipc encoders under the test's scratch
# directory.
from std.io import FileHandle
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, Schema, SchemaBuilder
from arrow_ipc.ipc_body_compression import encode_record_batch_message_compressed
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_eos_bytes,
    arrow_ipc_file_magic_header,
    arrow_ipc_message_metadata_length,
    encode_footer_message,
    encode_record_batch_message,
    encode_schema_message,
)
from arrow_ipc.ipc_flatbuf import Block
from byte_buffer.file_identity import FileIdentity
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from compression.compression_codecs import Lz4Frame, Zstd
from containers.slab import Slab
from plan_wire import binding_to_bytes
from runtime_paths import test_tmpdir
from scan_source.arrow_source import ArrowSource
from scan_source.source_variant import SourceVariant

from so import arrow_binding_bytes

comptime _NONE = Int8(-1)
comptime _LZ4 = Int8(0)
comptime _ZSTD = Int8(1)


def _append(mut out: List[UInt8], b: SharedAlignedBuffer[HeapRegion]):
    for i in range(b.len()):
        out.append(b.read_u8_at(i))


def _write(name: String, bytes: List[UInt8]) raises -> String:
    var path = test_tmpdir() + "/" + name
    var h = FileHandle(path, "w")
    h.write_bytes(Span(bytes))
    h^.close()
    return path^


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    return sb.build()


def _columns() raises -> Slab[Column[HeapRegion]]:
    var ids = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        ids.set(i, Int64(i))
    var cols = Slab[Column[HeapRegion]]()
    cols.append(Column.from_primitive[DType.int64](ids^))
    return cols^


def _frame(codec: Int8) raises -> SharedAlignedBuffer[HeapRegion]:
    if codec == _LZ4:
        return encode_record_batch_message_compressed[Lz4Frame](_columns())
    if codec == _ZSTD:
        return encode_record_batch_message_compressed[Zstd[3]](_columns())
    return encode_record_batch_message(_columns())


def _file(codec: Int8, batches: Int) raises -> List[UInt8]:
    """An Arrow IPC File of one INT64 column and `batches` record batches at
    the body codec."""
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    _append(out, encode_schema_message(_schema()))
    var blocks = List[Block]()
    for _ in range(batches):
        var frame = _frame(codec)
        var meta = Int(arrow_ipc_message_metadata_length(frame))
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


def _stream() raises -> List[UInt8]:
    var out = List[UInt8]()
    _append(out, encode_schema_message(_schema()))
    _append(out, _frame(_NONE))
    _append(out, arrow_ipc_eos_bytes())
    return out^


def _expected(path: String, codec: Int8) raises -> List[UInt8]:
    """The binding bytes of an ArrowSource over `path` at the codec's variant."""
    var source = ArrowSource(
        String(path),
        _schema(),
        mtime_ns=UInt64(FileIdentity.stat_path(path).mtime_ns),
    )
    var variant: SourceVariant
    if codec == _LZ4:
        variant = SourceVariant.from_arrow_lz4_frame(source^)
    elif codec == _ZSTD:
        variant = SourceVariant.from_arrow_zstd(source^)
    else:
        variant = SourceVariant.from_arrow_uncompressed(source^)
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def _refusal(path: String) -> String:
    try:
        _ = arrow_binding_bytes(path)
    except e:
        return String(e)
    return String("")


def _not_a_file(path: String) -> String:
    return (
        "arrow ipc: '"
        + path
        + "' is not an Arrow IPC file (it does not start and end with ARROW1);"
        " an Arrow IPC stream is not read"
    )


def test_the_binding_is_the_arrow_source_of_the_file_at_its_first_batch_codec() raises:
    var none = _write(String("b_none.arrow"), _file(_NONE, 2))
    var lz4 = _write(String("b_lz4.arrow"), _file(_LZ4, 2))
    var zstd = _write(String("b_zstd.arrow"), _file(_ZSTD, 2))
    var got_none = arrow_binding_bytes(none)
    var got_lz4 = arrow_binding_bytes(lz4)
    var got_zstd = arrow_binding_bytes(zstd)
    assert_true(got_none == _expected(none, _NONE))
    assert_true(got_lz4 == _expected(lz4, _LZ4))
    assert_true(got_zstd == _expected(zstd, _ZSTD))
    # The codec spelling reaches the bytes: the same schema and file name
    # structure give a different binding for each.
    assert_false(got_none == _expected(none, _ZSTD))
    assert_false(got_lz4 == _expected(lz4, _NONE))
    assert_false(got_zstd == _expected(zstd, _LZ4))


def test_a_file_of_no_record_batch_binds_as_uncompressed() raises:
    var path = _write(String("b_empty.arrow"), _file(_NONE, 0))
    assert_true(arrow_binding_bytes(path) == _expected(path, _NONE))


def test_an_arrow_ipc_stream_is_refused_by_name() raises:
    var path = _write(String("b_stream.arrow"), _stream())
    assert_equal(_refusal(path), _not_a_file(path))


def test_a_file_that_is_not_arrow_is_refused_by_name() raises:
    var text = List[UInt8]()
    for c in String("a,b\n1,2\n").as_bytes():
        text.append(c)
    var path = _write(String("b_text.csv"), text)
    assert_equal(_refusal(path), _not_a_file(path))


def test_a_missing_file_is_refused_naming_the_path() raises:
    var path = test_tmpdir() + "/b_missing.arrow"
    var message = _refusal(path)
    var prefix = "arrow ipc: '" + path + "' cannot be opened: "
    assert_true(message.startswith(prefix))
    assert_true(message.byte_length() > prefix.byte_length())


def test_a_url_is_refused_by_name_before_anything_is_read() raises:
    var store = String("s3://b/k.arrow")
    assert_equal(
        _refusal(store),
        "STORAGE_URL_REFUSED: '" + store + "' is a URL, and a local file path"
        " is read here; Arrow IPC objects are not read from an object store"
        " yet",
    )
    var other = String("https://example.com/k.arrow")
    assert_equal(
        _refusal(other),
        "STORAGE_URL_REFUSED: '" + other + "' is a URL, and a local file path"
        " is read here; no store of this library reads 'https://' locations",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

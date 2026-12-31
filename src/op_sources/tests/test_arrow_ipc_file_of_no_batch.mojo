# =============================================================================
# test_arrow_ipc_file_of_no_batch.mojo: an Arrow IPC File whose footer lists
# no record batch reads as one batch of no row that still has every column of
# the file's schema.
# =============================================================================
#
# A writer emits such a file for an empty table (pyarrow and pandas do). The
# chunked memory-mapped reader is the one the Arrow IPC scan source uses; its
# no-batch branch must give a batch whose physical columns match the schema,
# so the source can project it by name.
# =============================================================================

from std.io import FileHandle
from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_file_magic_header,
    encode_footer_message,
    encode_schema_message,
)
from arrow_ipc.ipc_flatbuf import Block
from runtime_paths import test_tmpdir

from op_sources.arrow_file_reader_mmap import (
    decode_arrow_ipc_file_path_mmap_chunked,
)
from op_sources.ipc_dict_cache import IpcDictCache


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("name", ArrowType.STRING, True))
    sb.add_field(Field.timestamp("at", ArrowType.TIMESTAMP_NS, "UTC", True))
    return sb.build()


def _append(mut out: List[UInt8], b: SharedAlignedBuffer[HeapRegion]):
    for i in range(b.len()):
        out.append(b.read_u8_at(i))


def _write_file_of_no_batch(name: String) raises -> String:
    var out = List[UInt8]()
    _append(out, arrow_ipc_file_magic_header())
    _append(out, encode_schema_message(_schema()))
    _append(out, encode_footer_message(_schema(), List[Block](), List[Block]()))
    var path = test_tmpdir() + "/" + name
    var h = FileHandle(path, "w")
    h.write_bytes(Span(out))
    h^.close()
    return path^


def test_a_file_of_no_batch_reads_as_one_empty_batch_of_every_column() raises:
    var path = _write_file_of_no_batch("no_batch.arrow")
    var cache = IpcDictCache()
    var blocks = decode_arrow_ipc_file_path_mmap_chunked(path, cache)
    assert_equal(len(blocks), 1)
    var batch = blocks.take_at(0)
    assert_equal(batch.num_rows(), 0)
    assert_equal(batch.num_columns(), 3)
    assert_equal(batch.schema.num_columns(), 3)
    assert_equal(batch.schema.field_name(0), "id")
    assert_equal(batch.schema.field_name(1), "name")
    assert_equal(batch.schema.field_name(2), "at")
    assert_equal(batch.schema.field_arrow_type(0), ArrowType.INT64)
    assert_equal(batch.schema.field_arrow_type(1), ArrowType.STRING)
    assert_equal(batch.schema.field_arrow_type(2), ArrowType.TIMESTAMP_NS)
    assert_equal(batch.schema.field_tz(2), "UTC")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

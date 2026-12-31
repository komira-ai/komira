# komira_orc_binding: the scan binding of one ORC file, from libkomira.
#
# Rows: under every codec the ORC writer writes, the bytes are exactly the
# `komira.orc` binding of an OrcSource over the file's path, the columns the
# test wrote (in file order, each nullable, at their types) and the file's
# mtime; they are byte for byte the binding of the scan leaf SQL's
# `read_orc('path')` builds over the same file, so the two doors are one
# source; the file's mtime is in the bytes.
# Refused, each naming the path: a missing file, a zero-byte file and a file
# that is not ORC (the footer message), a column of a type the scan does not
# read (the column and its type), a glob, and a URL (STORAGE_URL_REFUSED
# naming ORC, before anything is read). Files are written with the ORC writer
# under the test's scratch directory. Each refusal is status -3 at step bind.
#
# Each check runs on the published libkomira. test_a_wrong_library_fails_every_check
# runs all of them on the wrong-row stand-in (checks.mojo), once answering
# every call and once refusing every call, and each has to fail both times.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_array import StringArray
from byte_buffer.file_identity import FileIdentity
from komira_so_door import LIBKOMIRA, Check, SoDoor, open_door, require_each_fails
from orc import (
    ORC_COMPRESSION_LZ4,
    ORC_COMPRESSION_NONE,
    ORC_COMPRESSION_SNAPPY,
    ORC_COMPRESSION_ZLIB,
    ORC_COMPRESSION_ZSTD,
    ORC_KIND_STRUCT,
    ORC_KIND_TIMESTAMP,
    OrcWriterOptions,
    encode_footer,
    encode_post_script,
    encode_type_node,
    write_orc_file,
)
from plan_wire import binding_to_bytes
from runtime_paths import test_tmpdir
from scan_source.orc_source import OrcSource
from scan_source.source_variant import SourceVariant
from sql.sql_ast import FromRelation, TvfOptions, TVF_ORC
from sql.sql_tvf_bind import tvf_relation_scan


def _path(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _write_bytes(path: String, bytes: List[UInt8]) raises:
    var handle = open(path, "w")
    handle.write_bytes(Span(bytes))
    handle^.close()


def _schema() raises -> Schema:
    """The columns `_batch` writes, as the binding must carry them: file
    order, each nullable."""
    var sb = SchemaBuilder()
    sb.add_field(Field("zeta", ArrowType.INT64, True))
    sb.add_field(Field("alpha", ArrowType.STRING, True))
    sb.add_field(Field("mid", ArrowType.FLOAT64, True))
    return sb.build()


def _batch() raises -> RecordBatch:
    var ids: List[Int64] = [4, 5, 6, 7]
    var names: List[String] = ["a", "bb", "ccc", "dddd"]
    var xs: List[Float64] = [0.5, 1.5, 2.5, 3.5]
    var b = RecordBatchBuilder.with_capacity(3)
    b.add_column(
        Column.from_primitive[DType.int64](
            PrimitiveArray[DType.int64].from_list(ids)
        )
    )
    b.add_column(Column.from_string(StringArray.from_strings(names)))
    b.add_column(
        Column.from_primitive[DType.float64](
            PrimitiveArray[DType.float64].from_list(xs)
        )
    )
    return b.build(_schema())


def _expected(path: String) raises -> List[UInt8]:
    """The binding bytes of an OrcSource over `path`, `_schema()`, no
    projection and the file's mtime."""
    var variant = SourceVariant(
        OrcSource(
            String(path),
            _schema(),
            List[Int](),
            mtime_ns=UInt64(FileIdentity.stat_path(path).mtime_ns),
        )
    )
    return binding_to_bytes(variant.binding_ref(), variant.tag)


def _sql_leaf_binding(path: String) raises -> List[UInt8]:
    """The binding bytes of the scan leaf SQL's `read_orc('path')` builds."""
    var plan = tvf_relation_scan(FromRelation.tvf_of(path, TVF_ORC, TvfOptions()))
    ref source = plan.scan_data_ref().source
    return binding_to_bytes(source.binding_ref(), source.tag)


def _refusal(mut door: SoDoor, path: String) raises -> String:
    var refusal = door.orc_binding_refusal(path)
    assert_equal(refusal.status, -3)
    assert_equal(refusal.step, 2)
    return refusal.message.copy()


def _footer_message(path: String) -> String:
    return "SQL bind error: read_orc('" + path + "') cannot read the file's footer: "


def _check_the_binding_is_the_orc_source_of_the_file_under_every_codec(library: Int) raises:
    var door = open_door(library)
    var codecs: List[Int] = [
        ORC_COMPRESSION_NONE,
        ORC_COMPRESSION_ZLIB,
        ORC_COMPRESSION_SNAPPY,
        ORC_COMPRESSION_LZ4,
        ORC_COMPRESSION_ZSTD,
    ]
    for c in range(len(codecs)):
        var path = _path("codec_" + String(codecs[c]) + ".orc")
        write_orc_file(_batch(), path, OrcWriterOptions(codecs[c], 2, "UTC"))
        assert_true(door.orc_binding(path) == _expected(path), "codec " + String(codecs[c]))


def _check_the_binding_is_the_one_sql_read_orc_scans(library: Int) raises:
    var door = open_door(library)
    var path = _path("same.orc")
    write_orc_file(_batch(), path, OrcWriterOptions(ORC_COMPRESSION_ZSTD, 10000, "UTC"))
    assert_true(door.orc_binding(path) == _sql_leaf_binding(path))


def _check_the_file_mtime_is_in_the_binding(library: Int) raises:
    var door = open_door(library)
    var path = _path("mtime.orc")
    write_orc_file(_batch(), path, OrcWriterOptions(ORC_COMPRESSION_NONE, 10000, "UTC"))
    var other = SourceVariant(
        OrcSource(String(path), _schema(), List[Int](), mtime_ns=UInt64(1))
    )
    assert_true(door.orc_binding(path) == _expected(path))
    # The same path and columns at another mtime are another binding, so a
    # file rewritten after the frame was made is not read under the old one.
    assert_false(door.orc_binding(path) == binding_to_bytes(other.binding_ref(), other.tag))


def _check_missing_empty_and_non_orc_files_are_refused_with_the_footer_message(library: Int) raises:
    var door = open_door(library)
    var missing = _path("no_such_file.orc")
    var empty = _path("empty.orc")
    _write_bytes(empty, List[UInt8]())
    var text = _path("not_orc.csv")
    var junk = List[UInt8]()
    for c in String("a,b\n1,2\n").as_bytes():
        junk.append(c)
    _write_bytes(text, junk)
    var paths: List[String] = [missing.copy(), empty.copy(), text.copy()]
    for i in range(len(paths)):
        var message = _refusal(door, paths[i])
        var prefix = _footer_message(paths[i])
        assert_true(message.startswith(prefix), message)
        assert_true(message.byte_length() > prefix.byte_length(), message)


def _check_a_column_the_scan_does_not_read_is_refused_naming_it(library: Int) raises:
    var door = open_door(library)
    # A footer-only file (no stripe) of `struct<c: timestamp>`.
    var types = List[List[UInt8]]()
    var children: List[Int] = [1]
    var names: List[String] = ["c"]
    types.append(encode_type_node(ORC_KIND_STRUCT, children, names, 0, 0, 0))
    types.append(encode_type_node(ORC_KIND_TIMESTAMP, List[Int](), List[String](), 0, 10, 2))
    var footer = encode_footer(3, 0, List[List[UInt8]](), types, 0, List[List[UInt8]](), 0)
    var ps = encode_post_script(len(footer), ORC_COMPRESSION_NONE, 0, 0, 12, 0, "ORC")
    var out: List[UInt8] = [UInt8(ord("O")), UInt8(ord("R")), UInt8(ord("C"))]
    out.extend(footer^)
    out.extend(ps.copy())
    out.append(UInt8(len(ps)))
    var path = _path("timestamp.orc")
    _write_bytes(path, out)
    var message = _refusal(door, path)
    assert_true(
        message.startswith("SQL not supported: read_orc('" + path + "'): column 'c' is "),
        message,
    )
    assert_true(
        message.endswith(
            "; read_orc reads BOOLEAN, TINYINT, SMALLINT, INTEGER, BIGINT, FLOAT, DOUBLE, VARCHAR and DATE columns"
        ),
        message,
    )


def _check_a_glob_is_refused_by_name(library: Int) raises:
    var door = open_door(library)
    assert_equal(
        _refusal(door, "data/*.orc"),
        "SQL not supported: read_orc('data/*.orc') names a glob; read_orc reads one file. Name the file.",
    )


def _check_a_url_is_refused_by_name_before_anything_is_read(library: Int) raises:
    var door = open_door(library)
    var store = String("s3://b/k.orc")
    assert_equal(
        _refusal(door, store),
        "STORAGE_URL_REFUSED: '" + store + "' is a URL, and a local file path"
        " is read here; ORC objects are not read from an object store yet",
    )
    var other = String("https://example.com/k.orc")
    assert_equal(
        _refusal(door, other),
        "STORAGE_URL_REFUSED: '" + other + "' is a URL, and a local file path"
        " is read here; no store of this library reads 'https://' locations",
    )


def test_the_binding_is_the_orc_source_of_the_file_under_every_codec() raises:
    _check_the_binding_is_the_orc_source_of_the_file_under_every_codec(LIBKOMIRA)


def test_the_binding_is_the_one_sql_read_orc_scans() raises:
    _check_the_binding_is_the_one_sql_read_orc_scans(LIBKOMIRA)


def test_the_file_mtime_is_in_the_binding() raises:
    _check_the_file_mtime_is_in_the_binding(LIBKOMIRA)


def test_missing_empty_and_non_orc_files_are_refused_with_the_footer_message() raises:
    _check_missing_empty_and_non_orc_files_are_refused_with_the_footer_message(LIBKOMIRA)


def test_a_column_the_scan_does_not_read_is_refused_naming_it() raises:
    _check_a_column_the_scan_does_not_read_is_refused_naming_it(LIBKOMIRA)


def test_a_glob_is_refused_by_name() raises:
    _check_a_glob_is_refused_by_name(LIBKOMIRA)


def test_a_url_is_refused_by_name_before_anything_is_read() raises:
    _check_a_url_is_refused_by_name_before_anything_is_read(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("the_binding_is_the_orc_source_of_the_file_under_every_codec")
    checks.append(_check_the_binding_is_the_orc_source_of_the_file_under_every_codec)
    names.append("the_binding_is_the_one_sql_read_orc_scans")
    checks.append(_check_the_binding_is_the_one_sql_read_orc_scans)
    names.append("the_file_mtime_is_in_the_binding")
    checks.append(_check_the_file_mtime_is_in_the_binding)
    names.append("missing_empty_and_non_orc_files_are_refused_with_the_footer_message")
    checks.append(_check_missing_empty_and_non_orc_files_are_refused_with_the_footer_message)
    names.append("a_column_the_scan_does_not_read_is_refused_naming_it")
    checks.append(_check_a_column_the_scan_does_not_read_is_refused_naming_it)
    names.append("a_glob_is_refused_by_name")
    checks.append(_check_a_glob_is_refused_by_name)
    names.append("a_url_is_refused_by_name_before_anything_is_read")
    checks.append(_check_a_url_is_refused_by_name_before_anything_is_read)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

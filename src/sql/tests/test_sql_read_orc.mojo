# =============================================================================
# test_sql_read_orc: the `read_orc('path')` table function, parser to scan leaf.
# =============================================================================
#
# Every ORC file is written by the test under test_tmpdir(): by the ORC writer,
# or as a footer-only file (the magic, a Footer of the given type tree, the
# PostScript; no stripe, no row). The file-level refusals of one ORC file (the
# nine accepted types, unsupported types, ACID, glob, unreadable files) are
# held by file_binding's test_orc_file.
#
#   1. The parser maps `read_orc('p')` to TVF_ORC with its path; unaliased it
#      answers to "read_orc", and an explicit alias (with or without AS) wins.
#   2. `read_orc('p', x = 1)` is refused with the whole no-options sentence.
#   3. Binding a file written with the ORC writer, under each codec, gives the
#      file's column names in file order at their types, nullable; the scan leaf
#      is the ORC source (SOURCE_VARIANT_ORC) of that path and schema.
#   4. The scan leaf's identity folds the path and the file's mtime: a source
#      built with mtime 0, or over another path, is a different source.
#   5. A URL path is refused by STORAGE_URL_REFUSED naming ORC, before any
#      file is read: an object-store URL says ORC objects are not read from a
#      store yet (never the Parquet binding spelling), any other scheme that no
#      store reads it.
#   6. `plan_from_sql` of a SELECT with a WHERE over `read_orc` builds a plan
#      whose scan is the ORC source and whose output is the selected columns,
#      without reading any row (the file holds a footer only).

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_array import StringArray
from byte_buffer.file_identity import FileIdentity
from file_binding.file_sources import orc_file_schema
from orc import (
    ORC_COMPRESSION_LZ4,
    ORC_COMPRESSION_NONE,
    ORC_COMPRESSION_SNAPPY,
    ORC_COMPRESSION_ZLIB,
    ORC_COMPRESSION_ZSTD,
    ORC_KIND_LONG,
    ORC_KIND_STRING,
    ORC_KIND_STRUCT,
    OrcWriterOptions,
    encode_footer,
    encode_post_script,
    encode_type_node,
    write_orc_file,
)
from runtime_paths import test_tmpdir
from scan_source.orc_source import OrcSource
from scan_source.source_variant import SOURCE_VARIANT_ORC, SourceVariant
from sql.sql_ast import FromRelation, SqlStatement, TvfOptions, TVF_ORC
from sql.sql_bind_parquet import NoParquetFooters
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize
from sql.sql_tvf_bind import tvf_relation_scan, tvf_relation_schema


def _parse(sql: String) raises -> SqlStatement:
    return parse_sql(tokenize(sql))


def _message(sql: String) raises -> String:
    try:
        _ = _parse(sql)
    except e:
        return String(e)
    return String("")


def _path(name: String) raises -> String:
    return test_tmpdir() + String("/") + name


def _no_names() -> List[String]:
    return List[String]()


def _write_bytes(path: String, bytes: List[UInt8]) raises:
    var handle = open(path, "w")
    handle.write_bytes(Span(bytes))
    handle^.close()


def _footer_only_file(
    path: String, var types: List[List[UInt8]]
) raises -> String:
    """An uncompressed ORC file of no stripe and no row, whose Footer holds
    `types`."""
    var footer = encode_footer(
        3, 0, List[List[UInt8]](), types, 0, List[List[UInt8]](), 0
    )
    var ps = encode_post_script(
        len(footer), ORC_COMPRESSION_NONE, 0, 0, 12, 0, "ORC"
    )
    var out: List[UInt8] = [UInt8(ord("O")), UInt8(ord("R")), UInt8(ord("C"))]
    out.extend(footer^)
    out.extend(ps.copy())
    out.append(UInt8(len(ps)))
    _write_bytes(path, out)
    return path


def _three_column_batch() raises -> RecordBatch:
    var sb = SchemaBuilder()
    sb.add_field(Field("zeta", ArrowType.INT64, True))
    sb.add_field(Field("alpha", ArrowType.STRING, True))
    sb.add_field(Field("mid", ArrowType.FLOAT64, True))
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
    return b.build(sb.build())


def _assert_columns(
    schema: Schema, names: List[String], types: List[ArrowType], what: String
) raises:
    assert_equal(schema.num_columns(), len(names), what + ": column count")
    for i in range(len(names)):
        assert_equal(schema.field_name(i), names[i], what + ": name " + String(i))
        assert_true(
            schema.field_arrow_type(i) == types[i],
            what + ": type of " + names[i],
        )
        assert_true(schema.field_nullable(i), what + ": nullable " + names[i])


def test_the_parser_maps_read_orc_to_its_kind_path_and_alias() raises:
    var bare = _parse("SELECT * FROM read_orc('dir/f.orc')")
    ref rel = bare.query.from_tables[0]
    assert_equal(Int(rel.tvf_kind), Int(TVF_ORC))
    assert_equal(rel.tvf_path.value(), "dir/f.orc")
    assert_equal(rel.rel_alias, "read_orc")
    assert_equal(rel.name, "")
    var with_as = _parse("SELECT * FROM read_orc('dir/f.orc') AS o")
    assert_equal(Int(with_as.query.from_tables[0].tvf_kind), Int(TVF_ORC))
    assert_equal(with_as.query.from_tables[0].rel_alias, "o")
    var without_as = _parse("SELECT o.a FROM read_orc('dir/f.orc') o")
    assert_equal(without_as.query.from_tables[0].rel_alias, "o")


def test_read_orc_with_an_option_is_refused_by_name() raises:
    assert_equal(
        _message("SELECT * FROM read_orc('f.orc', x = 1)"),
        "SQL not supported: read_orc('f.orc', ...) takes NO options — an ORC"
        " file carries its schema and its codec in its footer, so there is no"
        " dialect to steer and nothing an option could mean. It is REJECTED"
        " rather than ignored — an ignored option can change the result"
        " silently.",
    )
    assert_equal(
        _message("SELECT * FROM read_avro('f.avro', x = 1)"),
        "SQL not supported: read_avro('f.avro', ...) takes NO options — an"
        " Avro OCF carries its writer schema and its codec in the container"
        " header, so there is no dialect to steer and nothing an option could"
        " mean. It is REJECTED rather than ignored — an ignored option can"
        " change the result silently.",
    )


def test_a_written_file_binds_to_its_columns_under_every_codec() raises:
    var codecs: List[Int] = [
        ORC_COMPRESSION_NONE,
        ORC_COMPRESSION_ZLIB,
        ORC_COMPRESSION_SNAPPY,
        ORC_COMPRESSION_LZ4,
        ORC_COMPRESSION_ZSTD,
    ]
    var names: List[String] = ["zeta", "alpha", "mid"]
    var types: List[ArrowType] = [
        ArrowType.INT64, ArrowType.STRING, ArrowType.FLOAT64
    ]
    for c in range(len(codecs)):
        var path = _path("three_" + String(c) + ".orc")
        write_orc_file(
            _three_column_batch(), path, OrcWriterOptions(codecs[c], 2, "UTC")
        )
        var label = String("codec ") + String(codecs[c])
        _assert_columns(orc_file_schema(path), names, types, label)
        var rel = FromRelation.tvf_of(path, TVF_ORC, TvfOptions())
        _assert_columns(tvf_relation_schema(rel), names, types, label + " rel")
        var plan = tvf_relation_scan(rel)
        assert_true(plan.is_scan(), label + ": a scan leaf")
        _assert_columns(plan.output_schema, names, types, label + " leaf")
        ref source = plan.scan_data_ref().source
        assert_equal(Int(source.tag), Int(SOURCE_VARIANT_ORC), label)
        assert_equal(source.schema().num_columns(), 3, label + " source")


def test_the_scan_leaf_carries_the_path_and_the_file_mtime() raises:
    var path = _path("leaf.orc")
    write_orc_file(
        _three_column_batch(),
        path,
        OrcWriterOptions(ORC_COMPRESSION_ZSTD, 10000, "UTC"),
    )
    var schema = orc_file_schema(path)
    var plan = tvf_relation_scan(
        FromRelation.tvf_of(path, TVF_ORC, TvfOptions())
    )
    ref source = plan.scan_data_ref().source
    var mtime = UInt64(FileIdentity.stat_path(path).mtime_ns)
    var want = SourceVariant(
        OrcSource(String(path), schema.copy(), List[Int](), mtime_ns=mtime)
    )
    assert_equal(source.fingerprint(), want.fingerprint(), "path and mtime")
    var unpinned = SourceVariant(
        OrcSource(String(path), schema.copy(), List[Int]())
    )
    assert_true(
        source.fingerprint() != unpinned.fingerprint(),
        "a leaf with mtime 0 is a different source",
    )
    var other = SourceVariant(
        OrcSource(String(path) + "x", schema.copy(), List[Int](), mtime_ns=mtime)
    )
    assert_true(
        source.fingerprint() != other.fingerprint(),
        "another path is a different source",
    )


def _refusal_of_plan(sql: String) raises -> String:
    try:
        _ = plan_from_sql(sql, SqlCatalog(), NoParquetFooters())
    except e:
        return String(e)
    return String("")


def test_a_url_path_is_refused_naming_orc() raises:
    assert_equal(
        _refusal_of_plan("SELECT a FROM read_orc('s3://b/k.orc')"),
        "STORAGE_URL_REFUSED: 's3://b/k.orc' is a URL, and a local file path"
        " is read here; ORC objects are not read from an object store yet",
    )
    assert_equal(
        _refusal_of_plan("SELECT a FROM read_orc('ftp://example.com/k.orc')"),
        "STORAGE_URL_REFUSED: 'ftp://example.com/k.orc' is a URL, and a local"
        " file path is read here; no store of this library reads 'ftp://'"
        " locations",
    )


def test_plan_from_sql_over_read_orc_reads_no_row() raises:
    # A footer-only file holds no stripe: planning can only have read the footer.
    var types = List[List[UInt8]]()
    var children: List[Int] = [1, 2]
    var names: List[String] = ["a", "b"]
    types.append(encode_type_node(ORC_KIND_STRUCT, children, names, 0, 0, 0))
    types.append(encode_type_node(ORC_KIND_LONG, List[Int](), _no_names(), 0, 0, 0))
    types.append(encode_type_node(ORC_KIND_STRING, List[Int](), _no_names(), 0, 0, 0))
    var path = _footer_only_file(_path("planned.orc"), types^)
    var cat = SqlCatalog()
    var plan = plan_from_sql(
        "SELECT a, b FROM read_orc('" + path + "') WHERE a > 3",
        cat,
        NoParquetFooters(),
    )
    var out: List[String] = ["a", "b"]
    var out_types: List[ArrowType] = [ArrowType.INT64, ArrowType.STRING]
    assert_equal(plan.output_schema.num_columns(), 2)
    for i in range(2):
        assert_equal(plan.output_schema.field_name(i), out[i])
        assert_true(plan.output_schema.field_arrow_type(i) == out_types[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

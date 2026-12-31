# =============================================================================
# Direct tests of sql.sql_tvf_bind: the bind-time schema of the
# read_csv / read_json / read_avro table functions and the scan leaf each one
# lowers to.
# =============================================================================
#
# Every input file is written under $TEST_TMPDIR by the test itself. The
# schema inference of CSV and JSON files is tested where it lives
# (`file_binding.file_sources`); the tests here are the table functions' own.
# What each test proves:
#   1. avro_tvf_schema reads the schema from a hand-built OCF header: a
#      record of `x: long` and `s: string` gives 2 columns, int64 and string.
#   2. tvf_relation_schema dispatches each kind to its own arm: a CSV, a JSONL
#      and an Avro relation each bind to the schema of their direct call.
#   3. tvf_relation_scan on a read_csv relation returns a scan whose output
#      schema is csv_file_schema's and whose source is the CSV arm with the
#      fingerprint of `CsvSource(path, schema, mtime, RFC4180, ';', True)`:
#      the dialect and the file's mtime reach the leaf.
#   4. A read_csv relation with `skip = 1` carries the skip into its source.
#   5. tvf_relation_scan on read_json and read_avro relations: the JSON and
#      Avro arms, with the fingerprint of the source built with the stat
#      mtime.
#   6. tvf_relation_schema honours the `format` option of read_json: format
#      'array' on a lines file is refused.
#   7. tvf_relation_scan of read_json over an array file is a distinct source
#      that says it is an array.
#   8. avro_tvf_schema refuses a glob (`*`, `?`, `[`) and a URL by name,
#      before any file is opened: read_avro reads one local file. The exact
#      message is compared, so the path and the reason both reach the user.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from byte_buffer.file_identity import FileIdentity
from csv.csv_options import QUOTE_STYLE_TAG_RFC4180
from file_binding.file_sources import csv_file_schema, json_file_schema
from libc.chunked_write import write_chunked
from libc.posix import _read_env
from scan_source.avro_source import AvroSource
from scan_source.csv_source import CsvSource
from scan_source.json_source import JsonSource
from scan_source.source_variant import (
    SourceVariant,
    SOURCE_VARIANT_AVRO,
    SOURCE_VARIANT_CSV,
    SOURCE_VARIANT_JSON,
)

from sql.sql_ast import FromRelation, TvfOptions, TVF_AVRO, TVF_CSV, TVF_JSON
from sql.sql_tvf_options import JSON_FORMAT_ARRAY
from sql.sql_tvf_bind import (
    avro_tvf_schema,
    tvf_relation_scan,
    tvf_relation_schema,
)


# =============================================================================
# Helpers
# =============================================================================


def _scratch_path(name: String) -> String:
    """`name` under the directory this execution may write into."""
    var d = _read_env("TEST_TMPDIR")
    if d.byte_length() == 0:
        d = _read_env("TMPDIR")
    if d.byte_length() == 0:
        d = String("/tmp")
    return d + String("/") + name


def _bytes_of(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _write(name: String, bytes: Span[UInt8, _]) raises -> String:
    var path = _scratch_path(name)
    var handle = open(path, "w")
    write_chunked(handle, bytes)
    handle^.close()
    return path^


def _write_text(name: String, text: String) raises -> String:
    return _write(name, _bytes_of(text))


comptime _CSV_TEXT = "k;name\n1;alpha\n2;beta\n3;gamma\n"
comptime _JSONL_TEXT = '{"a": 1, "b": "x"}\n{"a": 2, "b": "y"}\n'


def _semicolon_opts() -> TvfOptions:
    var o = TvfOptions()
    o.delimiter = UInt8(ord(";"))
    o.has_header = True
    return o^


def _avro_long(v: Int, mut out: List[UInt8]):
    """Append `v` as an Avro long: zigzag, then a base-128 varint."""
    var z = UInt64((v << 1) ^ (v >> 63))
    while z >= 0x80:
        out.append(UInt8((z & 0x7F) | 0x80))
        z = z >> 7
    out.append(UInt8(z))


def _ocf_header_only(schema_json: String) -> List[UInt8]:
    """An OCF file with a one-entry metadata map (`avro.schema`), its sync
    marker and no data block."""
    var out: List[UInt8] = [UInt8(ord("O")), UInt8(ord("b")), UInt8(ord("j")), 1]
    _avro_long(1, out)
    var key = String("avro.schema")
    _avro_long(key.byte_length(), out)
    for b in key.as_bytes():
        out.append(b)
    _avro_long(schema_json.byte_length(), out)
    for b in schema_json.as_bytes():
        out.append(b)
    _avro_long(0, out)
    for i in range(16):
        out.append(UInt8(0xA0 + i))
    return out^


comptime _AVRO_SCHEMA = (
    '{"type": "record", "name": "r", "fields": [{"name": "x", "type":'
    ' "long"}, {"name": "s", "type": "string"}]}'
)


def _assert_same_schema(got: Schema, want: Schema, what: String) raises:
    assert_equal(got.num_columns(), want.num_columns(), what + ": column count")
    for i in range(want.num_columns()):
        var g = got.field_at_unchecked(i)
        var w = want.field_at_unchecked(i)
        assert_equal(g.name, w.name, what + ": name of column " + String(i))
        assert_true(g.arrow_type == w.arrow_type, what + ": type of column " + String(i))
        assert_equal(g.nullable, w.nullable, what + ": nullability of column " + String(i))


def _mtime(path: String) -> UInt64:
    return UInt64(FileIdentity.stat_path(path).mtime_ns)


# =============================================================================
# avro_tvf_schema and the dispatch
# =============================================================================


def test_avro_schema_from_ocf_header() raises:
    var path = _write("t8.avro", _ocf_header_only(_AVRO_SCHEMA))
    var s = avro_tvf_schema(path)
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_at_unchecked(0).name, "x")
    assert_equal(s.field_at_unchecked(1).name, "s")
    assert_true(s.field_at_unchecked(0).arrow_type == ArrowType.INT64, "x is int64")
    assert_true(s.field_at_unchecked(1).arrow_type == ArrowType.STRING, "s is string")


def test_relation_schema_dispatches_each_kind() raises:
    var csv = _write_text("t9.csv", _CSV_TEXT)
    var jsonl = _write_text("t9.jsonl", _JSONL_TEXT)
    var avro = _write("t9.avro", _ocf_header_only(_AVRO_SCHEMA))
    _assert_same_schema(
        tvf_relation_schema(FromRelation.tvf_of(csv, TVF_CSV, _semicolon_opts())),
        csv_file_schema(csv, _semicolon_opts()),
        "csv relation",
    )
    _assert_same_schema(
        tvf_relation_schema(FromRelation.tvf_of(jsonl, TVF_JSON, TvfOptions())),
        json_file_schema(jsonl),
        "json relation",
    )
    _assert_same_schema(
        tvf_relation_schema(FromRelation.tvf_of(avro, TVF_AVRO, TvfOptions())),
        avro_tvf_schema(avro),
        "avro relation",
    )


# =============================================================================
# 10-11: tvf_relation_scan
# =============================================================================


def test_csv_scan_carries_dialect_and_mtime() raises:
    var path = _write_text("t10.csv", _CSV_TEXT)
    var schema = csv_file_schema(path, _semicolon_opts())
    var plan = tvf_relation_scan(FromRelation.tvf_of(path, TVF_CSV, _semicolon_opts()))
    assert_true(plan.is_scan(), "read_csv lowers to a scan")
    _assert_same_schema(plan.output_schema, schema, "csv scan schema")
    ref source = plan.scan_data_ref().source
    assert_equal(Int(source.tag), Int(SOURCE_VARIANT_CSV))
    var mtime = _mtime(path)
    assert_true(mtime != 0, "a written file has a nonzero mtime")
    var want = SourceVariant(
        CsvSource(
            String(path), schema.copy(), mtime_ns=mtime,
            quote_style_tag=QUOTE_STYLE_TAG_RFC4180,
            delimiter=UInt8(ord(";")), has_header=True,
        )
    )
    assert_equal(source.fingerprint(), want.fingerprint(), "dialect + mtime")
    var default_dialect = SourceVariant(
        CsvSource(String(path), schema.copy(), mtime_ns=mtime)
    )
    assert_true(
        source.fingerprint() != default_dialect.fingerprint(),
        "the default dialect is a different source",
    )


def test_csv_scan_carries_skip() raises:
    var path = _write_text("t_skip_scan.csv", "note\n" + _CSV_TEXT)
    var o = _semicolon_opts()
    o.skip = 1
    var schema = csv_file_schema(path, o)
    var plan = tvf_relation_scan(FromRelation.tvf_of(path, TVF_CSV, o.copy()))
    _assert_same_schema(plan.output_schema, schema, "csv skip scan schema")
    ref source = plan.scan_data_ref().source
    var mtime = _mtime(path)
    var want = SourceVariant(
        CsvSource(
            String(path), schema.copy(), mtime_ns=mtime,
            quote_style_tag=QUOTE_STYLE_TAG_RFC4180,
            delimiter=UInt8(ord(";")), has_header=True, skip=1,
        )
    )
    assert_equal(source.fingerprint(), want.fingerprint(), "skip is in the source")
    var no_skip = SourceVariant(
        CsvSource(
            String(path), schema.copy(), mtime_ns=mtime,
            quote_style_tag=QUOTE_STYLE_TAG_RFC4180,
            delimiter=UInt8(ord(";")), has_header=True,
        )
    )
    assert_true(
        source.fingerprint() != no_skip.fingerprint(),
        "a skipping scan is a different source",
    )


def test_json_and_avro_scans_carry_mtime() raises:
    var jsonl = _write_text("t11.jsonl", _JSONL_TEXT)
    var jschema = json_file_schema(jsonl)
    var jplan = tvf_relation_scan(FromRelation.tvf_of(jsonl, TVF_JSON, TvfOptions()))
    assert_true(jplan.is_scan(), "read_json lowers to a scan")
    _assert_same_schema(jplan.output_schema, jschema, "json scan schema")
    ref jsource = jplan.scan_data_ref().source
    assert_equal(Int(jsource.tag), Int(SOURCE_VARIANT_JSON))
    var jwant = SourceVariant(
        JsonSource(String(jsonl), jschema.copy(), mtime_ns=_mtime(jsonl))
    )
    assert_equal(jsource.fingerprint(), jwant.fingerprint(), "json mtime")

    var avro = _write("t11.avro", _ocf_header_only(_AVRO_SCHEMA))
    var aschema = avro_tvf_schema(avro)
    var aplan = tvf_relation_scan(FromRelation.tvf_of(avro, TVF_AVRO, TvfOptions()))
    assert_true(aplan.is_scan(), "read_avro lowers to a scan")
    _assert_same_schema(aplan.output_schema, aschema, "avro scan schema")
    ref asource = aplan.scan_data_ref().source
    assert_equal(Int(asource.tag), Int(SOURCE_VARIANT_AVRO))
    var amtime = _mtime(avro)
    var awant = SourceVariant(AvroSource(String(avro), aschema.copy(), mtime_ns=amtime))
    assert_equal(asource.fingerprint(), awant.fingerprint(), "avro mtime")
    var unpinned = SourceVariant(AvroSource(String(avro), aschema.copy()))
    assert_true(
        asource.fingerprint() != unpinned.fingerprint(),
        "a leaf with mtime 0 is a different source",
    )


# =============================================================================
# read_json over one JSON array of records
# =============================================================================

comptime _ARRAY_TEXT = '[\n  {"a": 1, "b": "x"},\n  {"a": 2, "b": "y"}\n]\n'


def test_json_relation_schema_honours_the_format_option() raises:
    var lines = _write_text("a10.jsonl", _JSONL_TEXT)
    var o = TvfOptions()
    o.json_format = JSON_FORMAT_ARRAY
    var raised = False
    try:
        _ = tvf_relation_schema(FromRelation.tvf_of(lines, TVF_JSON, o^))
    except e:
        raised = True
        assert_true(String(e).find("format='array'").or_else(-1) >= 0, String(e))
    assert_true(raised, "format='array' on a lines file must be refused")


def test_json_array_scan_is_a_distinct_source_that_says_it_is_an_array() raises:
    var arr = _write_text("a11.json", _ARRAY_TEXT)
    var plan = tvf_relation_scan(FromRelation.tvf_of(arr, TVF_JSON, TvfOptions()))
    ref source = plan.scan_data_ref().source
    assert_equal(Int(source.tag), Int(SOURCE_VARIANT_JSON))
    var schema = json_file_schema(arr)
    var as_array = SourceVariant(
        JsonSource(String(arr), schema.copy(), mtime_ns=_mtime(arr), is_array=True)
    )
    var as_lines = SourceVariant(
        JsonSource(String(arr), schema.copy(), mtime_ns=_mtime(arr))
    )
    assert_equal(source.fingerprint(), as_array.fingerprint(), "array flag reaches the leaf")
    assert_true(source.fingerprint() != as_lines.fingerprint(), "array differs from lines")


def _avro_bind_refusal(path: String) -> String:
    try:
        _ = avro_tvf_schema(path)
    except e:
        return String(e)
    return String("(bound)")


def test_avro_refuses_a_glob_and_a_url_by_name() raises:
    var globs: List[String] = ["d/*.avro", "d/part?.avro", "d/part[12].avro"]
    for i in range(len(globs)):
        assert_equal(
            _avro_bind_refusal(globs[i]),
            "SQL not supported: read_avro('" + globs[i] + "') names a glob;"
            + " read_avro reads one local file, not a glob or a list of files",
        )
    assert_equal(
        _avro_bind_refusal("s3://bucket/f.avro"),
        "SQL not supported: read_avro('s3://bucket/f.avro') names a URL;"
        + " read_avro reads one local file",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

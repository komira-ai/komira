# =============================================================================
# The pattern arms of sql.sql_tvf_bind and sql.sql_catalog: a CSV or JSON name
# that is a glob pattern. (The files a pattern matches and the merge of their
# schemas are held by file_binding's test_matched_files.)
# =============================================================================
#
# Every input file is written under $TEST_TMPDIR, in a folder of the test's
# own. What each test holds:
#   1. tvf_relation_schema and tvf_relation_scan of a CSV pattern over three
#      files: the merged schema, and a UNION ALL of three CSV scans in sorted
#      order, each at the merged schema with the relation's dialect.
#   2. A CSV pattern matching one file is a plain scan, no union.
#   3. A CSV pattern read with `skip = 1`: the schema is inferred after each
#      file's first line, and every branch's scan carries the skip.
#   4. A JSON Lines pattern over two files: the union of keys, and a UNION ALL
#      of two JSON scans in sorted order.
#   5. A JSON pattern over a file that is one array of records and a JSON
#      Lines file: one schema whose STRUCT key has the fields of both, the
#      array file's scan read as an array (`format=array` in its binding) and
#      the lines file's not; `format='newline_delimited'` refuses the array
#      file of the pattern by name.
#   6. A JSON pattern whose STRUCT field is null in every record of one file
#      and BIGINT in another reads it as BIGINT; null in every file, as
#      VARCHAR, as one file reads it.
#   7. A CSV and a JSON pattern matching nothing raise CSV_GLOB_NO_MATCH and
#      JSON_GLOB_NO_MATCH from both the schema and the scan.
#   8. SqlCatalog.add_sources: one source is a plain scan; two are a UNION ALL
#      whose second branch is the second source, kept by table_of; none is
#      refused.

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from libc.posix import _read_env
from scan_source.csv_source import CsvSource
from scan_source.source_variant import (
    SourceVariant,
    SOURCE_VARIANT_CSV,
    SOURCE_VARIANT_JSON,
)

from sql.sql_ast import FromRelation, TvfOptions, TVF_CSV, TVF_JSON
from sql.sql_catalog import SqlCatalog
from sql.sql_tvf_bind import tvf_relation_scan, tvf_relation_schema
from sql.sql_tvf_options import JSON_FORMAT_NEWLINE_DELIMITED


# =============================================================================
# Helpers
# =============================================================================


def _dir(name: String) raises -> String:
    """A fresh folder `name` under the directory this execution may write."""
    var d = _read_env("TEST_TMPDIR")
    if d.byte_length() == 0:
        raise Error("TEST_TMPDIR is not set: the test has no scratch directory")
    var path = d + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _put(dir: String, name: String, text: String) raises -> String:
    var path = dir + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _one(name: String, t: ArrowType, nullable: Bool = True) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, t, nullable))
    return sb.build()


def _rel(path: String, kind: UInt8) -> FromRelation:
    return FromRelation.tvf_of(path, kind, TvfOptions())


def _message_of_schema(rel: FromRelation) -> String:
    try:
        _ = tvf_relation_schema(rel)
    except e:
        return String(e)
    return String()


def _message_of_scan(rel: FromRelation) -> String:
    try:
        _ = tvf_relation_scan(rel)
    except e:
        return String(e)
    return String()


# =============================================================================
# tvf_relation_schema / tvf_relation_scan over a pattern
# =============================================================================


def test_csv_pattern_is_a_union_of_scans_in_order() raises:
    var d = _dir("pat_csv_union")
    _ = _put(d, "s_b.csv", "id;amt\n3;1.5\n")
    _ = _put(d, "s_a.csv", "id;amt\n1;2\n2;3\n")
    _ = _put(d, "s_c.csv", "id;amt\n4;7\n")
    var opts = TvfOptions()
    opts.delimiter = UInt8(ord(";"))
    var rel = FromRelation.tvf_of(d + "/s_*.csv", TVF_CSV, opts^)
    var schema = tvf_relation_schema(rel)
    assert_equal(schema.num_columns(), 2)
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64, "id")
    assert_true(schema.field_arrow_type(1) == ArrowType.FLOAT64, "amt widened")
    var plan = tvf_relation_scan(rel)
    assert_true(plan.is_union(), "three files are a union")
    ref kids = plan.union_data_ref().children
    assert_equal(len(kids), 3)
    var names: List[String] = [String("s_a.csv"), String("s_b.csv"), String("s_c.csv")]
    for i in range(3):
        ref kid = kids[i][]
        assert_true(kid.is_scan(), "every branch is a scan")
        ref source = kid.scan_data_ref().source
        assert_equal(Int(source.tag), Int(SOURCE_VARIANT_CSV))
        assert_equal(source.binding_ref().name, d + "/" + names[i])
        assert_equal(source.binding_ref().params.get_i64("delimiter", 0), Int64(ord(";")))
        assert_true(
            kid.output_schema.field_arrow_type(1) == ArrowType.FLOAT64,
            "every branch reads at the merged schema",
        )
    assert_true(plan.output_schema.field_arrow_type(1) == ArrowType.FLOAT64, "union")


def test_csv_pattern_of_one_file_is_a_scan() raises:
    var d = _dir("pat_csv_one")
    _ = _put(d, "only.csv", "id\n1\n")
    var plan = tvf_relation_scan(_rel(d + "/*.csv", TVF_CSV))
    assert_true(plan.is_scan(), "one file is a plain scan")
    assert_equal(plan.scan_data_ref().source.binding_ref().name, d + "/only.csv")


def test_csv_pattern_with_skip_skips_in_every_file() raises:
    var d = _dir("pat_csv_skip")
    _ = _put(d, "k_b.csv", "export of b, run 2\nid;amt\n3;1.5\n")
    _ = _put(d, "k_a.csv", "export of a\nid;amt\n1;2\n")
    var opts = TvfOptions()
    opts.delimiter = UInt8(ord(";"))
    opts.skip = 1
    var rel = FromRelation.tvf_of(d + "/k_*.csv", TVF_CSV, opts^)
    var schema = tvf_relation_schema(rel)
    assert_equal(schema.num_columns(), 2)
    assert_equal(schema.field_name(0), String("id"))
    assert_equal(schema.field_name(1), String("amt"))
    assert_true(schema.field_arrow_type(1) == ArrowType.FLOAT64, "amt widened")
    var plan = tvf_relation_scan(rel)
    assert_true(plan.is_union(), "two files are a union")
    ref kids = plan.union_data_ref().children
    assert_equal(len(kids), 2)
    var names: List[String] = [String("k_a.csv"), String("k_b.csv")]
    for i in range(2):
        ref source = kids[i][].scan_data_ref().source
        assert_equal(source.binding_ref().name, d + "/" + names[i])
        assert_equal(source.binding_ref().params.get_i64("skip", 0), Int64(1))


def test_json_pattern_is_a_union_of_scans() raises:
    var d = _dir("pat_json_union")
    _ = _put(d, "b.jsonl", '{"id": 2, "w": 2.5}\n')
    _ = _put(d, "a.jsonl", '{"id": 1, "v": "x"}\n')
    var rel = _rel(d + "/*.jsonl", TVF_JSON)
    var schema = tvf_relation_schema(rel)
    assert_equal(schema.num_columns(), 3)
    assert_equal(schema.field_name(0), String("id"))
    assert_equal(schema.field_name(1), String("v"))
    assert_equal(schema.field_name(2), String("w"))
    var plan = tvf_relation_scan(rel)
    assert_true(plan.is_union(), "two files are a union")
    ref kids = plan.union_data_ref().children
    assert_equal(len(kids), 2)
    ref first = kids[0][].scan_data_ref().source
    assert_equal(Int(first.tag), Int(SOURCE_VARIANT_JSON))
    assert_equal(first.binding_ref().name, d + "/a.jsonl")
    assert_equal(kids[1][].scan_data_ref().source.binding_ref().name, d + "/b.jsonl")
    assert_equal(kids[1][].output_schema.num_columns(), 3)


def test_json_pattern_reads_an_array_file_and_a_lines_file() raises:
    var d = _dir("pat_json_array")
    _ = _put(d, "a.json", '[{"id": 1, "u": {"name": "ana"}}]')
    _ = _put(d, "b.json", '{"id": 2, "u": {"age": 30}}\n')
    var rel = _rel(d + "/*.json", TVF_JSON)
    var schema = tvf_relation_schema(rel)
    assert_equal(schema.num_columns(), 2)
    var u = schema.field_at_unchecked(1)
    assert_true(u.arrow_type == ArrowType.STRUCT, "u is a struct")
    assert_equal(u.num_children(), 2)
    assert_equal(u.child_name(0), String("name"))
    assert_equal(u.child_name(1), String("age"))
    var plan = tvf_relation_scan(rel)
    assert_true(plan.is_union(), "two files are a union")
    ref kids = plan.union_data_ref().children
    ref first = kids[0][].scan_data_ref().source.binding_ref()
    assert_equal(first.name, d + "/a.json")
    assert_equal(first.params.get_str(String("format")), String("array"))
    ref second = kids[1][].scan_data_ref().source.binding_ref()
    assert_equal(second.name, d + "/b.json")
    assert_false(second.params.has(String("format")), "lines has no format")
    var opts = TvfOptions()
    opts.json_format = JSON_FORMAT_NEWLINE_DELIMITED
    var nd = FromRelation.tvf_of(d + "/*.json", TVF_JSON, opts^)
    assert_equal(
        _message_of_scan(nd),
        "SQL bind error: read_json('" + d + "/a.json',"
        + " format='newline_delimited'): the file is one JSON array, not"
        + " one record per line; use format='auto' or 'array'",
    )


def test_json_pattern_types_a_field_null_in_one_file() raises:
    var d = _dir("pat_json_null_field")
    _ = _put(d, "a.jsonl", '{"u": {"a": null}}\n')
    _ = _put(d, "b.jsonl", '{"u": {"a": 1}}\n')
    var typed = tvf_relation_schema(_rel(d + "/*.jsonl", TVF_JSON))
    var u = typed.field_at_unchecked(0)
    assert_equal(u.num_children(), 1)
    assert_true(u.child_arrow_type(0) == ArrowType.INT64, "takes b's type")
    _ = _put(d, "n1.json", '{"u": {"a": null}}\n')
    _ = _put(d, "n2.json", '[{"u": {"a": null}}]')
    var untyped = tvf_relation_schema(_rel(d + "/n*.json", TVF_JSON))
    assert_true(
        untyped.field_at_unchecked(0).child_arrow_type(0) == ArrowType.STRING,
        "null in every file",
    )


def test_pattern_matching_nothing_is_refused() raises:
    var d = _dir("pat_rel_none")
    var csv = d + "/*.csv"
    var json = d + "/*.jsonl"
    var csv_want = "CSV_GLOB_NO_MATCH: no file matches '" + csv + "'"
    var json_want = "JSON_GLOB_NO_MATCH: no file matches '" + json + "'"
    assert_equal(_message_of_schema(_rel(csv, TVF_CSV)), csv_want)
    assert_equal(_message_of_scan(_rel(csv, TVF_CSV)), csv_want)
    assert_equal(_message_of_schema(_rel(json, TVF_JSON)), json_want)
    assert_equal(_message_of_scan(_rel(json, TVF_JSON)), json_want)


# =============================================================================
# SqlCatalog.add_sources
# =============================================================================


def _csv(path: String) -> SourceVariant:
    return SourceVariant(CsvSource(String(path), _one("id", ArrowType.INT64)))


def test_catalog_add_sources() raises:
    var cat = SqlCatalog()
    var one = List[SourceVariant]()
    one.append(_csv("one.csv"))
    cat.add_sources("One", one^)
    assert_true(cat.build_scan("one").is_scan(), "one source is a scan")
    assert_equal(len(cat.table_of("one").more_sources), 0)

    var two = List[SourceVariant]()
    two.append(_csv("a.csv"))
    two.append(_csv("b.csv"))
    cat.add_sources("two", two^)
    var plan = cat.build_scan("TWO")
    assert_true(plan.is_union(), "two sources are a union")
    ref kids = plan.union_data_ref().children
    assert_equal(len(kids), 2)
    assert_equal(kids[0][].scan_data_ref().source.binding_ref().name, String("a.csv"))
    assert_equal(kids[1][].scan_data_ref().source.binding_ref().name, String("b.csv"))
    var t = cat.table_of("two")
    assert_equal(len(t.more_sources), 1)
    assert_equal(t.more_sources[0].binding_ref().name, String("b.csv"))
    assert_equal(cat.schema_of("two").field_name(0), String("id"))

    var raised = String()
    try:
        cat.add_sources("none", List[SourceVariant]())
    except e:
        raised = String(e)
    assert_equal(raised, "SqlCatalog.add_sources: table 'none' has no source")
    assert_false(cat.has("none"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

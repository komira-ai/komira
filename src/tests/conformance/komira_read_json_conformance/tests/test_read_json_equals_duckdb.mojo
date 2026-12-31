# =============================================================================
# read_json through libkomira, by value against the pinned DuckDB's read_json
# =============================================================================
#
# rows.jsonl is the input of both engines. Each case is one oracle/<case>.sql:
# DuckDB ran it in the build and wrote <case>.tsv; this test runs the query
# text of the same file (between `COPY (` and `) TO`, with the file name made
# a path) through the published libkomira, loaded by file name (the text is
# bound in this process and its plan bytes run through the library; no engine
# code is imported), and compares the result with DuckDB's by value
# (komira_plan_harness: the TSV read at the engine's schema, compare_canon).
# Row order is compared only where the query states one.
#
# rows_array.json holds the records of rows.jsonl as one JSON array; the default
# format reads it, as format='array' does, and format='newline_delimited' reads
# rows.jsonl. nested.jsonl and nested.json hold one record set with a struct
# column u (a null struct, an absent struct, a record missing a field, an
# integer and a float in one field, fields in another order in one record), as
# lines and as an array.
#
# What the fixture leaves out, and why:
#   * An integer key holding both negative and non-negative values: the pinned
#     DuckDB's read_json gives that column HUGEINT, while the binder here
#     infers BIGINT (values equal, type not). An inference difference
#     (src/jsonl, the SQL binder), not of the scan.
#
#   * test_the_columns_and_their_types_are_duckdbs: the names, order and types
#     of `SELECT *` are the ones DuckDB's read_json gives (types.tsv).
#   * test_<case>_is_duckdbs, one per case of the BUCK list (every row and
#     column, a projection in another order, a comparison filter over NULLs, a
#     boolean filter, a filter on a column left out, count(*), ungrouped
#     aggregates, a string group key with a NULL group) and
#     test_an_order_by_is_duckdbs_in_order: the case's column names, their
#     order and every value (NULLs included) are DuckDB's. Catches a
#     key read at the wrong type or not at all, a missing key that is not
#     NULL, a column order that is not the first-seen key order, a filter or
#     an aggregate over a JSON scan that differs from DuckDB, a count(*) that
#     reads no column and loses the rows, and a refusal where DuckDB answers.
#   * test_a_library_of_wrong_rows_fails_every_check: over the wrong-row
#     stand-in, whose every call succeeds, the comparison of every case and
#     each check of names and types fail.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch, Schema
from komira_plan_harness.canon_text import CanonPolicy
from komira_plan_harness.compare import compare_canon
from komira_plan_harness.duckdb_tsv import duckdb_tsv_canon, parse_duckdb_tsv
from komira_plan_harness.render import render_batch
from komira_sql_door import SqlDoor, open_wrong_row
from runtime_paths import data_path


def _read(name: String) raises -> String:
    var fh = open(data_path(name), "r")
    var text = fh.read()
    fh^.close()
    return text^


def _query(name: String) raises -> String:
    """The query of oracle/<name>.sql, reading rows.jsonl by its path here."""
    var lines = _read(name + ".sql").split("\n")
    var out = String()
    var inside = False
    for i in range(len(lines)):
        var line = String(lines[i])
        if line.startswith(") TO "):
            inside = False
        if inside:
            out += line + "\n"
        if line == "COPY (":
            inside = True
    assert_true(out.byte_length() > 0, name + ".sql holds no query")
    return _with_paths(out)


def _with_paths(var text: String) raises -> String:
    """Each data file named in a query becomes the path it has here."""
    for name in ["rows.jsonl", "rows_array.json", "nested.jsonl", "nested.json"]:
        text = text.replace("'" + name + "'", "'" + data_path(name) + "'")
    return text^


def _run(mut door: SqlDoor, name: String) raises -> RecordBatch:
    return _run_text(door, name, _query(name))


def _run_text(mut door: SqlDoor, name: String, query: String) raises -> RecordBatch:
    var answer = door.ask(query)
    if answer.refused():
        raise Error(name + ": refused at " + answer.step + ": " + answer.reason)
    return answer^.only_batch()


def _check(mut door: SqlDoor, name: String, var policy: CanonPolicy) raises:
    var got = render_batch(_run(door, name), policy^)
    var expected = duckdb_tsv_canon(parse_duckdb_tsv(_read(name + ".tsv")), got)
    var report = compare_canon(expected, got)
    if not report.ok():
        raise Error(name + ": the result is not DuckDB's: " + String(report))


def _duckdb_type(t: ArrowType) raises -> String:
    if t == ArrowType.INT64:
        return "BIGINT"
    if t == ArrowType.FLOAT64:
        return "DOUBLE"
    if t == ArrowType.BOOL:
        return "BOOLEAN"
    if t == ArrowType.STRING:
        return "VARCHAR"
    raise Error("no DuckDB name for the type " + String(t))


def _check_types(schema: Schema) raises:
    var tsv = parse_duckdb_tsv(_read("types.tsv"))
    assert_equal(len(tsv.rows), schema.num_columns(), "the column count")
    for i in range(schema.num_columns()):
        assert_equal(tsv.rows[i][0].value(), schema.field_name(i), "column " + String(i))
        assert_equal(
            tsv.rows[i][1].value(),
            _duckdb_type(schema.field_arrow_type(i)),
            "the type of " + schema.field_name(i),
        )


def _struct_type_text(batch: RecordBatch, index: Int) raises -> String:
    """DuckDB's spelling of a struct column's type, field names unquoted. The
    fields are read from the column: a batch read from an Arrow C stream has
    them there, and not on its schema's `Field`."""
    ref column = batch.column_at(index)
    var out = String("STRUCT(")
    for c in range(column.num_children()):
        if c > 0:
            out += ", "
        out += column.field_name(c) + " " + _duckdb_type(column.child_at(c).arrow_type)
    return out + ")"


def _door() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


def test_the_columns_and_their_types_are_duckdbs() raises:
    var door = _door()
    _check_types(_run(door, "scan_all").schema)


def test_every_row_and_column_is_duckdbs() raises:
    var door = _door()
    _check(door, "scan_all", CanonPolicy.unordered())


def test_a_projection_in_another_order_is_duckdbs() raises:
    var door = _door()
    _check(door, "project_reordered", CanonPolicy.unordered())


def test_a_comparison_filter_over_nulls_is_duckdbs() raises:
    var door = _door()
    _check(door, "filter_compare", CanonPolicy.unordered())


def test_a_boolean_filter_is_duckdbs() raises:
    var door = _door()
    _check(door, "filter_bool", CanonPolicy.unordered())


def test_a_filter_on_a_column_left_out_is_duckdbs() raises:
    var door = _door()
    _check(door, "filter_unprojected", CanonPolicy.unordered())


def test_count_star_is_duckdbs() raises:
    var door = _door()
    _check(door, "count_star", CanonPolicy.unordered())


def test_ungrouped_aggregates_are_duckdbs() raises:
    var door = _door()
    _check(door, "aggregate", CanonPolicy.unordered())


def test_a_string_group_key_with_a_null_group_is_duckdbs() raises:
    var door = _door()
    _check(door, "group_by", CanonPolicy.unordered())


def test_an_order_by_is_duckdbs_in_order() raises:
    var door = _door()
    _check(door, "order_by", CanonPolicy.total())


def test_the_array_file_and_the_lines_file_read_as_duckdbs_rows() raises:
    var door = _door()
    _check(door, "scan_array_format", CanonPolicy.unordered())
    _check(door, "scan_array_auto", CanonPolicy.unordered())
    _check(door, "scan_lines_format", CanonPolicy.unordered())


def test_the_array_file_has_the_columns_and_types_of_the_lines_file() raises:
    var door = _door()
    _check_types(_run(door, "scan_array_auto").schema)


def test_the_fields_of_a_struct_column_are_duckdbs() raises:
    var door = _door()
    _check(door, "nested_fields", CanonPolicy.unordered())
    _check(door, "nested_fields_array", CanonPolicy.unordered())


def test_unnest_of_a_struct_beside_a_column_is_duckdbs() raises:
    var door = _door()
    _check(door, "nested_unnest", CanonPolicy.unordered())


def test_a_filter_on_a_struct_field_taken_out_in_a_subquery_is_duckdbs() raises:
    var door = _door()
    _check(door, "nested_filter", CanonPolicy.unordered())


def _check_struct_type(mut door: SqlDoor) raises:
    var batch = _run_text(
        door, "nested_scan", _with_paths("SELECT * FROM read_json('nested.jsonl')")
    )
    ref schema = batch.schema
    var tsv = parse_duckdb_tsv(_read("nested_types.tsv"))
    assert_equal(len(tsv.rows), schema.num_columns(), "the column count")
    assert_equal(tsv.rows[0][0].value(), schema.field_name(0), "the first column")
    assert_equal(tsv.rows[0][1].value(), "BIGINT", "id")
    assert_equal(tsv.rows[1][0].value(), schema.field_name(1), "the struct column")
    assert_equal(
        tsv.rows[1][1].value().replace('"', ""),
        _struct_type_text(batch, 1),
        "the struct type",
    )


def test_the_struct_column_has_duckdbs_name_and_type() raises:
    var door = _door()
    _check_struct_type(door)


def _expect_wrong_rows(name: String, error: String) raises:
    """`error` is a difference from DuckDB, not a refusal or no error at all."""
    assert_true(error.byte_length() > 0, name + " passed over the wrong rows")
    assert_true("refused at" not in error and "SQL_DOOR_" not in error, name + ": " + error)


def test_a_library_of_wrong_rows_fails_every_check() raises:
    var door = open_wrong_row(data_path("standin/wrong_row.lib"))
    var names: List[String] = [
        "scan_all",
        "project_reordered",
        "filter_compare",
        "filter_bool",
        "filter_unprojected",
        "count_star",
        "aggregate",
        "group_by",
        "order_by",
        "scan_array_format",
        "scan_array_auto",
        "scan_lines_format",
        "nested_fields",
        "nested_fields_array",
        "nested_unnest",
        "nested_filter",
    ]
    for i in range(len(names)):
        var error = String("")
        try:
            _check(
                door,
                names[i],
                CanonPolicy.total() if names[i] == "order_by" else CanonPolicy.unordered(),
            )
        except e:
            error = String(e)
        _expect_wrong_rows(names[i], error)
    for name in ["scan_all", "scan_array_auto"]:
        var error = String("")
        try:
            _check_types(_run(door, name).schema)
        except e:
            error = String(e)
        _expect_wrong_rows(String(name) + " types", error)
    var error = String("")
    try:
        _check_struct_type(door)
    except e:
        error = String(e)
    _expect_wrong_rows("nested_scan types", error)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# Direct tests of file_binding.file_sources: the bind-time schema and the
# sources of CSV and JSON files.
# =============================================================================
#
# Every input file is written under $TEST_TMPDIR by the test itself. What each
# test proves:
#   1. csv_file_schema on `k;name` rows with delimiter ';' and has_header True
#      gives 2 columns, `k` int64 and `name` string.
#   2. The same file with all_varchar gives the same 2 names, both STRING, with
#      the inferred nullability.
#   3. has_header False reads the header row as data: the names are
#      `column0`, `column1` (DuckDB's), never `k`, and column 0 is STRING
#      because it holds `k`.
#   4. skip passes note lines before the header; a skip past the last line
#      raises CSV_SKIP_PAST_END at bind.
#   5. A CSV file holding only blank lines raises `inferred ZERO columns`.
#      (A 0-byte file never reaches the guard: mapping it raises first.)
#   6. A `.csv.gz` file binds to the same schema as its plain text, through
#      the decompressing arm.
#   7. json_file_schema on a 2-record `.jsonl` file gives its 2 keys; a
#      `.jsonl.gz` file gives the same; a file of blank lines raises
#      `inferred ZERO columns`.
#   8. _jsonl_prefix_end: a short span ends at its length; a long span snaps
#      back to just past its last newline inside 256 KiB; a long span with no
#      newline in that window ends at 256 KiB.
#   9. json_file_bind over one JSON array of records: the array file says it is
#      an array and binds the schema of the same records as lines; `auto` and
#      `array` agree on it; leading whitespace and a `.gz` file bind alike.
#  10. json_file_bind refuses `format='array'` on a lines file naming its first
#      character, `format='newline_delimited'` on an array file, an array of
#      arrays, a malformed array and an empty array, each by name.
#  11. _first_char_text names the first character that is not whitespace after
#      an optional byte order mark: a printable byte quoted, any other byte as
#      `byte 0xNN`, and `end of file` for a text holding none.
#  12. csv_files_schema over one file is that file's schema; over two files it is
#      what merge_csv_schema makes of the two; a file of another column count
#      is refused by name.
#  13. json_files_bind over two files merges as merge_json_schema does and says
#      for each file whether it is an array; json_files_schema is its schema;
#      a format the other file does not match, and two types no type holds, are
#      refused by name.
#  14. A STRUCT field null in every record of every file is STRING, and null in
#      one file takes the other file's type.
#  15. csv_file_sources builds one source per file, in order: the path, the
#      schema, the delimiter, has_header, skip, the RFC4180 quote style and the
#      file's own mtime; a file that cannot be stat'ed is pinned to 0.
#  16. json_file_sources builds one source per file, in order: the path, the
#      schema, the file's own mtime and whether the file is an array.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from byte_buffer.file_identity import FileIdentity
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from csv.csv_options import QUOTE_STYLE_TAG_RFC4180
from file_binding.file_sources import (
    _first_char_text,
    _jsonl_prefix_end,
    csv_file_schema,
    csv_file_sources,
    csv_files_schema,
    json_file_bind,
    json_file_schema,
    json_file_sources,
    json_files_bind,
    json_files_schema,
)
from file_binding.matched_files import merge_csv_schema, merge_json_schema
from file_binding.read_options import (
    FileReadOptions,
    JSON_FORMAT_ARRAY,
    JSON_FORMAT_AUTO,
    JSON_FORMAT_NEWLINE_DELIMITED,
)
from libc.chunked_write import write_chunked
from parquet_api.types import CompressionCodec
from parquet_codec.compression import compress, compress_bound
from runtime_paths import test_tmpdir
from scan_source.csv_source import CsvSource
from scan_source.json_source import JsonSource
from scan_source.source_variant import (
    SourceVariant,
    SOURCE_VARIANT_CSV,
    SOURCE_VARIANT_JSON,
)


# =============================================================================
# Helpers
# =============================================================================


def _scratch_path(name: String) raises -> String:
    """`name` under this run's private scratch directory."""
    return test_tmpdir() + String("/") + name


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


def _gzip(payload: Span[UInt8, _]) raises -> List[UInt8]:
    var bound = compress_bound(CompressionCodec.GZIP, len(payload))
    var buf = OwnedAlignedBuffer(bound)
    var n = compress(CompressionCodec.GZIP, payload, buf.into_span_capacity())
    var out = List[UInt8]()
    var span = buf.into_span_capacity()
    for i in range(n):
        out.append(span[i])
    return out^


comptime _CSV_TEXT = "k;name\n1;alpha\n2;beta\n3;gamma\n"
comptime _JSONL_TEXT = '{"a": 1, "b": "x"}\n{"a": 2, "b": "y"}\n'
comptime _ARRAY_TEXT = '[\n  {"a": 1, "b": "x"},\n  {"a": 2, "b": "y"}\n]\n'


def _semicolon_opts() -> FileReadOptions:
    var o = FileReadOptions()
    o.delimiter = UInt8(ord(";"))
    o.has_header = True
    return o^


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


def _text_of(bytes: List[UInt8]) -> String:
    return _first_char_text(Span(bytes))


def _csv_files_refusal(files: List[String], opts: FileReadOptions) -> String:
    try:
        _ = csv_files_schema(files, opts)
    except e:
        return String(e)
    return String("(bound)")


def _json_files_refusal(files: List[String], fmt: UInt8) -> String:
    try:
        _ = json_files_bind(files, fmt)
    except e:
        return String(e)
    return String("(bound)")


def _expect_bind_error(
    path: String, fmt: UInt8, *needles: String
) raises:
    var raised = False
    try:
        _ = json_file_bind(path, fmt)
    except e:
        raised = True
        var msg = String(e)
        for n in needles:
            assert_true(msg.find(n).or_else(-1) >= 0, "missing '" + n + "' in: " + msg)
    assert_true(raised, "the bind must raise")


# =============================================================================
# 1-6: csv_file_schema
# =============================================================================


def test_csv_semicolon_header_gives_two_typed_columns() raises:
    var path = _write_text("t1.csv", _CSV_TEXT)
    var s = csv_file_schema(path, _semicolon_opts())
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_at_unchecked(0).name, "k")
    assert_equal(s.field_at_unchecked(1).name, "name")
    assert_true(s.field_at_unchecked(0).arrow_type == ArrowType.INT64, "k is int64")
    assert_true(s.field_at_unchecked(1).arrow_type == ArrowType.STRING, "name is string")


def test_csv_all_varchar_types_every_column_string() raises:
    var path = _write_text("t2.csv", _CSV_TEXT)
    var inferred = csv_file_schema(path, _semicolon_opts())
    var o = _semicolon_opts()
    o.all_varchar = True
    var s = csv_file_schema(path, o)
    assert_equal(s.num_columns(), 2)
    for i in range(2):
        var f = s.field_at_unchecked(i)
        assert_equal(f.name, inferred.field_at_unchecked(i).name)
        assert_true(f.arrow_type == ArrowType.STRING, "all_varchar column is string")
        assert_equal(f.nullable, inferred.field_at_unchecked(i).nullable)


def test_csv_has_header_false_reads_header_row_as_data() raises:
    var path = _write_text("t3.csv", _CSV_TEXT)
    var o = _semicolon_opts()
    o.has_header = False
    var s = csv_file_schema(path, o)
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_at_unchecked(0).name, "column0")
    assert_equal(s.field_at_unchecked(1).name, "column1")
    assert_true(
        s.field_at_unchecked(0).arrow_type == ArrowType.STRING,
        "column 0 holds the text `k`, so it is string",
    )


def test_csv_skip_passes_note_lines_before_the_header() raises:
    var path = _write_text("t_skip.csv", "till export, run 7\n\"daily\" notes\n" + _CSV_TEXT)
    var o = _semicolon_opts()
    o.skip = 2
    var s = csv_file_schema(path, o)
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_at_unchecked(0).name, "k")
    assert_equal(s.field_at_unchecked(1).name, "name")
    assert_true(s.field_at_unchecked(0).arrow_type == ArrowType.INT64, "k is int64")
    assert_true(s.field_at_unchecked(1).arrow_type == ArrowType.STRING, "name is string")


def test_csv_skip_past_the_last_line_raises_at_bind() raises:
    var path = _write_text("t_skip_end.csv", _CSV_TEXT)
    var o = _semicolon_opts()
    o.skip = 99
    var raised = False
    try:
        _ = csv_file_schema(path, o)
    except e:
        raised = True
        assert_true(
            "CSV_SKIP_PAST_END: skip=99 skips every line of the file, which has 4 lines"
            in String(e),
            String(e),
        )
    assert_true(raised, "skip past the end must raise")


def test_csv_blank_file_raises_zero_columns() raises:
    var path = _write_text("t4.csv", "\n\n")
    var raised = False
    try:
        _ = csv_file_schema(path, _semicolon_opts())
    except e:
        raised = True
        var msg = String(e)
        assert_true(msg.find("inferred ZERO columns").or_else(-1) >= 0, msg)
        assert_true(msg.find("read_csv('").or_else(-1) >= 0, msg)
    assert_true(raised, "a CSV file of blank lines must raise")


def test_csv_gz_binds_through_the_decompressing_arm() raises:
    var plain = _write_text("t5.csv", _CSV_TEXT)
    var gz = _write("t5.csv.gz", _gzip(_bytes_of(_CSV_TEXT)))
    _assert_same_schema(
        csv_file_schema(gz, _semicolon_opts()),
        csv_file_schema(plain, _semicolon_opts()),
        "csv.gz",
    )


# =============================================================================
# 7-8: json_file_schema and its prefix
# =============================================================================


def test_json_schema_plain_and_gz() raises:
    var plain = _write_text("t6.jsonl", _JSONL_TEXT)
    var s = json_file_schema(plain)
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_at_unchecked(0).name, "a")
    assert_equal(s.field_at_unchecked(1).name, "b")
    var gz = _write("t6.jsonl.gz", _gzip(_bytes_of(_JSONL_TEXT)))
    _assert_same_schema(json_file_schema(gz), s, "jsonl.gz")


def test_json_blank_file_raises_zero_columns() raises:
    var path = _write_text("t6b.jsonl", "\n\n")
    var raised = False
    try:
        _ = json_file_schema(path)
    except e:
        raised = True
        var msg = String(e)
        assert_true(msg.find("inferred ZERO columns").or_else(-1) >= 0, msg)
        assert_true(msg.find("read_json('").or_else(-1) >= 0, msg)
    assert_true(raised, "a JSONL file of blank lines must raise")


def test_jsonl_prefix_end_bounds_and_snaps() raises:
    comptime CAP = 256 * 1024
    # At the bound: the whole span, even with a newline inside it.
    var exact = List[UInt8](length=CAP, fill=UInt8(ord("x")))
    exact[10] = UInt8(0x0A)
    assert_equal(_jsonl_prefix_end(Span(exact)), CAP)
    # Past the bound, newlines at 99 and CAP - 10: snap to just past the
    # last one inside the window.
    var long = List[UInt8](length=CAP + 100, fill=UInt8(ord("x")))
    long[99] = UInt8(0x0A)
    long[CAP - 10] = UInt8(0x0A)
    long[CAP + 50] = UInt8(0x0A)
    assert_equal(_jsonl_prefix_end(Span(long)), CAP - 9)
    # Past the bound with no newline in the window: the window itself.
    var flat = List[UInt8](length=CAP + 1, fill=UInt8(ord("x")))
    assert_equal(_jsonl_prefix_end(Span(flat)), CAP)


# =============================================================================
# 9-10: read_json over one JSON array of records
# =============================================================================


def test_json_array_file_binds_the_schema_of_its_lines_file() raises:
    var arr = _write_text("a1.json", _ARRAY_TEXT)
    var lines = _write_text("a1.jsonl", _JSONL_TEXT)
    var b = json_file_bind(arr)
    assert_true(b.is_array, "an array file says so")
    _assert_same_schema(b.schema, json_file_schema(lines), "array vs lines")
    assert_false(json_file_bind(lines).is_array)


def test_json_auto_and_explicit_array_agree_on_an_array_file() raises:
    var arr = _write_text("a2.json", _ARRAY_TEXT)
    var auto = json_file_bind(arr, JSON_FORMAT_AUTO)
    var explicit = json_file_bind(arr, JSON_FORMAT_ARRAY)
    assert_true(auto.is_array)
    assert_true(explicit.is_array)
    _assert_same_schema(auto.schema, explicit.schema, "auto vs array")
    var lines = _write_text("a2.jsonl", _JSONL_TEXT)
    var nd = json_file_bind(lines, JSON_FORMAT_NEWLINE_DELIMITED)
    assert_false(nd.is_array)


def test_json_array_file_with_leading_whitespace_is_an_array() raises:
    var arr = _write_text("a3.json", "  \n\t" + _ARRAY_TEXT)
    assert_true(json_file_bind(arr).is_array)


def test_json_gz_array_file_binds_through_the_decompressing_arm() raises:
    var gz = _write("a4.json.gz", _gzip(_bytes_of(_ARRAY_TEXT)))
    var b = json_file_bind(gz)
    assert_true(b.is_array)
    assert_equal(b.schema.num_columns(), 2)


def test_json_format_array_on_a_lines_file_is_refused_naming_the_character() raises:
    var lines = _write_text("a5.jsonl", _JSONL_TEXT)
    _expect_bind_error(
        lines,
        JSON_FORMAT_ARRAY,
        "read_json('" + lines + "', format='array')",
        "the file is not one JSON array: its first character is '{'",
        "use format='auto' or 'newline_delimited'",
    )


def test_json_format_newline_delimited_on_an_array_file_is_refused() raises:
    var arr = _write_text("a6.json", _ARRAY_TEXT)
    _expect_bind_error(
        arr,
        JSON_FORMAT_NEWLINE_DELIMITED,
        "format='newline_delimited'",
        "the file is one JSON array",
        "use format='auto' or 'array'",
    )


def test_json_array_of_arrays_is_refused_naming_the_problem() raises:
    var path = _write_text("a7.json", "[[1, 2], [3]]")
    _expect_bind_error(path, JSON_FORMAT_AUTO, "read_json('" + path + "')", "json array:")


def test_json_malformed_array_is_refused_naming_the_problem() raises:
    var path = _write_text("a8.json", '[{"a": 1}, {"a": 2}')
    _expect_bind_error(path, JSON_FORMAT_AUTO, "read_json('" + path + "')", "json array:")


def test_json_empty_array_has_no_records() raises:
    var path = _write_text("a9.json", "[]")
    _expect_bind_error(path, JSON_FORMAT_AUTO, "inferred ZERO columns", "the array has no records")


# =============================================================================
# 11: the first character of a refused JSON text
# =============================================================================


def test_first_char_is_a_printable_byte_quoted() raises:
    assert_equal(_text_of(_bytes_of("{\"a\": 1}")), "'{'")
    assert_equal(_text_of(_bytes_of("!")), "'!'")
    assert_equal(_text_of(_bytes_of("~")), "'~'")


def test_first_char_skips_whitespace_and_a_byte_order_mark() raises:
    assert_equal(_text_of(_bytes_of(" \t\r\n[")), "'['")
    var bom: List[UInt8] = [UInt8(0xEF), UInt8(0xBB), UInt8(0xBF)]
    var with_text = bom.copy()
    with_text.append(UInt8(0x20))
    with_text.append(UInt8(ord("{")))
    assert_equal(_text_of(with_text), "'{'")


def test_first_char_that_is_not_printable_is_named_by_its_byte() raises:
    var nul: List[UInt8] = [UInt8(0x05)]
    assert_equal(_text_of(nul), "byte 0x05")
    var del_byte: List[UInt8] = [UInt8(0x7F)]
    assert_equal(_text_of(del_byte), "byte 0x7F")
    var high: List[UInt8] = [UInt8(0xAB)]
    assert_equal(_text_of(high), "byte 0xAB")
    var short_bom: List[UInt8] = [UInt8(0xEF), UInt8(0xBB)]
    assert_equal(_text_of(short_bom), "byte 0xEF")


def test_first_char_of_a_text_with_none_is_end_of_file() raises:
    assert_equal(_text_of(List[UInt8]()), "end of file")
    assert_equal(_text_of(_bytes_of(" \n\t\r")), "end of file")
    var bom_only: List[UInt8] = [UInt8(0xEF), UInt8(0xBB), UInt8(0xBF)]
    assert_equal(_text_of(bom_only), "end of file")


def test_json_format_array_on_a_blank_file_names_end_of_file() raises:
    var path = _write_text("a12.json", "  \n")
    _expect_bind_error(
        path,
        JSON_FORMAT_ARRAY,
        "the file is not one JSON array: its first character is end of file;",
    )


# =============================================================================
# 12-14: csv_files_schema, json_files_bind, json_files_schema
# =============================================================================


def test_csv_files_schema_of_one_file_is_that_files_schema() raises:
    var a = _write_text("f1_a.csv", "id;amt\n1;2\n")
    var files: List[String] = [a]
    _assert_same_schema(
        csv_files_schema(files, _semicolon_opts()),
        csv_file_schema(a, _semicolon_opts()),
        "one file",
    )


def test_csv_files_schema_merges_two_files_as_merge_csv_schema() raises:
    var a = _write_text("f2_a.csv", "id;amt\n1;2\n")
    var b = _write_text("f2_b.csv", "id;amt\n3;1.5\n")
    var files: List[String] = [a, b]
    var got = csv_files_schema(files, _semicolon_opts())
    var want = merge_csv_schema(
        csv_file_schema(a, _semicolon_opts()),
        a,
        csv_file_schema(b, _semicolon_opts()),
        b,
    )
    _assert_same_schema(got, want, "two csv files")
    assert_true(got.field_arrow_type(0) == ArrowType.INT64, "id")
    assert_true(got.field_arrow_type(1) == ArrowType.FLOAT64, "amt widened")


def test_csv_files_schema_refuses_a_file_of_another_column_count() raises:
    var a = _write_text("f3_a.csv", "id;amt\n1;2\n")
    var b = _write_text("f3_b.csv", "id\n3\n")
    var files: List[String] = [a, b]
    assert_equal(
        _csv_files_refusal(files, _semicolon_opts()),
        "CSV_FILES_SCHEMA_MISMATCH: '" + b + "' differs from '" + a
        + "': it has 1 columns, the first file has 2",
    )


def test_json_files_bind_merges_two_files_as_merge_json_schema() raises:
    var a = _write_text("g1_a.jsonl", '{"id": 1, "v": "x"}\n')
    var b = _write_text("g1_b.json", '[{"id": 2.5, "w": true}]')
    var files: List[String] = [a, b]
    var bound = json_files_bind(files)
    var want = merge_json_schema(
        json_file_schema(a), a, json_file_schema(b), b
    )
    _assert_same_schema(bound.schema, want, "two json files")
    assert_equal(bound.schema.num_columns(), 3)
    assert_equal(bound.schema.field_name(0), "id")
    assert_equal(bound.schema.field_name(1), "v")
    assert_equal(bound.schema.field_name(2), "w")
    assert_true(bound.schema.field_arrow_type(0) == ArrowType.FLOAT64, "id widened")
    assert_equal(len(bound.is_array), 2)
    assert_false(bound.is_array[0])
    assert_true(bound.is_array[1])
    _assert_same_schema(json_files_schema(files), bound.schema, "json_files_schema")


def test_json_files_bind_of_one_file_is_that_files_binding() raises:
    var a = _write_text("g2_a.json", _ARRAY_TEXT)
    var files: List[String] = [a]
    var bound = json_files_bind(files)
    _assert_same_schema(bound.schema, json_file_schema(a), "one file")
    assert_equal(len(bound.is_array), 1)
    assert_true(bound.is_array[0])


def test_json_files_bind_checks_every_file_against_the_format() raises:
    var a = _write_text("g3_a.jsonl", _JSONL_TEXT)
    var b = _write_text("g3_b.json", _ARRAY_TEXT)
    var files: List[String] = [a, b]
    assert_equal(
        _json_files_refusal(files, JSON_FORMAT_NEWLINE_DELIMITED),
        "SQL bind error: read_json('" + b + "',"
        + " format='newline_delimited'): the file is one JSON array, not"
        + " one record per line; use format='auto' or 'array'",
    )


def test_json_files_bind_refuses_two_types_no_type_holds() raises:
    var a = _write_text("g4_a.jsonl", '{"id": 1}\n')
    var b = _write_text("g4_b.jsonl", '{"id": "x"}\n')
    var files: List[String] = [a, b]
    var msg = _json_files_refusal(files, JSON_FORMAT_AUTO)
    assert_true(
        msg.startswith("JSON_FILES_SCHEMA_MISMATCH: column 'id' is "), msg
    )
    assert_true(msg.find("in '" + b + "' and ").or_else(-1) >= 0, msg)
    assert_true(msg.find(", from '" + a + "'").or_else(-1) >= 0, msg)


def test_json_struct_field_null_in_one_file_takes_the_other_files_type() raises:
    var a = _write_text("h1_a.jsonl", '{"u": {"a": null}}\n')
    var b = _write_text("h1_b.jsonl", '{"u": {"a": 1}}\n')
    var files: List[String] = [a, b]
    var bound = json_files_bind(files)
    var u = bound.schema.field_at_unchecked(0)
    assert_equal(u.num_children(), 1)
    assert_true(u.child_arrow_type(0) == ArrowType.INT64, "takes b's type")


def test_json_struct_field_null_in_every_record_of_every_file_is_string() raises:
    var a = _write_text("h2_a.json", '{"u": {"a": null}}\n')
    var b = _write_text("h2_b.json", '[{"u": {"a": null}}]')
    var files: List[String] = [a, b]
    var merged = json_files_bind(files)
    assert_true(
        merged.schema.field_at_unchecked(0).child_arrow_type(0) == ArrowType.STRING,
        "null in every file",
    )
    var one = json_file_bind(a)
    assert_true(
        one.schema.field_at_unchecked(0).child_arrow_type(0) == ArrowType.STRING,
        "null in the one file",
    )
    var arr = json_file_bind(b)
    assert_true(
        arr.schema.field_at_unchecked(0).child_arrow_type(0) == ArrowType.STRING,
        "null in the one array file",
    )


# =============================================================================
# 15: csv_file_sources
# =============================================================================


def test_csv_file_sources_carry_path_schema_dialect_and_mtime() raises:
    var a = _write_text("s1_a.csv", "id;amt\n1;2\n")
    var b = _write_text("s1_b.csv", "id;amt\n3;1.5\n")
    var files: List[String] = [a, b]
    var opts = _semicolon_opts()
    var schema = csv_files_schema(files, opts)
    var sources = csv_file_sources(files, schema, opts)
    assert_equal(len(sources), 2)
    for i in range(2):
        ref source = sources[i]
        assert_equal(Int(source.tag), Int(SOURCE_VARIANT_CSV))
        ref binding = source.binding_ref()
        assert_equal(binding.name, files[i])
        assert_equal(binding.params.get_str(String("path")), files[i])
        assert_equal(
            binding.params.get_i64("quote_style_tag", Int64(-1)),
            Int64(QUOTE_STYLE_TAG_RFC4180),
        )
        assert_equal(binding.params.get_i64("delimiter", 0), Int64(ord(";")))
        assert_equal(binding.params.get_i64("has_header", -1), Int64(1))
        assert_false(binding.params.has(String("skip")), "no skip, no param")
        _assert_same_schema(binding.schema, schema, "source schema")
        assert_equal(binding.snapshot_token, _mtime(files[i]))
        assert_true(binding.snapshot_token != 0, "a written file has an mtime")
        var want = SourceVariant(
            CsvSource(
                String(files[i]), schema.copy(), mtime_ns=_mtime(files[i]),
                quote_style_tag=QUOTE_STYLE_TAG_RFC4180,
                delimiter=UInt8(ord(";")), has_header=True,
            )
        )
        assert_equal(source.fingerprint(), want.fingerprint(), "dialect + mtime")


def test_csv_file_sources_carry_skip_and_no_header() raises:
    var a = _write_text("s2_a.csv", "note\n1;2\n")
    var files: List[String] = [a]
    var opts = _semicolon_opts()
    opts.has_header = False
    opts.skip = 1
    var schema = csv_files_schema(files, opts)
    var sources = csv_file_sources(files, schema, opts)
    assert_equal(len(sources), 1)
    ref binding = sources[0].binding_ref()
    assert_equal(binding.params.get_i64("has_header", -1), Int64(0))
    assert_equal(binding.params.get_i64("skip", 0), Int64(1))
    var want = SourceVariant(
        CsvSource(
            String(a), schema.copy(), mtime_ns=_mtime(a),
            quote_style_tag=QUOTE_STYLE_TAG_RFC4180,
            delimiter=UInt8(ord(";")), has_header=False, skip=1,
        )
    )
    assert_equal(sources[0].fingerprint(), want.fingerprint(), "skip is in the source")


def test_csv_file_sources_pin_a_file_that_cannot_be_stat_ed_to_zero() raises:
    var present = _write_text("s3_a.csv", "id;amt\n1;2\n")
    var schema = csv_file_schema(present, _semicolon_opts())
    var missing = _scratch_path("s3_missing.csv")
    var files: List[String] = [missing]
    var sources = csv_file_sources(files, schema, _semicolon_opts())
    assert_equal(len(sources), 1)
    assert_equal(sources[0].binding_ref().snapshot_token, UInt64(0))
    assert_equal(sources[0].binding_ref().name, missing)


# =============================================================================
# 16: json_file_sources
# =============================================================================


def test_json_file_sources_carry_path_schema_mtime_and_is_array() raises:
    var a = _write_text("s4_a.jsonl", '{"id": 1, "v": "x"}\n')
    var b = _write_text("s4_b.json", '[{"id": 2, "v": "y"}]')
    var files: List[String] = [a, b]
    var bound = json_files_bind(files)
    var sources = json_file_sources(files, bound)
    assert_equal(len(sources), 2)
    for i in range(2):
        ref source = sources[i]
        assert_equal(Int(source.tag), Int(SOURCE_VARIANT_JSON))
        ref binding = source.binding_ref()
        assert_equal(binding.name, files[i])
        assert_equal(binding.params.get_str(String("path")), files[i])
        _assert_same_schema(binding.schema, bound.schema, "source schema")
        assert_equal(binding.snapshot_token, _mtime(files[i]))
        assert_true(binding.snapshot_token != 0, "a written file has an mtime")
        var want = SourceVariant(
            JsonSource(
                String(files[i]), bound.schema.copy(),
                mtime_ns=_mtime(files[i]), is_array=bound.is_array[i],
            )
        )
        assert_equal(source.fingerprint(), want.fingerprint(), "mtime + is_array")
    assert_false(
        sources[0].binding_ref().params.has(String("format")),
        "a lines file has no format",
    )
    assert_equal(
        sources[1].binding_ref().params.get_str(String("format")), "array"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

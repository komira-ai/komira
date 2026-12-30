# =============================================================================
# file_binding.matched_files: the files a CSV or JSON name that is a glob
# pattern reads, and the one schema they share.
# =============================================================================
#
# Every input file is written under $TEST_TMPDIR, in a folder of the test's
# own. What each test holds:
#   1. matched_files of a name with no pattern character is that name,
#      unlooked-up (a missing file stays for the reader to refuse).
#   2. `*` matches within one folder, sorted byte-wise; a file whose name starts
#      with `.` and a file of another suffix are left out.
#   3. `?` matches exactly one character (`m?.csv` takes m1 and m2, not m10).
#   4. `**` matches no folder and any depth of folders, sorted byte-wise over
#      the whole path; `{a,b}` takes either name.
#   5. A pattern matching nothing raises `<CODE>: no file matches '<pattern>'`
#      word for word, with the code the caller names.
#   6. merge_csv_schema: equal types stay; BIGINT and DOUBLE make DOUBLE in
#      either order; BIGINT and VARCHAR, and DATE and BIGINT, make VARCHAR; a
#      column nullable in either file is nullable.
#   7. merge_csv_schema refuses another column count and another name at one
#      position, word for word.
#   8. merge_json_schema: the keys of both in first-seen order; NULL takes the
#      other type in either order; BIGINT and DOUBLE make DOUBLE; BIGINT and
#      VARCHAR are refused word for word.
#   9. merge_json_schema of two STRUCT keys: the fields of both in first-seen
#      order, BIGINT and DOUBLE fields make DOUBLE, a NULL field takes the
#      other type in either order, and a field of two other types is refused
#      word for word, named `key.field`.
#  10. merge_json_schema keeps a key only the first file has, keeps a key of
#      equal types in both files, and a STRUCT key against a NULL key takes
#      the STRUCT; DOUBLE then BIGINT make DOUBLE for a key and for a field.
#  11. merge_json_schema of two STRUCT keys with equal field types keeps them,
#      and a field of the first file that the second lacks is kept.

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from file_binding.matched_files import (
    CSV_GLOB_NO_MATCH,
    JSON_GLOB_NO_MATCH,
    matched_files,
    merge_csv_schema,
    merge_json_schema,
)
from libc.posix import _read_env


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


def _schema(
    names: List[String], types: List[ArrowType], nullable: Bool
) -> Schema:
    var sb = SchemaBuilder()
    for i in range(len(names)):
        sb.add_field(Field(names[i], types[i], nullable))
    return sb.build()


def _two(a: String, ta: ArrowType, b: String, tb: ArrowType) -> Schema:
    var names: List[String] = [a, b]
    var types: List[ArrowType] = [ta, tb]
    return _schema(names, types, True)


def _one(name: String, t: ArrowType, nullable: Bool = True) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, t, nullable))
    return sb.build()


def _message_of_files(path: String, code: String) -> String:
    try:
        _ = matched_files(path, code)
    except e:
        return String(e)
    return String()


def _message_of_csv_merge(a: Schema, b: Schema) -> String:
    try:
        _ = merge_csv_schema(a, "f1.csv", b, "f2.csv")
    except e:
        return String(e)
    return String()


def _message_of_json_merge(a: Schema, b: Schema) -> String:
    try:
        _ = merge_json_schema(a, "f1.jsonl", b, "f2.jsonl")
    except e:
        return String(e)
    return String()


# =============================================================================
# matched_files
# =============================================================================


def test_plain_name_is_itself() raises:
    var files = matched_files("no/such/dir/f.csv", CSV_GLOB_NO_MATCH)
    assert_equal(len(files), 1)
    assert_equal(files[0], String("no/such/dir/f.csv"))


def test_star_matches_one_folder_sorted() raises:
    var d = _dir("pat_star")
    _ = _put(d, "b.csv", "x\n1\n")
    _ = _put(d, "a.csv", "x\n1\n")
    _ = _put(d, ".hidden.csv", "x\n1\n")
    _ = _put(d, "notes.txt", "x\n1\n")
    makedirs(d + "/sub", exist_ok=True)
    _ = _put(d + "/sub", "c.csv", "x\n1\n")
    var files = matched_files(d + "/*.csv", CSV_GLOB_NO_MATCH)
    assert_equal(len(files), 2)
    assert_equal(files[0], d + "/a.csv")
    assert_equal(files[1], d + "/b.csv")


def test_question_mark_matches_one_character() raises:
    var d = _dir("pat_question")
    _ = _put(d, "m1.csv", "x\n1\n")
    _ = _put(d, "m2.csv", "x\n1\n")
    _ = _put(d, "m10.csv", "x\n1\n")
    var files = matched_files(d + "/m?.csv", CSV_GLOB_NO_MATCH)
    assert_equal(len(files), 2)
    assert_equal(files[0], d + "/m1.csv")
    assert_equal(files[1], d + "/m2.csv")


def test_globstar_and_braces() raises:
    var d = _dir("pat_globstar")
    makedirs(d + "/2026/jan", exist_ok=True)
    _ = _put(d, "c.csv", "x\n1\n")
    _ = _put(d + "/2026", "b.csv", "x\n1\n")
    _ = _put(d + "/2026/jan", "a.csv", "x\n1\n")
    var files = matched_files(d + "/**/*.csv", CSV_GLOB_NO_MATCH)
    assert_equal(len(files), 3)
    assert_equal(files[0], d + "/2026/b.csv")
    assert_equal(files[1], d + "/2026/jan/a.csv")
    assert_equal(files[2], d + "/c.csv")
    var either = matched_files(d + "/{c,z}.csv", CSV_GLOB_NO_MATCH)
    assert_equal(len(either), 1)
    assert_equal(either[0], d + "/c.csv")


def test_no_match_is_named() raises:
    var d = _dir("pat_none")
    _ = _put(d, "a.csv", "x\n1\n")
    var pattern = d + "/none_*.csv"
    assert_equal(
        _message_of_files(pattern, CSV_GLOB_NO_MATCH),
        "CSV_GLOB_NO_MATCH: no file matches '" + pattern + "'",
    )
    assert_equal(
        _message_of_files(pattern, JSON_GLOB_NO_MATCH),
        "JSON_GLOB_NO_MATCH: no file matches '" + pattern + "'",
    )


# =============================================================================
# merge_csv_schema / merge_json_schema
# =============================================================================


def test_csv_merge_widens_types() raises:
    var same = merge_csv_schema(
        _one("a", ArrowType.INT64, False), "f1", _one("a", ArrowType.INT64, False), "f2"
    )
    assert_true(same.field_arrow_type(0) == ArrowType.INT64, "equal stays")
    assert_false(same.field_at_unchecked(0).nullable, "both NOT NULL stays")
    var up = merge_csv_schema(
        _one("a", ArrowType.INT64), "f1", _one("a", ArrowType.FLOAT64), "f2"
    )
    assert_true(up.field_arrow_type(0) == ArrowType.FLOAT64, "int then double")
    var down = merge_csv_schema(
        _one("a", ArrowType.FLOAT64), "f1", _one("a", ArrowType.INT64), "f2"
    )
    assert_true(down.field_arrow_type(0) == ArrowType.FLOAT64, "double then int")
    var text = merge_csv_schema(
        _one("a", ArrowType.INT64), "f1", _one("a", ArrowType.STRING), "f2"
    )
    assert_true(text.field_arrow_type(0) == ArrowType.STRING, "int then text")
    var date = merge_csv_schema(
        _one("a", ArrowType.DATE32), "f1", _one("a", ArrowType.INT64), "f2"
    )
    assert_true(date.field_arrow_type(0) == ArrowType.STRING, "date then int")
    var nullable = merge_csv_schema(
        _one("a", ArrowType.INT64, False), "f1", _one("a", ArrowType.INT64, True), "f2"
    )
    assert_true(nullable.field_at_unchecked(0).nullable, "nullable in one")
    assert_equal(nullable.field_name(0), String("a"))


def test_csv_merge_refuses_other_columns() raises:
    var two = _two("id", ArrowType.INT64, "amt", ArrowType.INT64)
    var renamed = _two("id", ArrowType.INT64, "name", ArrowType.STRING)
    assert_equal(
        _message_of_csv_merge(two, _one("id", ArrowType.INT64)),
        "CSV_FILES_SCHEMA_MISMATCH: 'f2.csv' differs from 'f1.csv': it has 1"
        " columns, the first file has 2",
    )
    assert_equal(
        _message_of_csv_merge(two, renamed),
        "CSV_FILES_SCHEMA_MISMATCH: 'f2.csv' differs from 'f1.csv': column 1"
        " is 'name', the first file has 'amt'",
    )


def test_json_merge_unions_keys() raises:
    var a_names: List[String] = [String("id"), String("v"), String("n")]
    var a_types: List[ArrowType] = [
        ArrowType.INT64, ArrowType.STRING, ArrowType.NULL
    ]
    var a = _schema(a_names, a_types, True)
    var b_names: List[String] = [
        String("w"), String("id"), String("n"), String("v")
    ]
    var b_types: List[ArrowType] = [
        ArrowType.FLOAT64, ArrowType.FLOAT64, ArrowType.BOOL, ArrowType.NULL
    ]
    var b = _schema(b_names, b_types, True)
    var m = merge_json_schema(a, "f1", b, "f2")
    assert_equal(m.num_columns(), 4)
    assert_equal(m.field_name(0), String("id"))
    assert_true(m.field_arrow_type(0) == ArrowType.FLOAT64, "int then double")
    assert_equal(m.field_name(1), String("v"))
    assert_true(m.field_arrow_type(1) == ArrowType.STRING, "text then null")
    assert_equal(m.field_name(2), String("n"))
    assert_true(m.field_arrow_type(2) == ArrowType.BOOL, "null then bool")
    assert_equal(m.field_name(3), String("w"))
    assert_true(m.field_arrow_type(3) == ArrowType.FLOAT64, "a new key")
    var down = merge_json_schema(
        _one("x", ArrowType.FLOAT64), "f1", _one("x", ArrowType.INT64), "f2"
    )
    assert_true(down.field_arrow_type(0) == ArrowType.FLOAT64, "double then int")


def test_json_merge_refuses_two_types() raises:
    assert_equal(
        _message_of_json_merge(
            _one("id", ArrowType.INT64), _one("id", ArrowType.STRING)
        ),
        "JSON_FILES_SCHEMA_MISMATCH: column 'id' is "
        + String(ArrowType.STRING)
        + " in 'f2.jsonl' and "
        + String(ArrowType.INT64)
        + " in the files before it, from 'f1.jsonl'",
    )


def _struct(name: String, var fields: List[String], var types: List[ArrowType]) -> Schema:
    var f = Field(name, ArrowType.STRUCT, True)
    for i in range(len(fields)):
        f.add_child(fields[i], types[i], True)
    var sb = SchemaBuilder()
    sb.add_field(f)
    return sb.build()


def test_json_merge_unions_struct_fields() raises:
    var a = _struct(
        "u",
        [String("name"), String("age")],
        [ArrowType.STRING, ArrowType.INT64],
    )
    var b = _struct(
        "u",
        [String("email"), String("age")],
        [ArrowType.STRING, ArrowType.FLOAT64],
    )
    var m = merge_json_schema(a, "f1", b, "f2")
    assert_equal(m.num_columns(), 1)
    var u = m.field_at_unchecked(0)
    assert_true(u.arrow_type == ArrowType.STRUCT, "the key stays a struct")
    assert_equal(u.num_children(), 3)
    assert_equal(u.child_name(0), String("name"))
    assert_true(u.child_arrow_type(0) == ArrowType.STRING, "name")
    assert_equal(u.child_name(1), String("age"))
    assert_true(u.child_arrow_type(1) == ArrowType.FLOAT64, "int then double")
    assert_equal(u.child_name(2), String("email"))
    assert_true(u.child_arrow_type(2) == ArrowType.STRING, "a new field")
    var null_first = merge_json_schema(
        _struct("u", [String("a")], [ArrowType.NULL]),
        "f1",
        _struct("u", [String("a")], [ArrowType.INT64]),
        "f2",
    )
    assert_true(
        null_first.field_at_unchecked(0).child_arrow_type(0) == ArrowType.INT64,
        "null then int",
    )
    var null_last = merge_json_schema(
        _struct("u", [String("a")], [ArrowType.BOOL]),
        "f1",
        _struct("u", [String("a")], [ArrowType.NULL]),
        "f2",
    )
    assert_true(
        null_last.field_at_unchecked(0).child_arrow_type(0) == ArrowType.BOOL,
        "bool then null",
    )


def test_json_merge_refuses_a_struct_field_of_two_types() raises:
    assert_equal(
        _message_of_json_merge(
            _struct("u", [String("age")], [ArrowType.INT64]),
            _struct("u", [String("age")], [ArrowType.STRING]),
        ),
        "JSON_FILES_SCHEMA_MISMATCH: column 'u.age' is "
        + String(ArrowType.STRING)
        + " in 'f2.jsonl' and "
        + String(ArrowType.INT64)
        + " in the files before it, from 'f1.jsonl'",
    )


# =============================================================================
# merge_json_schema arms no test above reaches
# =============================================================================


def test_json_merge_keeps_a_key_only_the_first_file_has() raises:
    var m = merge_json_schema(
        _two("a", ArrowType.INT64, "b", ArrowType.STRING),
        "f1",
        _one("b", ArrowType.STRING),
        "f2",
    )
    assert_equal(m.num_columns(), 2)
    assert_equal(m.field_name(0), String("a"))
    assert_true(m.field_arrow_type(0) == ArrowType.INT64, "a stays")
    assert_equal(m.field_name(1), String("b"))
    assert_true(m.field_arrow_type(1) == ArrowType.STRING, "b stays")


def test_json_merge_keeps_a_key_of_equal_types() raises:
    var m = merge_json_schema(
        _one("a", ArrowType.BOOL), "f1", _one("a", ArrowType.BOOL), "f2"
    )
    assert_equal(m.num_columns(), 1)
    assert_true(m.field_arrow_type(0) == ArrowType.BOOL, "equal stays")


def test_json_merge_struct_against_null_takes_the_struct() raises:
    var s = _struct("u", [String("a")], [ArrowType.INT64])
    var struct_first = merge_json_schema(
        s.copy(), "f1", _one("u", ArrowType.NULL), "f2"
    )
    assert_true(
        struct_first.field_arrow_type(0) == ArrowType.STRUCT, "struct then null"
    )
    assert_equal(struct_first.field_at_unchecked(0).num_children(), 1)
    var null_first = merge_json_schema(
        _one("u", ArrowType.NULL), "f1", s.copy(), "f2"
    )
    assert_true(
        null_first.field_arrow_type(0) == ArrowType.STRUCT, "null then struct"
    )
    assert_equal(null_first.field_at_unchecked(0).num_children(), 1)


def test_json_merge_struct_fields_of_equal_types_and_double_then_int() raises:
    var same = merge_json_schema(
        _struct("u", [String("a"), String("b")], [ArrowType.BOOL, ArrowType.FLOAT64]),
        "f1",
        _struct("u", [String("a"), String("b")], [ArrowType.BOOL, ArrowType.INT64]),
        "f2",
    )
    var u = same.field_at_unchecked(0)
    assert_equal(u.num_children(), 2)
    assert_true(u.child_arrow_type(0) == ArrowType.BOOL, "equal field stays")
    assert_true(u.child_arrow_type(1) == ArrowType.FLOAT64, "double then int")


def test_json_merge_keeps_a_struct_field_only_the_first_file_has() raises:
    var m = merge_json_schema(
        _struct("u", [String("a"), String("b")], [ArrowType.INT64, ArrowType.STRING]),
        "f1",
        _struct("u", [String("b")], [ArrowType.STRING]),
        "f2",
    )
    var u = m.field_at_unchecked(0)
    assert_equal(u.num_children(), 2)
    assert_equal(u.child_name(0), String("a"))
    assert_true(u.child_arrow_type(0) == ArrowType.INT64, "a kept")
    assert_equal(u.child_name(1), String("b"))
    assert_true(u.child_arrow_type(1) == ArrowType.STRING, "b kept")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

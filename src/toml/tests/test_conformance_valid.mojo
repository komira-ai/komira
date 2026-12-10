# =============================================================================
# toml/tests/test_conformance_valid.mojo — the valid conformance vectors.
# =============================================================================
#
# Each vector is a pair under tests/vectors/valid/: `<name>.toml`, a document,
# and `<name>.json`, what it holds in the tagged form of the toml-test suite:
# a scalar is `{"type": ..., "value": ...}` with the value as text (`string`,
# `integer`, `float`, `bool`, `datetime`, `datetime-local`, `date-local`,
# `time-local`), an array is a JSON array and a table a JSON object. The
# documents were written for this package from the TOML 1.0.0 specification,
# one or more per section of it; each `.json` is what Python's `tomllib`
# (TOML 1.0.0) reads from the document, so the expected values come from an
# independent reader, not from this one.
#
# The test holds that every vector parses, and that the parsed tree has
# exactly the expected keys, elements, kinds and values: strings byte for
# byte, integers exactly, floats bit for bit (the sign of zero included; a
# NaN as a NaN), dates and times by their RFC 3339 text. It also holds that
# the directory holds exactly the vectors listed here, so a vector added
# without its name is not skipped. Every failure is collected, and the test
# reports all of them at once.
# =============================================================================

from std.math import inf, isnan
from std.memory import bitcast
from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true

from json import JSON_ARRAY, JSON_OBJECT, JSON_STRING, JsonValue, parse_int64_text, parse_json_bytes
from toml import TomlKind, TomlValue, parse_toml


comptime _DIR = "src/toml/tests/vectors/valid/"


def _names() -> List[String]:
    var n = List[String]()
    n.append("array")
    n.append("array-of-tables")
    n.append("array-of-tables-inline-elements")
    n.append("array-of-tables-nested")
    n.append("array-of-tables-subtable-each-element")
    n.append("boolean")
    n.append("comment")
    n.append("date-local")
    n.append("datetime-local")
    n.append("datetime-offset")
    n.append("document-empty")
    n.append("document-no-final-newline")
    n.append("document-only-comments-and-blank-lines")
    n.append("float-forms")
    n.append("float-rounding")
    n.append("float-special")
    n.append("inline-table")
    n.append("integer-decimal")
    n.append("integer-prefixed")
    n.append("key-bare")
    n.append("key-dotted")
    n.append("key-dotted-builds-tables")
    n.append("key-quoted")
    n.append("key-whitespace-around-equals")
    n.append("newline-crlf")
    n.append("spec-example")
    n.append("string-basic-escapes")
    n.append("string-basic-raw-non-ascii")
    n.append("string-basic-unicode-edges")
    n.append("string-literal")
    n.append("string-multiline-basic")
    n.append("string-multiline-basic-escapes")
    n.append("string-multiline-basic-line-ending-backslash")
    n.append("string-multiline-basic-quotes")
    n.append("string-multiline-literal")
    n.append("table")
    n.append("table-header-after-header-of-parent")
    n.append("table-implicit-super-table")
    n.append("table-implicit-then-dotted")
    n.append("table-out-of-order")
    n.append("table-subtable-of-dotted")
    n.append("time-local")
    return n^


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _is_tagged(want: JsonValue) -> Bool:
    """A tagged scalar: an object of exactly `type` and `value`, both text.
    (A TOML table with those keys has objects as its members' values.)"""
    if want.kind != JSON_OBJECT or len(want.obj_keys) != 2:
        return False
    for i in range(2):
        if want.children[i].kind != JSON_STRING:
            return False
    return want.has("type") and want.has("value")


def _check(path: String, got: TomlValue, want: JsonValue) raises:
    if _is_tagged(want):
        _check_scalar(path, got, want.get("type").text, want.get("value").text)
        return
    if want.kind == JSON_OBJECT:
        assert_true(
            got.kind() == TomlKind.TABLE,
            String(path, ": a table was expected, found ", got.kind()),
        )
        assert_equal(len(got.keys()), len(want.obj_keys), path + ": key count")
        for i in range(len(want.obj_keys)):
            var key = want.obj_keys[i]
            assert_true(got.has(key), String(path, ": no key ", key))
            _check(path + "." + key, got.get(key), want.children[i])
        return
    assert_true(want.kind == JSON_ARRAY, path + ": bad expected value")
    assert_true(
        got.kind() == TomlKind.ARRAY,
        String(path, ": an array was expected, found ", got.kind()),
    )
    assert_equal(len(got), len(want.children), path + ": element count")
    for i in range(len(want.children)):
        _check(String(path, "[", i, "]"), got.at(i), want.children[i])


def _check_scalar(path: String, got: TomlValue, kind: String, text: String) raises:
    var where = String(path, " (", kind, " ", text, ")")
    if kind == "string":
        assert_equal(got.as_string(), text, where)
    elif kind == "integer":
        assert_equal(got.as_int(), parse_int64_text(text), where)
    elif kind == "bool":
        assert_equal(got.as_bool(), text == "true", where)
    elif kind == "float":
        var f = got.as_float()
        if text == "nan":
            assert_true(isnan(f), where)
        elif text == "inf":
            assert_true(f == inf[DType.float64](), where)
        elif text == "-inf":
            assert_true(f == -inf[DType.float64](), where)
        else:
            var want = atof(text)
            assert_equal(
                bitcast[DType.uint64](f),
                bitcast[DType.uint64](want),
                String(where, ": got ", f),
            )
    else:
        var expected: TomlKind
        if kind == "datetime":
            expected = TomlKind.OFFSET_DATETIME
        elif kind == "datetime-local":
            expected = TomlKind.LOCAL_DATETIME
        elif kind == "date-local":
            expected = TomlKind.LOCAL_DATE
        else:
            assert_equal(kind, "time-local", where)
            expected = TomlKind.LOCAL_TIME
        assert_true(
            got.kind() == expected, String(where, ": found ", got.kind())
        )
        assert_equal(String(got.as_datetime()), text, where)


def _check_vector(name: String) raises:
    var doc = parse_toml(Span(_read(String(_DIR, name, ".toml"))))
    var want = parse_json_bytes(_read(String(_DIR, name, ".json")))
    _check(name, doc, want)


def test_every_valid_vector_reads_as_expected() raises:
    var names = _names()
    var failures = List[String]()
    for i in range(len(names)):
        var name = names[i]
        try:
            _check_vector(name)
        except e:
            failures.append(String(name, ": ", e))
    var report = String()
    for i in range(len(failures)):
        report += String("\n  ", failures[i])
    assert_equal(len(failures), 0, String("vectors that failed:", report))


def test_the_vector_directory_holds_exactly_the_listed_vectors() raises:
    var names = _names()
    var files = listdir(String(_DIR))
    assert_equal(len(files), 2 * len(names), "two files per vector")
    for i in range(len(names)):
        var toml_found = False
        var json_found = False
        for j in range(len(files)):
            if files[j] == names[i] + ".toml":
                toml_found = True
            if files[j] == names[i] + ".json":
                json_found = True
        assert_true(toml_found and json_found, names[i] + " is not complete")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

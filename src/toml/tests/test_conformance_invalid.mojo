# =============================================================================
# toml/tests/test_conformance_invalid.mojo — the invalid conformance vectors.
# =============================================================================
#
# Each vector under tests/vectors/invalid/ is a document TOML 1.0.0 refuses,
# with one fault. They were written for this package from the specification,
# a vector for each rule it states, and each was checked against Python's
# `tomllib`, which refuses every one but the integers past 64 bits
# (Python's integers have no size; the specification requires an error for
# an integer that cannot be kept losslessly).
#
# `_cases` lists each vector with the refusal it must raise and the line and
# column (in characters, from 1) of the byte the refusal names: the first
# character of the key defined twice, the backslash of a bad escape, the
# opening quote of an unterminated string, the first character of a bad
# number or date, the character the grammar does not allow, the first byte
# that is not UTF-8. The test holds that each vector is refused with exactly
# that refusal, line and column, and that the directory holds exactly the
# vectors listed. Every mismatch is collected and reported at once.
# =============================================================================

from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true

from toml import TomlRefusal, parse_toml


comptime _DIR = "src/toml/tests/vectors/invalid/"


@fieldwise_init
struct _Case(Copyable, Movable):
    var name: String
    var refusal: TomlRefusal
    var line: Int
    var column: Int


def _cases() -> List[_Case]:
    var c = List[_Case]()
    c.append(_Case("array-double-comma", TomlRefusal.SYNTAX, 1, 8))
    c.append(_Case("array-leading-comma", TomlRefusal.SYNTAX, 1, 6))
    c.append(_Case("array-missing-comma", TomlRefusal.SYNTAX, 1, 8))
    c.append(_Case("array-of-tables-redefined-as-table", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("array-then-text", TomlRefusal.SYNTAX, 1, 9))
    c.append(_Case("array-unterminated", TomlRefusal.SYNTAX, 1, 10))
    c.append(_Case("bad-escape", TomlRefusal.BAD_ESCAPE, 2, 10))
    c.append(_Case("bad-escape-backslash-newline-in-basic", TomlRefusal.BAD_ESCAPE, 1, 8))
    c.append(_Case("bad-escape-backslash-then-text", TomlRefusal.BAD_ESCAPE, 1, 10))
    c.append(_Case("bad-escape-e", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bad-escape-hex-byte", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bad-escape-in-key", TomlRefusal.BAD_ESCAPE, 1, 3))
    c.append(_Case("bad-escape-in-multiline", TomlRefusal.BAD_ESCAPE, 3, 6))
    c.append(_Case("bad-escape-unicode-not-hex", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bad-escape-unicode-short", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bad-escape-unicode-surrogate", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bad-escape-unicode-too-large", TomlRefusal.BAD_ESCAPE, 1, 6))
    c.append(_Case("bool-capital", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("bool-suffix", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("control-bare-cr", TomlRefusal.CONTROL_CHARACTER, 1, 6))
    c.append(_Case("control-bare-cr-in-multiline", TomlRefusal.CONTROL_CHARACTER, 1, 9))
    c.append(_Case("control-del-in-literal", TomlRefusal.CONTROL_CHARACTER, 1, 7))
    c.append(_Case("control-in-comment", TomlRefusal.CONTROL_CHARACTER, 1, 4))
    c.append(_Case("control-in-multiline", TomlRefusal.CONTROL_CHARACTER, 1, 8))
    c.append(_Case("control-in-string", TomlRefusal.CONTROL_CHARACTER, 1, 7))
    c.append(_Case("datetime-april-31", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-bad-separator", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-day-zero", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-feb-29-2100", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-feb-29-not-leap", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-fraction-empty", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-hour-24", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-minute-60", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-month-13", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-no-seconds", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-offset-hour-24", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-offset-no-colon", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-offset-on-local-time", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-one-digit-hour", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-second-60", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("datetime-short-year", TomlRefusal.BAD_DATETIME, 1, 5))
    c.append(_Case("dotted-into-array-of-tables", TomlRefusal.DUPLICATE_KEY, 3, 1))
    c.append(_Case("dotted-into-explicit-table", TomlRefusal.DUPLICATE_KEY, 5, 3))
    c.append(_Case("duplicate-key", TomlRefusal.DUPLICATE_KEY, 3, 1))
    c.append(_Case("duplicate-key-dotted", TomlRefusal.DUPLICATE_KEY, 2, 1))
    c.append(_Case("duplicate-key-dotted-over-value", TomlRefusal.DUPLICATE_KEY, 2, 1))
    c.append(_Case("duplicate-key-in-table", TomlRefusal.DUPLICATE_KEY, 4, 3))
    c.append(_Case("duplicate-key-quoted-and-bare", TomlRefusal.DUPLICATE_KEY, 2, 1))
    c.append(_Case("duplicate-table", TomlRefusal.DUPLICATE_KEY, 4, 2))
    c.append(_Case("duplicate-table-in-array-element", TomlRefusal.DUPLICATE_KEY, 4, 2))
    c.append(_Case("duplicate-table-quoted", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("float-dot-before-exponent", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("float-empty-exponent", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("float-inf-capital", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("float-leading-dot", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("float-leading-zero", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("float-nan-suffix", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("float-trailing-dot", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("float-two-exponents", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("float-underscore-at-dot", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("header-double-bracket-split", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("header-double-bracket-unterminated", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("header-empty", TomlRefusal.SYNTAX, 1, 2))
    c.append(_Case("header-text-after", TomlRefusal.SYNTAX, 1, 5))
    c.append(_Case("header-unterminated", TomlRefusal.SYNTAX, 1, 3))
    c.append(_Case("inline-table-dotted-through-value", TomlRefusal.DUPLICATE_KEY, 1, 13))
    c.append(_Case("inline-table-duplicate-key", TomlRefusal.DUPLICATE_KEY, 1, 13))
    c.append(_Case("inline-table-extended-by-dotted", TomlRefusal.DUPLICATE_KEY, 2, 1))
    c.append(_Case("inline-table-extended-by-header", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("inline-table-missing-value", TomlRefusal.SYNTAX, 1, 10))
    c.append(_Case("inline-table-nested-extended", TomlRefusal.DUPLICATE_KEY, 1, 19))
    c.append(_Case("inline-table-newline", TomlRefusal.SYNTAX, 1, 12))
    c.append(_Case("inline-table-no-comma", TomlRefusal.SYNTAX, 1, 12))
    c.append(_Case("inline-table-redefined-by-header", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("inline-table-trailing-comma", TomlRefusal.SYNTAX, 1, 12))
    c.append(_Case("integer-bin-bad-digit", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-double-underscore", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-hex-empty", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-hex-overflow", TomlRefusal.INTEGER_OVERFLOW, 1, 5))
    c.append(_Case("integer-hex-signed", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-hex-underscore-after-prefix", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-hex-upper-prefix", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-leading-zero", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-leading-zero-signed", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-oct-bad-digit", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-overflow", TomlRefusal.INTEGER_OVERFLOW, 1, 5))
    c.append(_Case("integer-trailing-underscore", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("integer-underflow", TomlRefusal.INTEGER_OVERFLOW, 1, 5))
    c.append(_Case("integer-underscore-after-sign", TomlRefusal.BAD_NUMBER, 1, 5))
    c.append(_Case("key-bare-bad-character", TomlRefusal.SYNTAX, 1, 2))
    c.append(_Case("key-dotted-empty-part", TomlRefusal.SYNTAX, 1, 3))
    c.append(_Case("key-empty-bare", TomlRefusal.SYNTAX, 1, 1))
    c.append(_Case("key-missing-value", TomlRefusal.SYNTAX, 1, 4))
    c.append(_Case("key-multiline-string", TomlRefusal.SYNTAX, 1, 1))
    c.append(_Case("key-newline-before-equals", TomlRefusal.SYNTAX, 1, 2))
    c.append(_Case("key-no-equals", TomlRefusal.SYNTAX, 1, 3))
    c.append(_Case("key-trailing-dot", TomlRefusal.SYNTAX, 1, 4))
    c.append(_Case("key-two-pairs-on-a-line", TomlRefusal.SYNTAX, 1, 7))
    c.append(_Case("literal-unterminated", TomlRefusal.UNTERMINATED_STRING, 1, 5))
    c.append(_Case("multiline-literal-unterminated", TomlRefusal.UNTERMINATED_STRING, 1, 5))
    c.append(_Case("multiline-six-quotes", TomlRefusal.SYNTAX, 1, 14))
    c.append(_Case("multiline-unterminated", TomlRefusal.UNTERMINATED_STRING, 1, 5))
    c.append(_Case("not-utf8", TomlRefusal.NOT_UTF8, 1, 6))
    c.append(_Case("not-utf8-later-line", TomlRefusal.NOT_UTF8, 2, 6))
    c.append(_Case("not-utf8-overlong", TomlRefusal.NOT_UTF8, 1, 6))
    c.append(_Case("not-utf8-surrogate", TomlRefusal.NOT_UTF8, 1, 6))
    c.append(_Case("not-utf8-truncated", TomlRefusal.NOT_UTF8, 1, 3))
    c.append(_Case("static-array-appended", TomlRefusal.DUPLICATE_KEY, 2, 3))
    c.append(_Case("static-array-element-extended", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("string-newline", TomlRefusal.UNTERMINATED_STRING, 1, 5))
    c.append(_Case("string-unterminated", TomlRefusal.UNTERMINATED_STRING, 1, 5))
    c.append(_Case("table-over-value", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("table-redefined-as-array-of-tables", TomlRefusal.DUPLICATE_KEY, 2, 3))
    c.append(_Case("table-redefines-dotted", TomlRefusal.DUPLICATE_KEY, 5, 2))
    c.append(_Case("table-redefines-dotted-nested", TomlRefusal.DUPLICATE_KEY, 5, 2))
    c.append(_Case("table-redefines-root-dotted", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("table-under-value", TomlRefusal.DUPLICATE_KEY, 2, 2))
    c.append(_Case("value-redefined-as-array-of-tables", TomlRefusal.DUPLICATE_KEY, 2, 3))
    c.append(_Case("value-unknown-word", TomlRefusal.SYNTAX, 1, 5))
    return c^


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def test_every_invalid_vector_is_refused_where_expected() raises:
    var cases = _cases()
    var failures = List[String]()
    for i in range(len(cases)):
        ref row = cases[i]
        var want = String(row.refusal, " at ", row.line, ":", row.column)
        var bytes = List[UInt8]()
        try:
            bytes = _read(String(_DIR, row.name, ".toml"))
        except e:
            failures.append(String(row.name, ": not staged: ", e))
            continue
        try:
            _ = parse_toml(Span(bytes))
            failures.append(String(row.name, ": accepted; ", want, " expected"))
        except e:
            var got = String(e.refusal, " at ", e.line, ":", e.column)
            if got != want:
                failures.append(
                    String(row.name, ": ", got, " (", e, "); ", want, " expected")
                )
    var report = String()
    for i in range(len(failures)):
        report += String("\n  ", failures[i])
    assert_equal(len(failures), 0, String("vectors that failed:", report))


def test_the_vector_directory_holds_exactly_the_listed_vectors() raises:
    var cases = _cases()
    var files = listdir(String(_DIR))
    assert_equal(len(files), len(cases), "one file per vector")
    for i in range(len(cases)):
        var found = False
        for j in range(len(files)):
            if files[j] == cases[i].name + ".toml":
                found = True
        assert_true(found, cases[i].name + " is not staged")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# A cell of a COPY's CSV file is quoted and escaped as DuckDB does
# =============================================================================
#
# Covers: `csv_write_dialect.csv_field` writes a cell as DuckDB's COPY does,
# in a dialect `arrow.csv_write_dialect.make_csv_write_dialect` builds (the
# dialect's own checks are tested beside it, in
# arrow/tests/test_csv_write_dialect.mojo). Every expected text is what
# DuckDB's COPY ... TO wrote for the same options.
#
# What the test proves:
#   * test_fields_quoted_as_duckdb_does: the default dialect quotes the empty
#     string and a cell holding `,`, `"`, `\n` or `\r` and doubles `"`;
#     DELIMITER ';' quotes `x;y` and not `x,y`; NULL 'NA' quotes `NA` and
#     not the empty string; QUOTE '|' (escape `"`) quotes `a|b` as `|a"|b|`
#     and leaves `q"r`; ESCAPE '\' escapes `"` and `\` inside quotes and
#     does not quote `a\b` for its `\`; QUOTE "'" ESCAPE '\' writes
#     `'it\'s\\x'`; an empty QUOTE never quotes; an empty ESCAPE leaves the
#     quote inside a quoted cell as it is. Catches the quote rule of one
#     dialect applied to another, an escape that triggers quoting, and the
#     escape character itself left unescaped.

from std.testing import TestSuite, assert_equal

from csv.csv_write_dialect import (
    CsvWriteDialect,
    csv_field,
    make_csv_write_dialect,
)


def _s(v: String) -> Optional[String]:
    return Optional[String](v)


def _d(
    delimiter: Optional[String] = Optional[String](),
    quote: Optional[String] = Optional[String](),
    escape: Optional[String] = Optional[String](),
    null_text: Optional[String] = Optional[String](),
) raises -> CsvWriteDialect:
    return make_csv_write_dialect(
        delimiter, quote, escape, null_text, True, Optional[String](),
        Optional[String](),
    )


def _field(text: String, d: CsvWriteDialect) -> String:
    return String(unsafe_from_utf8=Span(csv_field(text, d)))


def test_fields_quoted_as_duckdb_does() raises:
    var d = CsvWriteDialect()
    assert_equal(_field("plain", d), "plain")
    assert_equal(_field("", d), '""')
    assert_equal(_field("x,y", d), '"x,y"')
    assert_equal(_field('say "hi"', d), '"say ""hi"""')
    assert_equal(_field("l1\nl2", d), '"l1\nl2"')
    assert_equal(_field("a\rb", d), '"a\rb"')
    assert_equal(_field("x;y", d), "x;y")
    var semi = _d(_s(";"))
    assert_equal(_field("x;y", semi), '"x;y"')
    assert_equal(_field("x,y", semi), "x,y")
    assert_equal(_field("1.5", _d(_s("."))), '"1.5"')
    var na = _d(null_text=_s("NA"))
    assert_equal(_field("NA", na), '"NA"')
    assert_equal(_field("NAB", na), "NAB")
    assert_equal(_field("", na), "")
    var pipe = _d(quote=_s("|"))
    assert_equal(_field("a|b", pipe), '|a"|b|')
    assert_equal(_field('q"r', pipe), 'q"r')
    assert_equal(_field("c,d", pipe), "|c,d|")
    var bs = _d(escape=_s("\\"))
    assert_equal(_field('q"t', bs), '"q\\"t"')
    assert_equal(_field("a\\b", bs), "a\\b")
    assert_equal(_field('a"\\b', bs), '"a\\"\\\\b"')
    var sq = _d(quote=_s("'"), escape=_s("\\"))
    assert_equal(_field("it's\\x", sq), "'it\\'s\\\\x'")
    assert_equal(_field('q"t', sq), 'q"t')
    var noquote = _d(quote=_s(""))
    assert_equal(_field("a,b", noquote), "a,b")
    assert_equal(_field("", noquote), "")
    var noescape = _d(escape=_s(""))
    assert_equal(_field('q"', noescape), '"q""')
    assert_equal(_field("a,b", noescape), '"a,b"')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

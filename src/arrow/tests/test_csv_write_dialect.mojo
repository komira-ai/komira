# =============================================================================
# The CSV options of a COPY are checked as DuckDB checks them
# =============================================================================
#
# Covers: `arrow.csv_write_dialect.make_csv_write_dialect` builds the dialect
# of a COPY's DELIMITER, QUOTE, ESCAPE, NULL, HEADER, DATEFORMAT and
# TIMESTAMPFORMAT and refuses what DuckDB refuses, with DuckDB's reason and in
# DuckDB's order; `check_csv_write_dialect` runs the same cross checks on a
# dialect built field by field (as the plan wire's decoder does);
# `is_default` and `options` say which options a dialect sets. Every expected
# reason is the one DuckDB's COPY ... TO gave for the same options.
#
# What each test proves:
#   * test_the_defaults: no option given is `,`, `"`, `"`, NULL as nothing,
#     a header and no formats, the same as `CsvWriteDialect()`.
#   * test_the_values_given: each value lands in its field; `\t` is a tab, as
#     DuckDB reads it; an empty QUOTE or ESCAPE is none; the formats are kept
#     as written.
#   * test_refused_values: a delimiter of more than 4 bytes, a QUOTE or
#     ESCAPE of more than one byte (also `\t`, which DuckDB reads as two
#     bytes there); QUOTE or ESCAPE equal to the delimiter (QUOTE first); a
#     NULL holding the delimiter, the quote or the escape (in that order, the
#     default escape `"` included), each by exact message; an empty
#     delimiter, one of 2 to 4 bytes (`ab`, `\t\t`, a two-byte `é`) refused
#     by name. Catches a value DuckDB refuses written anyway and a check made
#     in another order than DuckDB's.
#   * test_the_default_dialect_and_its_options: only `CsvWriteDialect()` is
#     the default, and each option set on its own makes a dialect that is not;
#     `options` spells each option as a COPY does, in one fixed order, with a
#     tab delimiter as the tab and a quote inside a value doubled. Catches an
#     option left out of `is_default` (a write target that drops it on the
#     wire) and an option a diagnostic does not name.
#   * test_a_built_dialect_is_checked_as_a_copy_is: a dialect assembled field
#     by field is refused, by exact message, for a quote or an escape equal to
#     the delimiter and a NULL holding the delimiter, the quote or the escape;
#     with no quote and no escape only the delimiter is checked. Catches a
#     decoded dialect that skips DuckDB's checks.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.csv_write_dialect import (
    CSV_DIALECT_INVALID,
    CSV_DIALECT_UNSUPPORTED,
    CsvWriteDialect,
    check_csv_write_dialect,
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


def _refused(
    delimiter: Optional[String],
    quote: Optional[String],
    escape: Optional[String],
    null_text: Optional[String],
    want: String,
) raises:
    try:
        _ = _d(delimiter, quote, escape, null_text)
    except e:
        assert_equal(String(e), want)
        return
    assert_true(False, "not refused: " + want)


def _assert_defaults(x: CsvWriteDialect) raises:
    assert_equal(Int(x.delimiter), 0x2C)
    assert_equal(Int(x.quote.value()), 0x22)
    assert_equal(Int(x.escape.value()), 0x22)
    assert_equal(x.null_text, "")
    assert_true(x.header)
    assert_false(Bool(x.date_format))
    assert_false(Bool(x.timestamp_format))


def test_the_defaults() raises:
    _assert_defaults(_d())
    _assert_defaults(CsvWriteDialect())


def test_the_values_given() raises:
    var d = make_csv_write_dialect(
        Optional[String](";"), Optional[String]("'"), Optional[String]("\\"),
        Optional[String]("NA"), False, Optional[String]("%d/%m/%Y"),
        Optional[String]("%c"),
    )
    assert_equal(Int(d.delimiter), 0x3B)
    assert_equal(Int(d.quote.value()), 0x27)
    assert_equal(Int(d.escape.value()), 0x5C)
    assert_equal(d.null_text, "NA")
    assert_false(d.header)
    assert_equal(d.date_format.value(), "%d/%m/%Y")
    assert_equal(d.timestamp_format.value(), "%c")
    assert_equal(Int(_d(Optional[String]("\\t")).delimiter), 0x09)
    assert_equal(Int(_d(Optional[String]("\t")).delimiter), 0x09)
    assert_false(Bool(_d(quote=Optional[String]("")).quote))
    assert_false(Bool(_d(escape=Optional[String]("")).escape))
    assert_equal(_d(null_text=Optional[String]("")).null_text, "")


def test_refused_values() raises:
    var inv = String(CSV_DIALECT_INVALID) + ": COPY ... ("
    var uns = String(CSV_DIALECT_UNSUPPORTED) + ": COPY ... ("
    _refused(_s("abcde"), Optional[String](), Optional[String](), Optional[String](), inv + "DELIMITER 'abcde'): the delimiter option cannot exceed a size of 4 bytes, as DuckDB refuses it")
    _refused(_s("abcde"), _s("xy"), Optional[String](), Optional[String](), inv + "DELIMITER 'abcde'): the delimiter option cannot exceed a size of 4 bytes, as DuckDB refuses it")
    _refused(Optional[String](), _s("xy"), Optional[String](), Optional[String](), inv + "QUOTE 'xy'): the quote option cannot exceed a size of 1 byte, as DuckDB refuses it")
    _refused(Optional[String](), _s("\\t"), Optional[String](), Optional[String](), inv + "QUOTE '\\t'): the quote option cannot exceed a size of 1 byte, as DuckDB refuses it")
    _refused(Optional[String](), _s("é"), Optional[String](), Optional[String](), inv + "QUOTE 'é'): the quote option cannot exceed a size of 1 byte, as DuckDB refuses it")
    _refused(Optional[String](), Optional[String](), _s("ab"), Optional[String](), inv + "ESCAPE 'ab'): the escape option cannot exceed a size of 1 byte, as DuckDB refuses it")
    _refused(_s('"'), Optional[String](), Optional[String](), Optional[String](), inv + "DELIMITER '\"'): QUOTE must not appear in the DELIMITER specification and vice versa")
    _refused(_s(";"), _s(";"), _s(";"), Optional[String](), inv + "DELIMITER ';'): QUOTE must not appear in the DELIMITER specification and vice versa")
    _refused(_s(";"), Optional[String](), _s(";"), Optional[String](), inv + "DELIMITER ';'): ESCAPE must not appear in the DELIMITER specification and vice versa")
    _refused(_s('"'), _s("|"), Optional[String](), Optional[String](), inv + "DELIMITER '\"'): ESCAPE must not appear in the DELIMITER specification and vice versa")
    _refused(Optional[String](), Optional[String](), Optional[String](), _s("a,b"), inv + "NULL 'a,b'): DELIMITER must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), Optional[String](), Optional[String](), _s(","), inv + "NULL ','): DELIMITER must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), _s("x"), Optional[String](), _s("xy"), inv + "NULL 'xy'): QUOTE must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), Optional[String](), Optional[String](), _s('"'), inv + "NULL '\"'): QUOTE must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), _s("|"), Optional[String](), _s('a"b'), inv + "NULL 'a\"b'): ESCAPE must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), Optional[String](), _s("N"), _s("NA"), inv + "NULL 'NA'): ESCAPE must not appear in the NULL specification and vice versa")
    _refused(Optional[String](), Optional[String](), Optional[String](), _s("it's,"), inv + "NULL 'it''s,'): DELIMITER must not appear in the NULL specification and vice versa")
    _refused(_s(""), Optional[String](), Optional[String](), Optional[String](), uns + "DELIMITER ''): an empty delimiter; DuckDB writes the cells with nothing between them")
    _refused(_s("ab"), Optional[String](), Optional[String](), Optional[String](), uns + "DELIMITER 'ab'): a delimiter of 2 bytes; DuckDB writes only its first byte between the cells, so the delimiter is one byte")
    _refused(_s("\\t\\t"), Optional[String](), Optional[String](), Optional[String](), uns + "DELIMITER '\\t\\t'): a delimiter of 2 bytes; DuckDB writes only its first byte between the cells, so the delimiter is one byte")
    _refused(_s("é"), Optional[String](), Optional[String](), Optional[String](), uns + "DELIMITER 'é'): a delimiter of 2 bytes; DuckDB writes only its first byte between the cells, so the delimiter is one byte")
    _refused(_s("abcd"), Optional[String](), Optional[String](), Optional[String](), uns + "DELIMITER 'abcd'): a delimiter of 4 bytes; DuckDB writes only its first byte between the cells, so the delimiter is one byte")
    # An empty QUOTE, ESCAPE or NULL is checked against nothing.
    _ = _d(_s('"'), _s(""), _s(""), Optional[String]())
    _ = _d(_s(";"), _s(""), _s(""), _s("x"))


def test_the_default_dialect_and_its_options() raises:
    assert_true(CsvWriteDialect().is_default())
    assert_true(_d().is_default())
    assert_equal(CsvWriteDialect().options(), "")
    assert_false(_d(_s(";")).is_default())
    assert_false(_d(quote=_s("'")).is_default())
    assert_false(_d(quote=_s("")).is_default())
    assert_false(_d(escape=_s("\\")).is_default())
    assert_false(_d(escape=_s("")).is_default())
    assert_false(_d(null_text=_s("NA")).is_default())
    var no_header = CsvWriteDialect()
    no_header.header = False
    assert_false(no_header.is_default())
    assert_equal(no_header.options(), "HEADER false")
    var dates = CsvWriteDialect()
    dates.date_format = Optional[String]("%d/%m/%Y")
    assert_false(dates.is_default())
    assert_equal(dates.options(), "DATEFORMAT '%d/%m/%Y'")
    var stamps = CsvWriteDialect()
    stamps.timestamp_format = Optional[String]("%H:%M")
    assert_false(stamps.is_default())
    assert_equal(stamps.options(), "TIMESTAMPFORMAT '%H:%M'")
    assert_equal(_d(_s("\\t")).options(), "DELIMITER '\t'")
    assert_equal(_d(quote=_s("")).options(), "QUOTE ''")
    assert_equal(_d(escape=_s("")).options(), "ESCAPE ''")
    var every = make_csv_write_dialect(
        _s("|"), _s("'"), _s("\\"), _s("N/A"), False, _s("%d"), _s("%H"),
    )
    assert_equal(
        every.options(),
        "DELIMITER '|', QUOTE '''', ESCAPE '\\', NULL 'N/A', HEADER false,"
        " DATEFORMAT '%d', TIMESTAMPFORMAT '%H'",
    )


def _checked(d: CsvWriteDialect, want: String) raises:
    try:
        check_csv_write_dialect(d)
    except e:
        assert_equal(String(e), want)
        return
    assert_true(False, "not refused: " + want)


def test_a_built_dialect_is_checked_as_a_copy_is() raises:
    var inv = String(CSV_DIALECT_INVALID) + ": COPY ... ("
    check_csv_write_dialect(CsvWriteDialect())
    var q = CsvWriteDialect()
    q.delimiter = 0x22
    _checked(q, inv + "DELIMITER '\"'): QUOTE must not appear in the DELIMITER specification and vice versa")
    var e = CsvWriteDialect()
    e.delimiter = 0x5C
    e.escape = Optional[UInt8](0x5C)
    _checked(e, inv + "DELIMITER '\\'): ESCAPE must not appear in the DELIMITER specification and vice versa")
    var n = CsvWriteDialect()
    n.null_text = String("a,b")
    _checked(n, inv + "NULL 'a,b'): DELIMITER must not appear in the NULL specification and vice versa")
    var nq = CsvWriteDialect()
    nq.null_text = String('"x"')
    _checked(nq, inv + "NULL '\"x\"'): QUOTE must not appear in the NULL specification and vice versa")
    var ne = CsvWriteDialect()
    ne.quote = Optional[UInt8](0x27)
    ne.escape = Optional[UInt8](0x5C)
    ne.null_text = String("a\\b")
    _checked(ne, inv + "NULL 'a\\b'): ESCAPE must not appear in the NULL specification and vice versa")
    # With no quote and no escape, a NULL text holding `"` and `\` is
    # checked against the delimiter only.
    var none = CsvWriteDialect()
    none.quote = Optional[UInt8]()
    none.escape = Optional[UInt8]()
    none.null_text = String('"\\')
    check_csv_write_dialect(none)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

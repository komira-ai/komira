# =============================================================================
# sql_parser: the INTERVAL literal
# =============================================================================
#
# What each test proves, and the defect it would catch:
#   1. Every interval spelling TPC-H uses (`'90' day`, `'3' month`,
#      `'1' year`, `'1' month`) parses to an SX_INTERVAL carrying the count
#      and the unit, as the right operand of an SXOP_ADD / SXOP_SUB whose left
#      operand is the DATE literal. (catches: the unit or count dropped; `-`
#      read as `+`)
#   2. Plural units, WEEK, signed counts, a bare integer count, and upper-case
#      keywords. (catches: `years` refused; the sign of `'-5'` lost)
#   3. `interval` stays a column name when no count follows it.
#      (catches: the keyword reading taken unconditionally)
#   3b. HOUR, MINUTE and SECOND (singular, plural, signed, bare count) parse to
#      the sub-day unit codes. (catches: a sub-day unit still refused, or read
#      as another unit)
#   4. A count that is an expression or a column (`interval (x) day`,
#      `interval x day`) is refused by name, while a column called `interval`
#      followed by an alias, a keyword (`interval AS day`, `FROM day`) or a
#      non-unit word still parses as a column.
#      (catches: `interval x day` read as a column aliased `x`)
#   5. The refusals, each named: a unit inside the string, a non-integer
#      count, a count beyond 10^9, a missing unit, and the units outside the
#      accepted set. (catches: `'3 month'` silently read as 3 of nothing)
#   6. A double-quoted word is a name: `"interval"` starts no literal, a
#      quoted unit is no unit, and a quoted count is a column.
#      (catches: a quoted word read as a keyword)

from std.testing import TestSuite, assert_equal, assert_true

from sql.sql_ast import (
    SqlExpr, SqlStatement, SXIVL_DAY, SXIVL_HOUR, SXIVL_MINUTE, SXIVL_MONTH,
    SXIVL_SECOND, SXIVL_WEEK, SXIVL_YEAR,
    SXOP_ADD, SXOP_SUB, SX_BINARY, SX_CALL, SX_COLUMN, SX_DATE, SX_INTERVAL,
)
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize


def _e(expr: String) raises -> SqlExpr:
    var st = parse_sql(tokenize("SELECT " + expr + " FROM t"))
    return st.query.select_items[0].expr.copy()


def _err(expr: String) raises -> String:
    try:
        _ = parse_sql(tokenize("SELECT " + expr + " FROM t"))
    except e:
        return String(e)
    raise Error("parsed, expected a refusal: " + expr)


def _shift(expr: String, op: UInt8, date_text: String, count: Int, unit: UInt8) raises:
    """`expr` is `date '<date_text>' <+|-> interval ...` with these parts."""
    var e = _e(expr)
    assert_equal(Int(e.tag), Int(SX_BINARY), expr)
    assert_equal(Int(e.op), Int(op), expr)
    var l = e._binary.value().left[].copy()
    var r = e._binary.value().right[].copy()
    assert_equal(Int(l.tag), Int(SX_DATE), expr)
    assert_equal(l.text, date_text, expr)
    assert_equal(Int(r.tag), Int(SX_INTERVAL), expr)
    assert_equal(Int(r.int_val), count, expr)
    assert_equal(Int(r.op), Int(unit), expr)


def test_every_tpch_interval_form_parses() raises:
    _shift("date '1998-12-01' - interval '90' day", SXOP_SUB, "1998-12-01", 90, SXIVL_DAY)
    _shift("date '1993-07-01' + interval '3' month", SXOP_ADD, "1993-07-01", 3, SXIVL_MONTH)
    _shift("date '1994-01-01' + interval '1' year", SXOP_ADD, "1994-01-01", 1, SXIVL_YEAR)
    _shift("date '1995-09-01' + interval '1' month", SXOP_ADD, "1995-09-01", 1, SXIVL_MONTH)


def test_interval_spellings() raises:
    _shift("date '2000-01-01' + interval '2' years", SXOP_ADD, "2000-01-01", 2, SXIVL_YEAR)
    _shift("date '2000-01-01' + interval '2' months", SXOP_ADD, "2000-01-01", 2, SXIVL_MONTH)
    _shift("date '2000-01-01' + interval '2' days", SXOP_ADD, "2000-01-01", 2, SXIVL_DAY)
    _shift("date '2000-01-01' + interval '2' week", SXOP_ADD, "2000-01-01", 2, SXIVL_WEEK)
    _shift("date '2000-01-01' + interval '2' weeks", SXOP_ADD, "2000-01-01", 2, SXIVL_WEEK)
    _shift("date '2000-01-01' + interval '-5' day", SXOP_ADD, "2000-01-01", -5, SXIVL_DAY)
    _shift("date '2000-01-01' + interval '+5' day", SXOP_ADD, "2000-01-01", 5, SXIVL_DAY)
    _shift("date '2000-01-01' + interval 7 day", SXOP_ADD, "2000-01-01", 7, SXIVL_DAY)
    _shift("date '2000-01-01' + interval -3 day", SXOP_ADD, "2000-01-01", -3, SXIVL_DAY)
    _shift("date '2000-01-01' + interval +3 months", SXOP_ADD, "2000-01-01", 3, SXIVL_MONTH)
    _shift("date '2000-01-01' - interval -3 year", SXOP_SUB, "2000-01-01", -3, SXIVL_YEAR)
    _shift("DATE '2000-01-01' + INTERVAL '1' YEAR", SXOP_ADD, "2000-01-01", 1, SXIVL_YEAR)
    _shift("date '2000-01-01' + interval '1000000000' day", SXOP_ADD, "2000-01-01", 1000000000, SXIVL_DAY)


def test_interval_left_operand_and_chain() raises:
    var e = _e("interval '1' day + date '2000-01-01'")
    assert_equal(Int(e._binary.value().left[].tag), Int(SX_INTERVAL))
    assert_equal(Int(e._binary.value().right[].tag), Int(SX_DATE))
    # Left-associative: ((date + year) - day).
    var c = _e("date '2000-01-01' + interval '1' year - interval '1' day")
    assert_equal(Int(c.op), Int(SXOP_SUB))
    assert_equal(Int(c._binary.value().right[].tag), Int(SX_INTERVAL))
    assert_equal(Int(c._binary.value().left[].tag), Int(SX_BINARY))
    assert_equal(Int(c._binary.value().left[]._binary.value().right[].op), Int(SXIVL_YEAR))


def test_interval_is_still_a_column_name() raises:
    assert_equal(Int(_e("interval").tag), Int(SX_COLUMN))
    assert_equal(_e("interval").text, "interval")
    assert_equal(Int(_e("interval + 1").tag), Int(SX_BINARY))
    assert_equal(Int(_e("interval + 1")._binary.value().left[].tag), Int(SX_COLUMN))


def test_signed_bare_count_needs_a_unit_to_be_an_interval() raises:
    # Without a unit word after the integer, `interval - 3` is a column minus 3.
    var e = _e("interval - 3")
    assert_equal(Int(e.tag), Int(SX_BINARY))
    assert_equal(Int(e.op), Int(SXOP_SUB))
    assert_equal(Int(e._binary.value().left[].tag), Int(SX_COLUMN))
    var f = _e("interval -3 + 1")
    assert_equal(Int(f.op), Int(SXOP_ADD))
    assert_equal(Int(f._binary.value().left[].tag), Int(SX_BINARY))
    assert_equal(Int(f._binary.value().left[]._binary.value().left[].tag), Int(SX_COLUMN))


def _refuses(expr: String, needle: String) raises:
    var m = _err(expr)
    assert_true(needle in m, "`" + expr + "` raised: " + m)


def test_sub_day_units_parse() raises:
    var h = _e("interval '2' hour")
    assert_equal(Int(h.tag), Int(SX_INTERVAL))
    assert_equal(Int(h.int_val), 2)
    assert_equal(Int(h.op), Int(SXIVL_HOUR))
    var m = _e("interval -30 minutes")
    assert_equal(Int(m.int_val), -30)
    assert_equal(Int(m.op), Int(SXIVL_MINUTE))
    var s = _e("INTERVAL '45' SECOND")
    assert_equal(Int(s.int_val), 45)
    assert_equal(Int(s.op), Int(SXIVL_SECOND))
    assert_equal(Int(_e("interval 1 hours").op), Int(SXIVL_HOUR))
    assert_equal(Int(_e("interval 1 seconds").op), Int(SXIVL_SECOND))


def test_interval_refusals_are_named() raises:
    _refuses("interval '3 month'", "is not a plain integer count")
    _refuses("interval '3 month' + date '2000-01-01'", "unit outside the quotes")
    _refuses("interval '1.5' day", "is not a plain integer count")
    _refuses("interval '' day", "is not a plain integer count")
    _refuses("interval '-' day", "is not a plain integer count")
    _refuses("interval '1000000001' day", "beyond +/-10^9")
    _refuses("interval '-1000000001' day", "beyond +/-10^9")
    _refuses("interval '99999999999' day", "is not a plain integer count")
    _refuses("interval 99999999999999999999 day", "beyond 10^9")
    _refuses("(interval '1')", "needs a unit")
    _refuses("interval '1' + 2", "needs a unit")
    _refuses("interval -3 quarter", "INTERVAL unit 'quarter'")
    _refuses("interval -1000000001 day", "beyond +/-10^9")
    _refuses("interval '1' quarter", "INTERVAL unit 'quarter'")
    _refuses("interval '1' decade", "INTERVAL unit 'decade'")
    _refuses("interval '1' millisecond", "INTERVAL unit 'millisecond'")


def test_interval_with_a_non_constant_count_is_refused_by_name() raises:
    _refuses("interval (x) day", "non-constant count")
    _refuses("interval (x + (1)) months", "non-constant count")
    _refuses("interval x day", "non-constant count")
    _refuses("interval t.x years", "non-constant count")
    _refuses("interval a.b.c week", "non-constant count")
    _refuses("date '2000-01-01' + interval (x) day", "non-constant count")


def test_interval_column_followed_by_something_else_is_still_a_column() raises:
    assert_equal(Int(_e("interval x").tag), Int(SX_COLUMN))
    assert_equal(Int(_e("interval (x)").tag), Int(SX_CALL))
    assert_equal(Int(_e("interval day").tag), Int(SX_COLUMN))
    assert_equal(Int(_e("interval (x) + 1").tag), Int(SX_BINARY))
    _ = _err("interval (x day")


def test_interval_column_before_a_keyword_and_a_unit_word_is_still_a_column() raises:
    """A column called `interval` aliased `day`, or read from a table called
    `day`, is a column: the keyword after it is not an interval count."""
    for alias in ["day", "week", "month", "year", "days"]:
        assert_equal(Int(_e("interval AS " + alias).tag), Int(SX_COLUMN))
    var st = parse_sql(tokenize("SELECT interval FROM day"))
    assert_equal(Int(st.query.select_items[0].expr.tag), Int(SX_COLUMN))
    var st2 = parse_sql(tokenize("SELECT interval FROM t WHERE interval IS NOT NULL ORDER BY interval DESC"))
    assert_equal(Int(st2.query.select_items[0].expr.tag), Int(SX_COLUMN))


def test_a_quoted_interval_word_or_unit_is_a_name() raises:
    # `"interval"` is a column, so the string after it is a stray token.
    var m = _err("\"interval\" '1' day")
    assert_true("expected keyword 'from'" in m, m)
    # A quoted unit is no unit: after a string count it is missing.
    _refuses("interval '1' \"day\"", "needs a unit")
    # After a signed integer, a quoted word does not make it an interval
    # literal: it is `interval - 3` with the alias "day".
    var e = _e("interval -3 \"day\"")
    assert_equal(Int(e.tag), Int(SX_BINARY))
    assert_equal(Int(e.op), Int(SXOP_SUB))
    var l = e._binary.value().left[].copy()
    assert_equal(Int(l.tag), Int(SX_COLUMN))
    assert_equal(l.text, "interval")


def test_a_quoted_word_around_a_non_constant_count_is_a_name() raises:
    # A quoted count is a column, so the count is still non-constant.
    _refuses("interval \"x\" day", "non-constant count")
    # A quoted `"interval"` is a column: nothing after it is a count.
    assert_equal(Int(_e("\"interval\" x").tag), Int(SX_COLUMN))
    # A quoted unit is no unit: `interval x "day"` is not an interval.
    _ = _err("interval x \"day\"")
    # A quoted unit word in the count place is a column name, not a unit.
    _refuses("interval \"day\" week", "non-constant count")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

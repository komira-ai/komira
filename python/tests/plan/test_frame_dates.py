"""Date and timestamp arithmetic, `.dt` of a duration, `.dt.date` and
`komira.to_datetime` of the pandas-shaped frame (komira/_series_dates.py,
komira/_accessors.py), and the shared lowering both skins use
(komira/_dates.py), with no libkomira: frames over a Parquet scan whose schema
is made here.

The lowering is held by evaluating the nodes it builds row by row, here, in
both of the engine's division rules (the column path truncates an integer
quotient, the scalar interpreter floors it), so every quotient the lowering
writes must be right under each. Checked:

- test_floor_and_truncated_division_are_right_under_both_rules: `floor_div`
  and `trunc_div` over negative, zero and positive values and null;
- test_a_parsed_date_is_its_day_count_from_year_1_to_9999: `%m/%d/%Y` text of
  days sampled over the whole range, leap days of 1900, 2000 and 2028, is the
  day count from 1970-01-01;
- test_text_that_names_no_day_or_time_is_null_when_not_strict: a month 0 or
  13, a day 0, February 29 of a common year and of 1900, a February 30, an
  hour 24, a minute or second 60, seven fraction digits, an empty text, a
  word, trailing text and a one-digit field where four are read are each
  null, and a null is null;
- test_iso_text_and_each_fraction_length: ISO dates and times with `T` or a
  space and one to six fraction digits, and a missing field takes 1900-01-01
  00:00:00 while a null text under a format of only a time is null;
- test_a_strict_parse_fails_with_the_format_in_its_message: the row that
  does not match raises the message naming the verb and the format, and a
  null passes;
- test_date_and_timestamp_subtraction_types_and_values: the result types
  (duration_s of two dates, the unit of two timestamps, a `datetime` beside a
  timestamp takes its unit) and the values, with `.dt.days` rounding down
  and `.dt.total_seconds()` a float;
- test_a_timedelta_moves_a_date_to_a_timestamp_and_a_timestamp_in_its_unit:
  date plus or minus a `timedelta` is timestamp_us; timestamp keeps its unit;
  `timedelta + Series` as well;
- test_dt_date_is_the_day_rounded_down: before and after 1970, of ms and ns
  columns, and a date column's `.dt.date` is the column;
- test_to_datetime_of_counts_relabels_in_the_unit: each unit, "ns" by
  default, an int32 and a uint8 column widened, a timestamp column as it is;
- test_to_datetime_of_text_errors_raise_or_coerce: the types and the
  null/raise choice;
- test_a_literal_is_read_in_whole_ticks_of_a_naive_value: a datetime, a date
  and a timedelta literal in ticks of a unit, and the refusal of a zoned
  datetime, of another type and of a unit coarser than the column's;
- test_each_refusal_of_the_arithmetic_by_full_message,
  test_each_refusal_of_to_datetime_by_full_message,
  test_each_refusal_of_the_text_format_by_full_message: every refusal by class
  and exact message;
- test_the_duration_accessor_and_its_refusal_table: `.dt` of a duration is a
  TimedeltaMethods; every TIMEDELTA row raises its message, no defined member
  is in the table, and the DATETIME rows of the duration names point at
  `(b - a)`;
- test_to_datetime_is_a_function_and_not_a_module_refusal: `komira.to_datetime`
  is defined and is in no refusal table;
- test_a_parse_plan_nests_well_under_the_decoder_limit: the plan of the
  widest format, with its time, its fraction and `.dt.date`, raising or
  coercing, nests at most 48 records deep, which leaves 16 of the 64 the
  engine's plan decoder admits for what a caller builds over it.

    test_frame_dates.py
"""

import datetime
import os
import re
import sys
import tempfile

import komira
from komira import _accessors, _dates, _ops, _refusals
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import ColRef, Field
from komira._plan import encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_dates_test_input.parquet")
FIELDS = (
    ("k", "int64"),
    ("a", "date32"),
    ("b", "date32"),
    ("ta", "timestamp_us"),
    ("tb", "timestamp_us"),
    ("tm", "timestamp_ms"),
    ("tn", "timestamp_ns"),
    ("tz", "timestamp_us"),
    ("s", "string"),
    ("n", "int64"),
    ("i", "int32"),
    ("u8", "uint8"),
    ("u64", "uint64"),
    ("f", "float64"),
)
ZONED = {"tz": "UTC"}
EPOCH = datetime.datetime(1970, 1, 1)
DAY_US = 86_400_000_000
REASON = (
    "a date or a timestamp takes - of one of its own kind, which gives a duration, and + or - of a datetime.timedelta"
)


def frame():
    fields = [field(n, arrow_id(t), True) for n, t in FIELDS]
    for f in fields:
        f.tz = ZONED.get(f.name, "")
    schema = pb.WireSchema(fields=fields)
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
    return DataFrame._new(object(), scan, sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


# The engine's integer division: the column path truncates toward zero, the
# scalar interpreter floors.
def _quotient(a, b, floor):
    if floor:
        return a // b
    q = abs(a) // abs(b)
    return q if (a >= 0) == (b > 0) else -q


class Raised(Exception):
    """The strict cast of a text to int64 failed: the guard's message."""


def evaluate(node, row, floor):
    """`node` over `row` ({column: value}) as the engine computes it, with the
    integer division of `floor`. Dates and timestamps are their int counts."""
    kind = type(node).__name__
    if kind == "ColRef":
        return row[node.name]
    if kind == "Lit":
        return node.value
    if kind == "Cast":
        v = evaluate(node.child, row, floor)
        if v is None:
            return None
        if node.target == "int64" and isinstance(v, str):
            if re.fullmatch(r"[+-]?[0-9]+", v):
                return int(v)
            if node.try_cast:
                return None
            raise Raised(v)
        if node.target == "float64":
            return float(v)
        if node.target == "int32":
            assert -(2**31) <= v < 2**31, v
        return v
    if kind == "Arith":
        a, b = evaluate(node.left, row, floor), evaluate(node.right, row, floor)
        if a is None or b is None:
            return None
        if node.op == "div" and (isinstance(a, float) or isinstance(b, float)):
            return a / b
        q = _quotient(a, b, floor) if node.op in ("div", "mod") else None
        return {"add": lambda: a + b, "sub": lambda: a - b, "mul": lambda: a * b, "div": lambda: q,
                "mod": lambda: a - q * b}[node.op]()
    if kind == "Compare":
        a, b = evaluate(node.left, row, floor), evaluate(node.right, row, floor)
        if a is None or b is None:
            return None
        return {"eq": a == b, "ne": a != b, "lt": a < b, "le": a <= b, "gt": a > b, "ge": a >= b}[node.op]
    if kind == "BoolOp":
        a, b = evaluate(node.left, row, floor), evaluate(node.right, row, floor)
        stop = node.op == "or"
        if a is stop or b is stop:
            return stop
        return None if a is None or b is None else not stop
    if kind == "Unary":
        v = evaluate(node.child, row, floor)
        return {"is_null": v is None, "is_not_null": v is not None}[node.op] if node.op != "not" else (
            None if v is None else not v
        )
    if kind == "When":
        for case, then in node.cases:
            if evaluate(case, row, floor) is True:
                return evaluate(then, row, floor)
        return evaluate(node.default, row, floor)
    if kind == "Regexp":
        v = evaluate(node.child, row, floor)
        if v is None:
            return None
        if node.op == "full_match":
            return re.fullmatch(node.pattern, v) is not None
        m = re.search(node.pattern, v)
        return (m.group(node.group) or "") if m else ""
    raise AssertionError(f"no evaluation of {kind}")


def both(node, row):
    """`node` over `row` under each division rule; the two must agree."""
    floor, cut = evaluate(node, row, True), evaluate(node, row, False)
    assert floor == cut, (row, floor, cut)
    return floor


def days(d):
    return (d - EPOCH.date()).days


def micros(t):
    return (t - EPOCH) // datetime.timedelta(microseconds=1)


def test_floor_and_truncated_division_are_right_under_both_rules():
    x = ColRef("x")
    for a in (-7, -6, -3, -1, 0, 1, 3, 6, 7):
        assert both(_dates.floor_div(x, 3), {"x": a}) == a // 3
        assert both(_dates.trunc_div(x, 3), {"x": a}) == int(a / 3)
    assert both(_dates.floor_div(x, 3), {"x": None}) is None
    assert both(_dates.trunc_div(x, 3), {"x": None}) is None


def test_a_parsed_date_is_its_day_count_from_year_1_to_9999():
    node = _dates.parse(ColRef("x"), "%m/%d/%Y", to="date", strict=False, verb="v", dialect="pandas")
    first, last = datetime.date(1, 1, 1), datetime.date(9999, 12, 31)
    sample = [first + datetime.timedelta(n) for n in range(0, (last - first).days + 1, 997)]
    sample += [datetime.date(y, 2, 28) for y in (1900, 2000, 2027, 2028)]
    sample += [datetime.date(y, 2, 29) for y in (2000, 2028)]
    sample += [datetime.date(1969, 12, 31), datetime.date(1970, 1, 1), last]
    for d in sample:
        assert both(node, {"x": f"{d.month:02d}/{d.day:02d}/{d.year:04d}"}) == days(d), d


def test_text_that_names_no_day_or_time_is_null_when_not_strict():
    date = _dates.parse(ColRef("x"), "%m/%d/%Y", to="date", strict=False, verb="v", dialect="pandas")
    for text in ("00/10/2028", "13/01/2028", "01/00/2028", "02/29/2027", "02/29/1900", "02/30/2028", "04/31/2028",
                 "", "abc", "09/15/2026 ", "09/15/26", "09-15-2026", None):
        assert both(date, {"x": text}) is None, text
    assert both(date, {"x": "1/2/2028"}) == days(datetime.date(2028, 1, 2))
    stamp = _dates.parse(ColRef("x"), None, to="timestamp", strict=False, verb="v", dialect="pandas")
    for text in ("2026-09-15 24:00:00", "2026-09-15 10:60:00", "2026-09-15 10:00:60", "2026-09-15T10:00:00.1234567",
                 "2026-9-15", "2026-09-15 10:30", "2026-09-15X10:30:00"):
        assert both(stamp, {"x": text}) is None, text


def test_iso_text_and_each_fraction_length():
    stamp = _dates.parse(ColRef("x"), None, to="timestamp", strict=False, verb="v", dialect="pandas")
    cases = {
        "2026-09-15": datetime.datetime(2026, 9, 15),
        "2028-02-29 23:59:59": datetime.datetime(2028, 2, 29, 23, 59, 59),
        "1969-12-31T23:59:59.5": datetime.datetime(1969, 12, 31, 23, 59, 59, 500000),
        "2028-01-01 00:00:00.12": datetime.datetime(2028, 1, 1, 0, 0, 0, 120000),
        "2028-01-01 00:00:00.123": datetime.datetime(2028, 1, 1, 0, 0, 0, 123000),
        "2028-01-01 00:00:00.1234": datetime.datetime(2028, 1, 1, 0, 0, 0, 123400),
        "2028-01-01 00:00:00.12345": datetime.datetime(2028, 1, 1, 0, 0, 0, 123450),
        "2028-01-01 00:00:00.000001": datetime.datetime(2028, 1, 1, 0, 0, 0, 1),
    }
    for text, want in cases.items():
        assert both(stamp, {"x": text}) == micros(want), text
    for strict in (False, True):
        times = _dates.parse(ColRef("x"), "%H:%M", to="timestamp", strict=strict, verb="v", dialect="pandas")
        assert both(times, {"x": "7:05"}) == micros(datetime.datetime(1900, 1, 1, 7, 5))
        assert both(times, {"x": None}) is None
    percent = _dates.parse(ColRef("x"), "%Y%%%m.%d", to="date", strict=False, verb="v", dialect="pandas")
    assert both(percent, {"x": "2028%02.29"}) == days(datetime.date(2028, 2, 29))
    assert both(percent, {"x": "2028%02x29"}) is None
    pandas = _dates.parse(ColRef("x"), "%d.%m.%Y %H:%M:%S.%f", to="timestamp", strict=False, verb="v", dialect="pandas")
    assert both(pandas, {"x": "29.02.2028 10:20:30.25"}) == micros(datetime.datetime(2028, 2, 29, 10, 20, 30, 250000))
    assert both(pandas, {"x": "29.02.2028 10:20:30"}) is None
    dot = _dates.parse(ColRef("x"), "%Y-%m-%d %H:%M:%S%.f", to="timestamp", strict=False, verb="v", dialect="polars")
    assert both(dot, {"x": "2028-01-01 10:20:30.25"}) == micros(datetime.datetime(2028, 1, 1, 10, 20, 30, 250000))
    assert both(dot, {"x": "2028-01-01 10:20:30"}) is None


def test_a_strict_parse_fails_with_the_format_in_its_message():
    node = _dates.parse(ColRef("x"), "%m/%d/%Y", to="date", strict=True, verb="to_datetime", dialect="pandas")
    assert both(node, {"x": "02/29/2028"}) == days(datetime.date(2028, 2, 29))
    assert both(node, {"x": None}) is None
    for floor in (True, False):
        e = raised(lambda floor=floor: evaluate(node, {"x": "02/30/2028"}, floor))
        assert type(e) is Raised and e.args[0] == (
            "to_datetime: a value does not match the format '%m/%d/%Y', or names a day or a time that does not exist"
        ), repr(e)
    iso = _dates.parse(ColRef("x"), None, to="date", strict=True, verb="str.to_date", dialect="polars")
    e = raised(lambda: evaluate(iso, {"x": "2028-02-30"}, True))
    assert e.args[0] == (
        "str.to_date: a value does not match the format ISO 8601 (YYYY-MM-DD), or names a day or a time that does "
        "not exist"
    )


def test_date_and_timestamp_subtraction_types_and_values():
    df = frame()
    gap = df["b"] - df["a"]
    assert gap.dtype == "duration_s"
    row = {"a": days(datetime.date(2028, 2, 28)), "b": days(datetime.date(2028, 3, 1))}
    assert both(gap._node, row) == 2 * 86400
    assert both(gap.dt.days._node, row) == 2 and gap.dt.days.dtype == "int64"
    assert both(gap.dt.total_seconds()._node, row) == 172800.0 and gap.dt.total_seconds().dtype == "float64"
    assert (df["a"] - datetime.date(2026, 9, 1)).dtype == "duration_s"

    stamps = df["tb"] - df["ta"]
    assert stamps.dtype == "duration_us" and (df["tm"] - df["tm"]).dtype == "duration_ms"
    half = {"ta": 500_000, "tb": 0}
    assert both(stamps.dt.days._node, half) == -1
    assert both(stamps.dt.total_seconds()._node, half) == -0.5
    assert both(stamps.dt.days._node, {"ta": 0, "tb": None}) is None
    literal = df["tm"] - datetime.datetime(2026, 9, 1)
    assert literal.dtype == "duration_ms"
    assert both(literal._node, {"tm": 0}) == -micros(datetime.datetime(2026, 9, 1)) // 1000
    reflected = datetime.datetime(1970, 1, 2) - df["ta"]
    assert reflected.dtype == "duration_us" and both(reflected._node, {"ta": DAY_US}) == 0


def test_a_timedelta_moves_a_date_to_a_timestamp_and_a_timestamp_in_its_unit():
    df = frame()
    week = datetime.timedelta(days=7)
    for moved, sign in ((df["a"] + week, 1), (week + df["a"], 1), (df["a"] - week, -1)):
        assert moved.dtype == "timestamp_us"
        assert both(moved._node, {"a": -1}) == -DAY_US + sign * 7 * DAY_US
    assert both((df["a"] + datetime.timedelta(hours=36))._node, {"a": 0}) == 36 * 3600 * 10**6
    ms = df["tm"] - datetime.timedelta(minutes=30)
    assert ms.dtype == "timestamp_ms" and both(ms._node, {"tm": 0}) == -1_800_000
    ns = df["tn"] + datetime.timedelta(microseconds=1)
    assert ns.dtype == "timestamp_ns" and both(ns._node, {"tn": 1}) == 1001
    assert both((df["ta"] + week)._node, {"ta": None}) is None


def test_dt_date_is_the_day_rounded_down():
    df = frame()
    assert df["ta"].dt.date.dtype == "date32"
    assert both(df["ta"].dt.date._node, {"ta": -1}) == -1
    assert both(df["ta"].dt.date._node, {"ta": DAY_US - 1}) == 0
    assert both(df["tm"].dt.date._node, {"tm": -86_400_001}) == -2
    assert both(df["tn"].dt.date._node, {"tn": 86_400 * 10**9}) == 1
    assert df["a"].dt.date._node == ColRef("a")


def test_to_datetime_of_counts_relabels_in_the_unit():
    df = frame()
    for unit in ("s", "ms", "us", "ns"):
        out = komira.to_datetime(df["n"], unit=unit)
        assert out.dtype == "timestamp_" + unit and both(out._node, {"n": -5}) == -5
    assert komira.to_datetime(df["n"]).dtype == "timestamp_ns"
    assert komira.to_datetime(df["i"], unit="s").dtype == "timestamp_s"
    assert komira.to_datetime(df["u8"], unit="ms").dtype == "timestamp_ms"
    assert komira.to_datetime(df["ta"])._node == ColRef("ta")


def test_to_datetime_of_text_errors_raise_or_coerce():
    df = frame()
    raising = komira.to_datetime(df["s"], format="%Y-%m-%d")
    coerced = komira.to_datetime(df["s"], format="%Y-%m-%d", errors="coerce")
    for out in (raising, coerced, komira.to_datetime(df["s"]), komira.to_datetime(df["s"], format="ISO8601")):
        assert out.dtype == "timestamp_us"
    assert both(coerced._node, {"s": "2028-02-30"}) is None
    e = raised(lambda: evaluate(raising._node, {"s": "2028-02-30"}, True))
    assert type(e) is Raised
    assert both(komira.to_datetime(df["s"], cache=False, exact=True)._node, {"s": "2028-02-29"}) == micros(
        datetime.datetime(2028, 2, 29)
    )


def test_each_refusal_of_the_arithmetic_by_full_message():
    df = frame()
    td = datetime.timedelta(days=1)
    U = UnsupportedOperation
    refuses(lambda: df["a"] - df["ta"], U, f"a date32 Series - a timestamp_us Series is not supported: {REASON}")
    refuses(lambda: df["ta"] - datetime.date(2026, 9, 1), U, f"a timestamp_us Series - a date is not supported: {REASON}")
    refuses(lambda: df["a"] - datetime.datetime(2026, 9, 1), U, f"a date32 Series - a datetime is not supported: {REASON}")
    refuses(lambda: df["a"] + df["n"], U, f"a date32 Series + an int64 Series is not supported: {REASON}")
    refuses(lambda: df["a"] + df["b"], U, f"a date32 Series + a date32 Series is not supported: {REASON}")
    refuses(lambda: df["ta"] + df["tb"], U, f"a timestamp_us Series + a timestamp_us Series is not supported: {REASON}")
    refuses(lambda: df["a"] * td, U, f"a date32 Series * a timedelta is not supported: {REASON}")
    refuses(lambda: td - df["a"], U, f"a timedelta - a date32 Series is not supported: {REASON}")
    refuses(lambda: df["n"] + td, U, f"an int64 Series + a timedelta is not supported: {REASON}")
    gap = df["b"] - df["a"]
    refuses(lambda: gap + gap, U, f"a duration_s Series + a duration_s Series is not supported: {REASON}")
    refuses(lambda: gap * 2, U, f"a duration_s Series * an int64 Series is not supported: {REASON}")
    refuses(
        lambda: df["ta"] - df["tm"],
        U,
        "timestamp_us - timestamp_ms is not supported: the two timestamps have different units; subtract timestamps "
        "of one unit",
    )
    refuses(
        lambda: df["tm"] + datetime.timedelta(microseconds=1),
        U,
        "timestamp_ms + timedelta: datetime.timedelta(microseconds=1) is not a whole number of ms, the unit of the "
        "column; a column of a finer unit holds it",
    )
    refuses(
        lambda: df["tm"] - datetime.datetime(2026, 9, 1, 0, 0, 0, 1),
        U,
        "timestamp_ms - datetime: datetime.datetime(2026, 9, 1, 0, 0, 0, 1) is not a whole number of ms, the unit of "
        "the column; a column of a finer unit holds it",
    )
    zoned = (
        "arithmetic on a timestamp with the time zone UTC is not supported: a komira timestamp is computed without a "
        "time zone"
    )
    refuses(lambda: df["tz"] - df["ta"], U, zoned)
    refuses(lambda: df["tz"] + td, U, zoned)


def test_each_refusal_of_to_datetime_by_full_message():
    df = frame()
    U = UnsupportedOperation
    reads = "komira.to_datetime() reads integers (int8 to int64, uint8 to uint32) and text, and this Series is "
    for name, kind in (("u64", "uint64"), ("f", "float64"), ("a", "date32")):
        refuses(lambda name=name: komira.to_datetime(df[name]), U, reads + kind)
    refuses(lambda: komira.to_datetime("2026-09-01"), TypeError, "komira.to_datetime() takes a komira Series, not str")
    refuses(
        lambda: komira.to_datetime(df["n"], unit="D"),
        U,
        "komira.to_datetime(unit='D') is not supported: the unit of a count is 's', 'ms', 'us' or 'ns'",
    )
    refuses(
        lambda: komira.to_datetime(df["n"], format="%Y"),
        U,
        "komira.to_datetime(format=...) reads text, and this Series holds integers",
    )
    refuses(
        lambda: komira.to_datetime(df["s"], unit="s"),
        U,
        "komira.to_datetime(unit='s') reads a count, and this Series holds text: give format instead",
    )
    refuses(
        lambda: komira.to_datetime(df["s"], format="mixed"),
        U,
        "komira.to_datetime(format='mixed') is not supported: it reads each value by a format of its own; give one "
        "format, or None for ISO 8601",
    )
    for options, message in (
        ({"errors": "ignore"}, "komira.to_datetime(errors='ignore') is not supported: give 'raise' or 'coerce'"),
        ({"dayfirst": True}, "komira.to_datetime(dayfirst=True) is not supported: leave it False"),
        ({"yearfirst": True}, "komira.to_datetime(yearfirst=True) is not supported: leave it False"),
        ({"utc": True}, "komira.to_datetime(utc=True) is not supported: leave it False"),
        ({"exact": False}, "komira.to_datetime(exact=False) is not supported: the format matches the whole text"),
        (
            {"origin": "julian"},
            "komira.to_datetime(origin='julian') is not supported: counts are from 1970-01-01 ('unix')",
        ),
    ):
        refuses(lambda options=options: komira.to_datetime(df["s"], **options), U, message)
    refuses(
        lambda: komira.to_datetime(df["s"] + "x"),
        U,
        "to_datetime reads a column of text, and this is an expression: assign it as a column first, then parse "
        "that column",
    )


def test_each_refusal_of_the_text_format_by_full_message():
    df = frame()
    U = UnsupportedOperation
    listed = "a format reads %Y, %m, %d, %H, %M, %S, %f and %%, and other text as it is"
    refuses(
        lambda: komira.to_datetime(df["s"], format="%Y-%j"),
        U,
        f"to_datetime: the format directive %j is not supported: {listed}",
    )
    refuses(
        lambda: komira.to_datetime(df["s"], format="%Y%"),
        U,
        f"to_datetime: the format directive a lone % is not supported: {listed}",
    )
    refuses(lambda: komira.to_datetime(df["s"], format="%Y-%Y"), U, "to_datetime: the format names %Y twice")
    refuses(lambda: komira.to_datetime(df["s"], format=5), TypeError, "to_datetime: format must be a str, not int")
    refuses(
        lambda: _dates.parse(ColRef("x"), "%Y-%m-%d %H", to="date", strict=True, verb="str.to_date", dialect="polars"),
        U,
        "str.to_date reads a date, and the format '%Y-%m-%d %H' names a time of day",
    )


def test_a_literal_is_read_in_whole_ticks_of_a_naive_value():
    assert _dates.literal_ticks(datetime.datetime(1970, 1, 1, 0, 0, 1), "ms", "v") == 1000
    assert _dates.literal_ticks(datetime.date(1970, 1, 2), "s", "v") == 86400
    assert _dates.literal_ticks(datetime.timedelta(milliseconds=-1), "us", "v") == -1000
    refuses(
        lambda: _dates.literal_ticks(datetime.datetime(2026, 9, 1, tzinfo=datetime.timezone.utc), "us", "v"),
        UnsupportedOperation,
        "v: a datetime with a time zone is not supported; give a naive one",
    )
    refuses(lambda: _dates.literal_ticks(5, "us", "v"), TypeError, "v: a date, a datetime or a timedelta, not int")
    refuses(
        lambda: _dates.ticks(ColRef("x"), "timestamp_ns", "us"),
        ValueError,
        "ticks: timestamp_ns cannot be read exactly in us ticks",
    )


def test_the_duration_accessor_and_its_refusal_table():
    df = frame()
    accessor = (df["b"] - df["a"]).dt
    assert type(accessor) is _accessors.TimedeltaMethods
    assert type(df["ta"].dt) is _accessors.DatetimeMethods
    for name, message in _refusals.TIMEDELTA.items():
        e = raised(lambda name=name: getattr(accessor, name))
        assert type(e) is AttributeError and e.args[0] == message.format(name=name), (name, repr(e))
    assert not set(dir(accessor)) & set(_refusals.TIMEDELTA)
    assert _refusals.refused(_refusals.TIMEDELTA, "seconds") == (
        ".dt.seconds is not supported: over an Arrow duration pandas gives a part of the clock, not the timedelta's "
        "component; take .dt.days and .dt.total_seconds()"
    )
    for name in ("days", "total_seconds"):
        assert _refusals.refused(_refusals.DATETIME, name) == (
            f".dt.{name} is of a duration: take it of the difference of two dates or two timestamps, "
            "as (b - a).dt.days or (b - a).dt.total_seconds()"
        )
    assert "date" not in _refusals.DATETIME


def test_to_datetime_is_a_function_and_not_a_module_refusal():
    assert callable(komira.to_datetime) and "to_datetime" in komira.__all__
    assert "to_datetime" not in _refusals.MODULE


def nesting(message) -> int:
    """How deep records nest under `message`: one level per message field,
    as the engine's plan decoder counts them."""
    deepest = 0
    for descriptor, value in message.ListFields():
        if descriptor.type != descriptor.TYPE_MESSAGE:
            continue
        for item in [value] if hasattr(value, "ListFields") else value:
            deepest = max(deepest, 1 + nesting(item))
    return deepest


def test_a_parse_plan_nests_well_under_the_decoder_limit():
    for fmt in ("%d.%m.%Y %H:%M:%S.%f", None):
        for errors in ("raise", "coerce"):
            df = frame()
            df["d"] = komira.to_datetime(df["s"], format=fmt, errors=errors).dt.date
            depth = nesting(encode_plan(df[["d"]]._plan, df._sources))
            assert 30 < depth <= 48, (fmt, errors, depth)


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame dates: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

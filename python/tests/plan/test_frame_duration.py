"""Timestamps less timestamps, and durations, of the pandas-shaped DataFrame
(komira/_series.py, komira/_plan/_field.py) with no libkomira: a frame over a
Parquet scan whose schema is made here, on a session stand-in that records the
plan bytes it is given. Checked:

- a timestamp Series less a timestamp Series of the same unit is a duration
  of that unit (`timestamp` and `timestamp_us` give `duration_us`,
  `timestamp_s` `duration_s`, `timestamp_ms` `duration_ms`, `timestamp_ns`
  `duration_ns`), in the Series' dtype, in the plan's declared schema (the
  wire's field is a nullable duration) and when a window is one side;
- the difference is the plan's int64 ticks of the two timestamps subtracted
  and labelled a duration of the unit (komira/_series_dates.py);
- two timestamps of different units are refused by the units' names, and
  `timestamp` and `timestamp_us` are one unit (microseconds);
- a duration Series compared with a `datetime.timedelta` (`<`, `<=`, `>`,
  `>=`, `==`, `!=`, the Series on either side) is compared with an integer
  literal of the column's ticks, exactly; a timedelta that is not a whole
  number of ticks is refused by name, and a duration compared with an int is
  compared as it is;
- the gap pattern: `x.diff() > timedelta(...)` is one comparison over the
  window;
- `isna()` and `notna()` of a duration Series;
- a timestamp difference has `.dt.days` and `.dt.total_seconds()`, and the
  `.dt` rows of the other timedelta members name the two a duration has.

    test_frame_duration.py
"""

import datetime
import os
import sys
import tempfile

from komira import _dates, _ops, _refusals
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, ColRef, Compare, Field, Lit, Project, Sort, SortKey, Unary, WindowExpr
from komira._plan import encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_duration_test_input.parquet")
FIELDS = (
    ("a", "int64"),
    ("x", "float64"),
    ("t0", "timestamp"),
    ("t02", "timestamp"),
    ("tsec", "timestamp_s"),
    ("tsec2", "timestamp_s"),
    ("tms", "timestamp_ms"),
    ("tms2", "timestamp_ms"),
    ("ts", "timestamp_us"),
    ("ts2", "timestamp_us"),
    ("tns", "timestamp_ns"),
    ("tns2", "timestamp_ns"),
    ("dsec", "duration_s"),
    ("dms", "duration_ms"),
    ("d", "duration_us"),
    ("dns", "duration_ns"),
)
COLS = tuple(name for name, _ in FIELDS)
SCAN = _ops.scan(PATH, "parquet", tuple(Field(name, dtype) for name, dtype in FIELDS))
BY_X = (SortKey("x"),)

# (the first column, the second column, the type of the first, the duration it gives)
PAIRS = (
    ("t0", "t02", "timestamp", "duration_us"),
    ("tsec", "tsec2", "timestamp_s", "duration_s"),
    ("tms", "tms2", "timestamp_ms", "duration_ms"),
    ("ts", "ts2", "timestamp_us", "duration_us"),
    ("tns", "tns2", "timestamp_ns", "duration_ns"),
)
# (the duration column, its type, the ticks in a second, the name of a tick)
DURATIONS = (
    ("dsec", "duration_s", 1, "seconds"),
    ("dms", "duration_ms", 1_000, "milliseconds"),
    ("d", "duration_us", 1_000_000, "microseconds"),
    ("dns", "duration_ns", 1_000_000_000, "nanoseconds"),
)
OPS = (
    ("lt", "__lt__", "gt"),
    ("le", "__le__", "ge"),
    ("gt", "__gt__", "lt"),
    ("ge", "__ge__", "le"),
    ("eq", "__eq__", "eq"),
    ("ne", "__ne__", "ne"),
)

MIXED_UNITS = (
    "{left} - {right} is not supported: the two timestamps have different units; "
    "subtract timestamps of one unit"
)
NOT_WHOLE = (
    "a {dtype} Series is compared in {ticks}, and {value!r} is not a whole number of them: "
    "use a timedelta of whole {ticks}"
)
NOT_SORTED = (
    "{verb} runs in row order, and this frame is not sorted, so its rows have no order: "
    'sort it first, as df.sort_values("column")'
)


class Stub:
    """A session that records what the plan door and the renderer are given."""

    def __init__(self):
        self.calls = []
        self.stream = object()

    def _plan_stream(self, plan, progress=None):
        self.calls.append(("plan_stream", plan))
        return self.stream

    def _plan_render(self, plan):
        self.calls.append(("plan_render", plan))
        return "rendered plan"


class Env:
    def __init__(self):
        self.stub = Stub()
        schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
        self.sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
        self.df = DataFrame._new(self.stub, SCAN, self.sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def assign_plan(df, node):
    """The plan of `df` with the column `r` assigned `node`."""
    return _ops.with_columns(df._plan, (("r", node),))


def difference(left, ltype, right, rtype):
    """The node of a timestamp less a timestamp of one unit: each side's int64
    ticks subtracted, as a duration of the unit."""
    unit = _dates.timestamp_unit(ltype)
    ticks = _ops.Arith("sub", _dates.ticks(left, ltype, unit), _dates.ticks(right, rtype, unit))
    return _dates.as_duration(ticks, unit)


TYPES = dict(FIELDS)


# --- timestamp less timestamp ------------------------------------------------------------------


def test_a_timestamp_less_a_timestamp_of_the_same_unit_is_a_duration_of_that_unit():
    df = Env().df
    for left, right, _, duration in PAIRS:
        series = df[left] - df[right]
        got = df.assign(r=series)
        want = difference(ColRef(left), TYPES[left], ColRef(right), TYPES[right])
        assert got._plan == assign_plan(df, want), left
        assert series.dtype == duration and got.dtypes["r"] == duration, left
        # The other way round is the same duration type.
        assert (df[right] - df[left]).dtype == duration, left


def test_timestamp_and_timestamp_us_are_one_unit_and_their_difference_is_duration_us():
    df = Env().df
    for left, right in (("t0", "ts"), ("ts", "t0")):
        series = df[left] - df[right]
        assert series.dtype == "duration_us", left
        want = difference(ColRef(left), TYPES[left], ColRef(right), TYPES[right])
        assert df.assign(r=series)._plan == assign_plan(df, want), left


def test_a_timestamp_difference_reaches_the_wire_as_a_nullable_duration_of_the_unit():
    env = Env()
    df = env.df
    got = df.assign(r=df["tsec"] - df["tsec2"], q=df["tns"] - df["tns2"], p=df["t0"] - df["t02"])
    root = encode_plan(got._plan, env.sources).plan
    types = {f.name: f for f in root.output_schema.fields}
    for name, duration in (("r", "duration_s"), ("q", "duration_ns"), ("p", "duration_us")):
        assert types[name].arrow_type_id == arrow_id(duration), name
        assert types[name].nullable, name


def test_a_timestamp_difference_is_a_duration_where_a_window_is_one_side():
    df = Env().df.sort_values("x")
    prev = df["ts"].shift(1)
    series = df["ts"] - prev
    assert series.dtype == "duration_us"
    got = df.assign(r=series)
    win = WindowExpr("lag", "ts", offset=1, order_by=BY_X)
    kept = tuple((c, ColRef(c)) for c in COLS)
    inner = Project(SCAN, kept + (("_w0", win),))
    diff = difference(ColRef("ts"), "timestamp_us", ColRef("_w0"), "timestamp_us")
    want = Sort(Project(inner, kept + (("r", diff),)), BY_X)
    assert got._plan == want


def test_timestamps_of_different_units_are_refused_by_the_names_of_the_units():
    df = Env().df
    for left, right, ltype, rtype in (
        ("ts", "tms", "timestamp_us", "timestamp_ms"),
        ("tms", "ts", "timestamp_ms", "timestamp_us"),
        ("tsec", "tns", "timestamp_s", "timestamp_ns"),
        ("tns", "tsec", "timestamp_ns", "timestamp_s"),
    ):
        refuses(lambda: df[left] - df[right], UnsupportedOperation, MIXED_UNITS.format(left=ltype, right=rtype))
        refuses(lambda: df.assign(r=df[left] - df[right]), UnsupportedOperation,
                MIXED_UNITS.format(left=ltype, right=rtype))


# --- duration against timedelta --------------------------------------------------------------


def test_a_duration_compared_with_a_timedelta_is_compared_with_an_integer_of_the_columns_ticks():
    df = Env().df
    for column, dtype, per_second, _ in DURATIONS:
        for op, dunder, _ in OPS:
            series = getattr(df[column], dunder)(datetime.timedelta(seconds=90))
            want = Compare(op, ColRef(column), Lit(90 * per_second))
            assert df.assign(r=series)._plan == assign_plan(df, want), (column, op)
            assert series.dtype == "bool", (column, op)
    # A timedelta of a fraction of a second is exact in a column that counts it.
    for column, ticks in (("dms", 1_500), ("d", 1_500_000), ("dns", 1_500_000_000)):
        series = df[column] >= datetime.timedelta(milliseconds=1500)
        assert df.assign(r=series)._plan == assign_plan(df, Compare("ge", ColRef(column), Lit(ticks))), column
    mixed = datetime.timedelta(days=1, seconds=2, microseconds=3)
    assert df.assign(r=df["d"] < mixed)._plan == assign_plan(df, Compare("lt", ColRef("d"), Lit(86_402_000_003)))
    assert df.assign(r=df["dns"] < mixed)._plan == assign_plan(
        df, Compare("lt", ColRef("dns"), Lit(86_402_000_003_000)))


def test_a_timedelta_on_the_left_of_a_comparison_reads_as_the_series_on_the_right_with_the_mirror_operator():
    df = Env().df
    five_seconds = datetime.timedelta(seconds=5)
    for column, _, per_second, _ in DURATIONS:
        got = {
            "gt": five_seconds < df[column],
            "ge": five_seconds <= df[column],
            "lt": five_seconds > df[column],
            "le": five_seconds >= df[column],
            "eq": five_seconds == df[column],
            "ne": five_seconds != df[column],
        }
        for op, series in got.items():
            want = Compare(op, ColRef(column), Lit(5 * per_second))
            assert df.assign(r=series)._plan == assign_plan(df, want), (column, op)


def test_a_negative_and_a_zero_timedelta_are_integers_of_the_column_ticks():
    df = Env().df
    assert df.assign(r=df["d"] > datetime.timedelta(seconds=-5))._plan == assign_plan(
        df, Compare("gt", ColRef("d"), Lit(-5_000_000)))
    assert df.assign(r=df["dms"] >= datetime.timedelta(0))._plan == assign_plan(
        df, Compare("ge", ColRef("dms"), Lit(0)))
    assert df.assign(r=df["dns"] < datetime.timedelta(microseconds=1))._plan == assign_plan(
        df, Compare("lt", ColRef("dns"), Lit(1_000)))


def test_a_timedelta_that_is_not_a_whole_number_of_ticks_is_refused_by_name():
    df = Env().df
    micro = datetime.timedelta(microseconds=1)
    half_second = datetime.timedelta(milliseconds=500)
    refuses(lambda: df["dms"] < micro, UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_ms", ticks="milliseconds", value=micro))
    refuses(lambda: micro < df["dms"], UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_ms", ticks="milliseconds", value=micro))
    refuses(lambda: df["dsec"] == half_second, UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_s", ticks="seconds", value=half_second))
    refuses(lambda: df["dsec"] != micro, UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_s", ticks="seconds", value=micro))
    # A whole number of the column's ticks is not refused.
    assert (df["dms"] < datetime.timedelta(milliseconds=1)).dtype == "bool"
    assert (df["dsec"] == datetime.timedelta(seconds=1)).dtype == "bool"
    assert (df["d"] == micro).dtype == "bool"


def test_a_duration_compared_with_an_int_is_compared_with_that_int_of_ticks():
    df = Env().df
    for column, _, _, _ in DURATIONS:
        assert df.assign(r=df[column] > 7)._plan == assign_plan(df, Compare("gt", ColRef(column), Lit(7)))


def test_a_gap_over_a_timedelta_is_one_comparison_over_the_diff_window():
    df = Env().df.sort_values("x")
    series = df["ts"].diff() > datetime.timedelta(minutes=30)
    win = WindowExpr("lag", "ts", offset=1, order_by=BY_X)
    kept = tuple((c, ColRef(c)) for c in COLS)
    inner = Project(SCAN, kept + (("_w0", win),))
    diff = difference(ColRef("ts"), "timestamp_us", ColRef("_w0"), "timestamp_us")
    gap = Compare("gt", diff, Lit(1_800_000_000))
    assert df.assign(r=series)._plan == Sort(Project(inner, kept + (("r", gap),)), BY_X)
    assert series.dtype == "bool"


def test_a_timestamp_difference_compared_with_a_timedelta_compares_the_ticks_of_the_unit():
    df = Env().df
    for left, right, _, duration in PAIRS:
        series = (df[left] - df[right]) < datetime.timedelta(seconds=2)
        per_second = {d: n for _, d, n, _ in DURATIONS}[duration]
        diff = difference(ColRef(left), TYPES[left], ColRef(right), TYPES[right])
        want = Compare("lt", diff, Lit(2 * per_second))
        assert df.assign(r=series)._plan == assign_plan(df, want), left
    refuses(lambda: (df["tms"] - df["tms2"]) < datetime.timedelta(microseconds=1), UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_ms", ticks="milliseconds", value=datetime.timedelta(microseconds=1)))


# --- missing values of a duration ------------------------------------------------------------


def test_isna_and_notna_of_a_duration_test_for_a_missing_value():
    df = Env().df
    for column, _, _, _ in DURATIONS:
        present = Unary("is_not_null", ColRef(column))
        assert df.assign(r=df[column].notna())._plan == assign_plan(df, present), column
        assert df.assign(r=df[column].isna())._plan == assign_plan(df, Unary("not", present)), column
        assert df[column].isna().dtype == "bool" and df[column].notna().dtype == "bool", column
    # The difference of two timestamps is a duration, and is tested the same way.
    assert (df["ts"] - df["ts2"]).isna().dtype == "bool"


# --- the .dt of a timestamp difference --------------------------------------------------------


def test_a_timestamp_difference_has_days_and_total_seconds_and_names_them_for_the_rest():
    df = Env().df
    for left, right, _, _ in PAIRS:
        gap = (df[left] - df[right]).dt
        assert gap.days.dtype == "int64" and gap.total_seconds().dtype == "float64", left
    for name in ("components", "nanoseconds"):
        message = _refusals.refused(_refusals.TIMEDELTA, name)
        assert message == f".dt.{name} is not supported yet: a komira duration has .dt.days and .dt.total_seconds()"
    for name in ("microseconds", "seconds"):
        message = _refusals.refused(_refusals.TIMEDELTA, name)
        assert message == (
            f".dt.{name} is not supported: over an Arrow duration pandas gives a part of the clock, not the "
            "timedelta's component; take .dt.days and .dt.total_seconds()"
        ), name


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame duration: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

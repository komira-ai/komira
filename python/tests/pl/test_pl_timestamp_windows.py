"""komira.pl's `shift` and `diff` of a timestamp, `rank("ordinal")`, a
Duration compared with a `datetime.timedelta` and a timestamp less a timestamp
as plans, with no library.

Frames are scans of a stand-in session whose file schema is written here as
the engine's `WireSchema` bytes and whose terminal records the plan bytes it is
given (as test_pl_shift.py does). Checked:

- the frame's plan equals a hand-written tree of komira._ops nodes: `shift(n)`
  of a Datetime column of each unit is a LAG (a LEAD when negative) of the
  column itself, which keeps the type `schema` names; `diff(n)` is the column
  less that window, a Duration of the unit;
- `rank("ordinal")` is ROW_NUMBER ordered by the value (descending when asked)
  and then by the frame's sort, or by `over(order_by=...)`, per partition of
  `over`; an Int64, null where the value is; refused where there is no order;
- a Duration column compared with a `datetime.timedelta` (the Expr on either
  side) is compared with the integer of the column's ticks; a timedelta that is
  not a whole number of ticks is refused by name;
- a timestamp less a timestamp of the same unit is a Duration of that unit,
  and two units are refused by name;
- each refusal raises its class with its full message;
- `collect()` hands the session plan bytes that hold no SQL text.

The test loads no library and is of the `pl/` family (python/tests/BUCK): it
runs on each supported minor, with the generated plan modules, protobuf 7.36.2
and pyarrow.

    test_pl_timestamp_windows.py
"""

import datetime
import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation, _dates
from komira._ops import Arith, ColRef, Compare, Field, Lit, Project, Scan, Sort, SortKey, Unary, When, WindowExpr
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "timestamp_windows_left.parquet")
TYPES = [
    ("id", "int64"),
    ("x", "int64"),
    ("g", "string"),
    ("tsec", "timestamp_s"),
    ("tms", "timestamp_ms"),
    ("ts", "timestamp_us"),
    ("prev", "timestamp_us"),
    ("tns", "timestamp_ns"),
    ("dsec", "duration_s"),
    ("dms", "duration_ms"),
    ("d", "duration_us"),
    ("dns", "duration_ns"),
]
T = Scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES))
ALL = tuple((n, ColRef(n)) for n, _ in TYPES)
ID_ORDER = (SortKey("id", False, True),)
# (the column, the pyarrow unit of its type)
TIMESTAMPS = (("tsec", "s"), ("tms", "ms"), ("ts", "us"), ("tns", "ns"))
# (the column, the type's name, its ticks in a second, the name of a tick, the pyarrow unit)
DURATIONS = (
    ("dsec", "duration_s", 1, "seconds", "s"),
    ("dms", "duration_ms", 1_000, "milliseconds", "ms"),
    ("d", "duration_us", 1_000_000, "microseconds", "us"),
    ("dns", "duration_ns", 1_000_000_000, "nanoseconds", "ns"),
)
NOT_SORTED = (
    "with_columns: {what} reads the rows in order, and a plan promises no row order unless it is "
    "sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)"
)
MIXED_UNITS = (
    "Datetime('{left}') - Datetime('{right}') is not supported: the two Datetimes have different units; "
    "cast one to the other's unit first"
)
NOT_WHOLE = (
    "a {dtype} column is compared in {ticks}, and {value!r} is not a whole number of them: "
    "use a timedelta of whole {ticks}"
)


class StandIn(Session):
    """A session with no library: the schema from TYPES, plans recorded."""

    def __init__(self):
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in TYPES]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn()


def frame():
    return kpl.scan_parquet(PATH, session=SESSION)


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    e = raised(call)
    assert type(e) is cls, (type(e), e)
    assert str(e) == message, str(e)


def c(name):
    return ColRef(name)


def extend(plan, items):
    """A PROJECT of every column of `plan`, then the `items` (name, node)."""
    return Project(plan, tuple((n, c(n)) for n in plan.columns) + tuple(items))


def win(i):
    return f"__komira_win_{i}"


def lag(column, n, order=ID_ORDER, partition=()):
    return WindowExpr("lag", column, n, partition, order)


def lead(column, n, order=ID_ORDER, partition=()):
    return WindowExpr("lead", column, n, partition, order)


def sorted_with(wins, out):
    """The frame sorted by id with the column `r` = `out` over the windows `wins`."""
    return Sort(Project(extend(T, wins), ALL + (("r", out),)), ID_ORDER)


def null_where_null(source, value):
    """`value`, null where the column `source` is null."""
    return When(((Unary("is_null", c(source)), Lit(None)),), value)


def with_r(node):
    """The unsorted frame with the column `r` = `node`."""
    return Project(T, ALL + (("r", node),))


# ---- shift of a timestamp ----------------------------------------------------------


def test_shift_of_a_timestamp_is_a_lag_window_of_the_column_and_keeps_the_type():
    for column, unit in TIMESTAMPS:
        for n in (1, 3):
            lf = frame().sort("id").with_columns(kpl.col(column).shift(n).alias("r"))
            assert lf._plan == sorted_with([(win(0), lag(column, n))], c(win(0))), (column, n)
            assert lf._order == ID_ORDER
            assert lf.schema["r"] == pa.timestamp(unit), (column, n)
    lf = frame().sort("id").with_columns(kpl.col("ts").shift().alias("r"))
    assert lf._plan == sorted_with([(win(0), lag("ts", 1))], c(win(0)))


def test_shift_of_a_negative_n_of_a_timestamp_is_a_lead_of_the_rows_after():
    for column, unit in TIMESTAMPS:
        lf = frame().sort("id").with_columns(kpl.col(column).shift(-2).alias("r"))
        assert lf._plan == sorted_with([(win(0), lead(column, 2))], c(win(0))), column
        assert lf.schema["r"] == pa.timestamp(unit), column


def test_shift_of_zero_of_a_timestamp_is_the_column_itself():
    lf = frame().sort("id").with_columns(kpl.col("ts").shift(0).alias("r"))
    assert lf._plan == Sort(with_r(c("ts")), ID_ORDER)
    assert lf.schema["r"] == pa.timestamp("us")


def test_shift_of_a_timestamp_over_a_partition_and_an_order_reads_each_partition_of_an_unordered_frame():
    lf = frame().with_columns(kpl.col("ts").shift(1).over("g", order_by="id").alias("r"))
    window = lag("ts", 1, partition=("g",))
    assert lf._plan == Project(extend(T, [(win(0), window)]), ALL + (("r", c(win(0))),))
    assert lf._order is None
    assert lf.schema["r"] == pa.timestamp("us")


# ---- diff of a timestamp -----------------------------------------------------------


def test_diff_of_a_timestamp_is_the_column_less_its_shift_a_duration_of_the_unit():
    for column, unit in TIMESTAMPS:
        for n, window in ((1, lag(column, 1)), (2, lag(column, 2)), (-1, lead(column, 1))):
            lf = frame().sort("id").with_columns(kpl.col(column).diff(n).alias("r"))
            kind = "timestamp_" + unit
            want = difference(c(column), kind, c(win(0)), kind)
            assert lf._plan == sorted_with([(win(0), window)], want), (column, n)
            assert lf.schema["r"] == pa.duration(unit), (column, n)
    lf = frame().sort("id").with_columns(kpl.col("ts").diff().alias("r"))
    want = difference(c("ts"), "timestamp_us", c(win(0)), "timestamp_us")
    assert lf._plan == sorted_with([(win(0), lag("ts", 1))], want)


def test_diff_of_zero_rows_of_a_timestamp_is_a_zero_duration_of_the_unit():
    lf = frame().sort("id").with_columns(kpl.col("tms").diff(0).alias("r"))
    assert lf._plan == Sort(with_r(difference(c("tms"), "timestamp_ms", c("tms"), "timestamp_ms")), ID_ORDER)
    assert lf.schema["r"] == pa.duration("ms")


def test_a_diff_of_a_timestamp_over_a_partition_reads_each_partition():
    lf = frame().with_columns(kpl.col("ts").diff().over("g", order_by="id").alias("r"))
    window = lag("ts", 1, partition=("g",))
    diff = difference(c("ts"), "timestamp_us", c(win(0)), "timestamp_us")
    assert lf._plan == Project(extend(T, [(win(0), window)]), ALL + (("r", diff),))
    assert lf.schema["r"] == pa.duration("us")


def test_a_gap_over_a_timedelta_is_one_comparison_over_the_diff_window():
    lf = frame().sort("id").with_columns((kpl.col("ts").diff() > datetime.timedelta(minutes=30)).alias("r"))
    gap = Compare("gt", difference(c("ts"), "timestamp_us", c(win(0)), "timestamp_us"), Lit(1_800_000_000))
    assert lf._plan == sorted_with([(win(0), lag("ts", 1))], gap)
    assert lf.schema["r"] == pa.bool_()


# ---- rank("ordinal") ---------------------------------------------------------------


def test_rank_ordinal_is_a_row_number_ordered_by_the_value_then_by_the_frames_sort():
    lf = frame().sort("id").with_columns(kpl.col("x").rank("ordinal").alias("r"))
    window = WindowExpr("row_number", None, 0, (), (SortKey("x"),) + ID_ORDER)
    inner = Project(extend(T, [(win(0), window)]), ALL + (("r", null_where_null("x", c(win(0)))),))
    assert lf._plan == Sort(inner, ID_ORDER)
    assert lf._order == ID_ORDER
    assert lf.schema["r"] == pa.int64()


def test_rank_ordinal_descending_orders_the_value_downwards_and_the_ties_by_the_frames_sort():
    lf = frame().sort("id").with_columns(kpl.col("x").rank("ordinal", descending=True).alias("r"))
    window = WindowExpr("row_number", None, 0, (), (SortKey("x", True),) + ID_ORDER)
    inner = Project(extend(T, [(win(0), window)]), ALL + (("r", null_where_null("x", c(win(0)))),))
    assert lf._plan == Sort(inner, ID_ORDER)
    assert lf.schema["r"] == pa.int64()


def test_rank_ordinal_over_order_by_breaks_ties_by_that_order_per_partition_of_an_unordered_frame():
    lf = frame().with_columns(kpl.col("x").rank("ordinal").over("g", order_by="id").alias("r"))
    window = WindowExpr("row_number", None, 0, ("g",), (SortKey("x"),) + ID_ORDER)
    assert lf._plan == Project(extend(T, [(win(0), window)]), ALL + (("r", null_where_null("x", c(win(0)))),))
    assert lf._order is None
    assert lf.schema["r"] == pa.int64()


def test_rank_ordinal_over_a_partition_of_a_sorted_frame_breaks_ties_by_the_frames_sort():
    lf = frame().sort("id").with_columns(kpl.col("x").rank("ordinal").over("g").alias("r"))
    window = WindowExpr("row_number", None, 0, ("g",), (SortKey("x"),) + ID_ORDER)
    inner = Project(extend(T, [(win(0), window)]), ALL + (("r", null_where_null("x", c(win(0)))),))
    assert lf._plan == Sort(inner, ID_ORDER)


def test_rank_ordinal_with_no_order_is_refused_and_random_and_a_seed_still_are():
    what = "rank(method='ordinal')"
    refused(lambda: frame().with_columns(kpl.col("x").rank("ordinal")), UnsupportedOperation,
            NOT_SORTED.format(what=what))
    refused(lambda: frame().with_columns(kpl.col("x").rank("ordinal").over("g")), UnsupportedOperation,
            NOT_SORTED.format(what=what))
    refused(lambda: kpl.col("x").rank("random"), UnsupportedOperation,
            "rank: method='random' breaks ties at random, and a plan has no row order; use "
            "method='min', 'max', 'dense' or 'average'")
    refused(lambda: kpl.col("x").rank("ordinal", seed=1), UnsupportedOperation,
            "rank: seed= is for method='random', which is not supported")


# ---- a Duration against a timedelta --------------------------------------------------


def test_a_duration_compared_with_a_timedelta_is_compared_with_the_integer_of_the_columns_ticks():
    ops = (
        ("lt", lambda e, v: e < v),
        ("le", lambda e, v: e <= v),
        ("gt", lambda e, v: e > v),
        ("ge", lambda e, v: e >= v),
        ("eq", lambda e, v: e == v),
        ("ne", lambda e, v: e != v),
    )
    for column, _, per_second, _, _ in DURATIONS:
        for op, build in ops:
            lf = frame().with_columns(build(kpl.col(column), datetime.timedelta(seconds=90)).alias("r"))
            assert lf._plan == with_r(Compare(op, c(column), Lit(90 * per_second))), (column, op)
            assert lf.schema["r"] == pa.bool_(), (column, op)
    for column, ticks in (("dms", 1_500), ("d", 1_500_000), ("dns", 1_500_000_000)):
        lf = frame().with_columns((kpl.col(column) >= datetime.timedelta(milliseconds=1500)).alias("r"))
        assert lf._plan == with_r(Compare("ge", c(column), Lit(ticks))), column


def test_a_timedelta_on_the_left_of_a_comparison_reads_as_the_column_on_the_right_with_the_mirror_operator():
    five_seconds = datetime.timedelta(seconds=5)
    for column, _, per_second, _, _ in DURATIONS:
        built = {
            "gt": five_seconds < kpl.col(column),
            "ge": five_seconds <= kpl.col(column),
            "lt": five_seconds > kpl.col(column),
            "le": five_seconds >= kpl.col(column),
            "eq": five_seconds == kpl.col(column),
            "ne": five_seconds != kpl.col(column),
        }
        for op, expr in built.items():
            lf = frame().with_columns(expr.alias("r"))
            assert lf._plan == with_r(Compare(op, c(column), Lit(5 * per_second))), (column, op)


def test_a_negative_and_a_zero_timedelta_are_integers_of_the_column_ticks():
    lf = frame().with_columns((kpl.col("d") > datetime.timedelta(seconds=-5)).alias("r"))
    assert lf._plan == with_r(Compare("gt", c("d"), Lit(-5_000_000)))
    lf = frame().with_columns((kpl.col("dms") >= datetime.timedelta(0)).alias("r"))
    assert lf._plan == with_r(Compare("ge", c("dms"), Lit(0)))
    lf = frame().with_columns((kpl.col("dns") < datetime.timedelta(microseconds=1)).alias("r"))
    assert lf._plan == with_r(Compare("lt", c("dns"), Lit(1_000)))


def test_a_timedelta_that_is_not_a_whole_number_of_ticks_is_refused_by_name():
    micro = datetime.timedelta(microseconds=1)
    half_second = datetime.timedelta(milliseconds=500)
    refused(lambda: frame().with_columns((kpl.col("dms") < micro).alias("r")), UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_ms", ticks="milliseconds", value=micro))
    refused(lambda: frame().with_columns((micro < kpl.col("dms")).alias("r")), UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_ms", ticks="milliseconds", value=micro))
    refused(lambda: frame().with_columns((kpl.col("dsec") == half_second).alias("r")), UnsupportedOperation,
            NOT_WHOLE.format(dtype="duration_s", ticks="seconds", value=half_second))
    # A whole number of the column's ticks is not refused.
    assert frame().with_columns((kpl.col("d") == micro).alias("r")).schema["r"] == pa.bool_()


# ---- a timestamp less a timestamp ----------------------------------------------------


def difference(left, ltype, right, rtype):
    """A timestamp less a timestamp of one unit: each side's int64 ticks
    subtracted, as a duration of the unit (komira/pl/_dt.py)."""
    unit = _dates.timestamp_unit(ltype)
    ticks = Arith("sub", _dates.ticks(left, ltype, unit), _dates.ticks(right, rtype, unit))
    return _dates.as_duration(ticks, unit)


def test_a_timestamp_less_a_timestamp_of_the_same_unit_is_a_duration_of_that_unit():
    lf = frame().with_columns((kpl.col("ts") - kpl.col("prev")).alias("r"))
    assert lf._plan == with_r(difference(c("ts"), "timestamp_us", c("prev"), "timestamp_us"))
    assert lf.schema["r"] == pa.duration("us")
    lf = frame().with_columns((kpl.col("prev") - kpl.col("ts")).alias("r"))
    assert lf._plan == with_r(difference(c("prev"), "timestamp_us", c("ts"), "timestamp_us"))
    assert lf.schema["r"] == pa.duration("us")


def test_a_timestamp_less_its_own_shift_is_a_duration_of_the_unit_in_the_frames_order():
    for column, unit in TIMESTAMPS:
        lf = frame().sort("id").with_columns((kpl.col(column) - kpl.col(column).shift(1)).alias("r"))
        kind = "timestamp_" + unit
        want = difference(c(column), kind, c(win(0)), kind)
        assert lf._plan == sorted_with([(win(0), lag(column, 1))], want), column
        assert lf.schema["r"] == pa.duration(unit), column


def test_timestamps_of_different_units_are_refused_by_the_names_of_the_units():
    for left, right, lunit, runit in (
        ("ts", "tms", "us", "ms"),
        ("tms", "ts", "ms", "us"),
        ("tsec", "tns", "s", "ns"),
    ):
        refused(lambda: frame().with_columns((kpl.col(left) - kpl.col(right)).alias("r")), UnsupportedOperation,
                MIXED_UNITS.format(left=lunit, right=runit))


# ---- refusals ----------------------------------------------------------------------


def test_shift_and_diff_of_a_timestamp_of_an_unsorted_frame_are_refused_by_name():
    refused(lambda: frame().with_columns(kpl.col("ts").shift(1)), UnsupportedOperation,
            NOT_SORTED.format(what="shift(1)"))
    refused(lambda: frame().with_columns(kpl.col("tms").shift(-1)), UnsupportedOperation,
            NOT_SORTED.format(what="shift(-1)"))
    refused(lambda: frame().with_columns(kpl.col("ts").diff()), UnsupportedOperation,
            NOT_SORTED.format(what="diff(1)"))


def test_shift_and_diff_of_a_duration_are_refused_with_the_cast():
    ordered = frame().sort("id")
    refused(lambda: ordered.with_columns(kpl.col("d").shift()), UnsupportedOperation,
            "shift of a column of type duration_us is not supported yet; "
            "cast it to int64, float64, string or a timestamp")
    refused(lambda: ordered.with_columns(kpl.col("dms").diff()), UnsupportedOperation,
            "diff of a column of type duration_ms is not supported yet; cast it to int64, float64 or a timestamp")


def test_collect_hands_the_session_plan_bytes_with_no_sql():
    lf = frame().sort("id").with_columns(
        kpl.col("ts").shift(1).alias("p"),
        kpl.col("ts").diff().alias("d1"),
        kpl.col("x").rank("ordinal").alias("o"),
        (kpl.col("ts") - kpl.col("prev")).alias("gap"),
    )
    SESSION.ran.clear()
    lf.collect()
    (plan,) = SESSION.ran
    for word in (b"SELECT", b"OVER"):
        assert word not in plan, word


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_timestamp_windows: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()

"""`Series.between` of the pandas-shaped frame (komira/_series.py) with no
libkomira: a frame over a Parquet scan whose schema is made here, on a session
stand-in that records the plan bytes it is given. Checked:

- the plan: `s.between(left, right, inclusive=...)` is the two comparisons
  pandas defines it by, joined by `&`, for each of "both" (the default),
  "neither", "left" and "right": the same plan as `(s >= left) & (s <= right)`
  and its three variants, as a filter and as an assigned column;
- the types the comparisons are made in: an integer column between float
  bounds, a float column between integer bounds, an int32 column between
  integer literals, each the plan of the hand-written comparisons;
- bounds that are Series of the same frame, and the range join pandas spells
  as `merge(how="cross")` then `between` of the merged columns: the plan of
  the hand-written comparisons over the cross merge;
- the answer is a boolean Series;
- every refusal, by type and full message: an `inclusive` outside pandas'
  four (polars' "none", a bool, None), a bound of another frame, and a bound
  that is not a literal or a Series;
- `between` is in no refusal table;
- the frame reaches the session only as plan bytes, at its terminal, with no
  SQL text.

    test_frame_between.py
"""

import os
import sys
import tempfile

from komira import _ops, _refusals
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Field
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_between_readings.parquet")
PATH_B = os.path.join(tempfile.gettempdir(), "frame_between_bands.parquet")
FIELDS = (("id", "int64"), ("reading", "int64"), ("level", "float64"), ("small", "int32"), ("name", "string"))
BANDS = (("id", "int64"), ("band", "string"), ("lo", "int64"), ("hi", "int64"))


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan, progress=None):
        self.calls.append(("plan_stream", plan))
        return "result"


def _frame(stub, path, fields):
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in fields])
    sources = {path: parquet_source(path, schema.SerializeToString())}
    return DataFrame._new(stub, _ops.scan(path, "parquet", tuple(Field(n, t) for n, t in fields)), sources)


def frames():
    """(readings, bands): two frames of one session stand-in."""
    stub = Stub()
    return _frame(stub, PATH, FIELDS), _frame(stub, PATH_B, BANDS)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


# The two comparisons of each `inclusive`, as pandas defines between.
_INCLUSIVE = {
    "both": (lambda s, lo: s >= lo, lambda s, hi: s <= hi),
    "neither": (lambda s, lo: s > lo, lambda s, hi: s < hi),
    "left": (lambda s, lo: s >= lo, lambda s, hi: s < hi),
    "right": (lambda s, lo: s > lo, lambda s, hi: s <= hi),
}


def by_hand(s, lo, hi, inclusive="both"):
    low, high = _INCLUSIVE[inclusive]
    return low(s, lo) & high(s, hi)


# --- the plan -----------------------------------------------------------------


def test_between_is_the_two_comparisons_of_each_inclusive_as_a_filter():
    df, _ = frames()
    s = df["reading"]
    assert df[s.between(10, 25)]._plan == df[by_hand(s, 10, 25)]._plan
    for inclusive in _INCLUSIVE:
        got = df[s.between(10, 25, inclusive=inclusive)]
        assert got._plan == df[by_hand(s, 10, 25, inclusive)]._plan, inclusive
        assert got.columns == [n for n, _ in FIELDS]


def test_between_as_an_assigned_column_is_a_boolean_column():
    df, _ = frames()
    got = df.assign(inside=df["reading"].between(10, 25, inclusive="left"))
    assert got._plan == df.assign(inside=by_hand(df["reading"], 10, 25, "left"))._plan
    assert got["inside"].dtype == "bool"
    assert df["reading"].between(1, 2).dtype == "bool"


def test_between_compares_in_the_types_the_comparisons_use():
    df, _ = frames()
    for column, lo, hi in (("reading", 9.5, 19.5), ("level", 1, 3), ("small", 1, 5), ("name", "a", "m")):
        s = df[column]
        assert df[s.between(lo, hi)]._plan == df[by_hand(s, lo, hi)]._plan, column


def test_between_takes_bounds_that_are_series_of_the_same_frame():
    df, _ = frames()
    s = df["reading"]
    got = df[s.between(df["id"], df["level"], inclusive="right")]
    assert got._plan == df[by_hand(s, df["id"], df["level"], "right")]._plan


def test_range_join_is_a_filter_over_the_cross_merge():
    readings, bands = frames()
    m = readings.merge(bands, how="cross")
    got = m[m["reading"].between(m["lo"], m["hi"])]
    assert got._plan == m[(m["reading"] >= m["lo"]) & (m["reading"] <= m["hi"])]._plan
    assert got.columns == ["id_x", "reading", "level", "small", "name", "id_y", "band", "lo", "hi"]


# --- refusals -----------------------------------------------------------------


def test_between_refuses_an_inclusive_outside_pandas_four():
    df, _ = frames()
    for inclusive in ("none", "all", True, None, ["both"]):
        refuses(
            lambda inclusive=inclusive: df["reading"].between(1, 2, inclusive=inclusive),
            ValueError,
            f"between: inclusive must be one of 'both', 'neither', 'left', 'right', not {inclusive!r}",
        )


def test_between_refuses_a_bound_of_another_frame():
    readings, bands = frames()
    message = (
        "this Series belongs to another frame, and a komira frame has no index to align two frames by: "
        'take the column from the frame you use it with, or pass a function, as in assign(name=lambda d: d["column"])'
    )
    refuses(lambda: readings["reading"].between(bands["lo"], 5), UnsupportedOperation, message)
    refuses(lambda: readings["reading"].between(1, bands["hi"]), UnsupportedOperation, message)


def test_between_refuses_a_bound_that_is_no_literal_or_series():
    df, _ = frames()
    refuses(
        lambda: df["reading"].between([1], 5),
        TypeError,
        "a komira Series takes a literal (None, bool, int, float, str, bytes, Decimal, date, datetime, time or "
        "timedelta) or a Series of the same frame, not a list",
    )


def test_between_is_in_no_refusal_table():
    assert _refusals.refused(_refusals.SERIES, "between") is None
    assert _refusals.refused(_refusals.FRAME, "between") is None


# --- the terminal ---------------------------------------------------------------


def test_the_frame_reaches_the_session_as_plan_bytes_with_no_sql_text():
    readings, bands = frames()
    m = readings.merge(bands, how="cross")
    assert m[m["reading"].between(m["lo"], m["hi"])].materialize() == "result"
    stub = readings._session
    assert [kind for kind, _ in stub.calls] == ["plan_stream"]
    plan = stub.calls[0][1]
    envelope = pb.WirePlanEnvelope()
    envelope.ParseFromString(plan)
    for word in (b"SELECT", b"BETWEEN", b"JOIN", b"WHERE"):
        assert word not in plan, word


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame_between: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    sys.exit(main())

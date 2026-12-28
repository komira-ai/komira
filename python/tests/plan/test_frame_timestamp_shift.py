"""`shift` and `diff` of a timestamp column, and of a group's column, of the
pandas-shaped DataFrame (komira/_windows.py, komira/_series.py,
komira/_groupby.py) with no libkomira: a frame over a Parquet scan whose
schema is made here, on a session stand-in that records the plan bytes it is
given. Checked:

- `Series.shift(n)` of a timestamp column of each unit (`timestamp`,
  `timestamp_s`, `timestamp_ms`, `timestamp_us`, `timestamp_ns`): a LAG (a LEAD
  when negative) in the frame's sort order that keeps the column's type;
  `shift(0)` is the column;
- `Series.diff(n)` of a timestamp column: the column less that window, a
  duration of the column's unit (`duration_us` for `timestamp` and
  `timestamp_us`, `duration_s`, `duration_ms`, `duration_ns`), with no cast to
  float64; `pct_change` of a timestamp stays refused, for it needs a number;
- the wire: the window carries the column's type, and the difference is a
  nullable duration of the unit;
- `GroupBy.shift(n)` and `GroupBy.diff(n)` of a selected column: the window
  partitioned by the keys, in the frame's sort order, the value missing where
  a key is under `dropna=True` (and no mask under `dropna=False`), over an
  int64, float64, string or timestamp column for shift and a number or a
  timestamp for diff;
- every refusal by its class and its full message: an unsorted frame, a type
  the window does not read (a duration, an int32), a GroupBy of several
  columns, a stale GroupBy, and the keyword arguments of `shift`;
- the verbs run nothing and reach the session only as plan bytes.

    test_frame_timestamp_shift.py
"""

import os
import sys
import tempfile

from komira import _dates, _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, Cast, ColRef, Field, Lit, Project, Sort, SortKey, Unary, When, WindowExpr
from komira._plan import encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, member, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_timestamp_shift_test_input.parquet")
FIELDS = (
    ("a", "int64"),
    ("b", "int64"),
    ("n", "int32"),
    ("x", "float64"),
    ("s", "string"),
    ("t0", "timestamp"),
    ("tsec", "timestamp_s"),
    ("tms", "timestamp_ms"),
    ("ts", "timestamp_us"),
    ("tns", "timestamp_ns"),
    ("d", "duration_us"),
)
COLS = tuple(name for name, _ in FIELDS)
SCAN = _ops.scan(PATH, "parquet", tuple(Field(name, dtype) for name, dtype in FIELDS))
BY_X = (SortKey("x"),)

# Each timestamp column, and the duration its difference is.
TIMESTAMPS = (
    ("t0", "timestamp", "duration_us"),
    ("tsec", "timestamp_s", "duration_s"),
    ("tms", "timestamp_ms", "duration_ms"),
    ("ts", "timestamp_us", "duration_us"),
    ("tns", "timestamp_ns", "duration_ns"),
)

NOT_SORTED = (
    "{verb} runs in row order, and this frame is not sorted, so its rows have no order: "
    'sort it first, as df.sort_values("column")'
)
NEEDS_NUMBER = "{verb} needs a numeric column, and the column {column!r} is {dtype}"
NOT_READ = (
    "{verb} reads the column {column!r} of type {dtype}, and the window reads int64, float64, string and "
    'timestamp columns: assign it as one of those first, as df.assign({column}=df["{column}"].astype("int64"))'
)
ONE_COLUMN = (
    '{verb} of a GroupBy gives one value per row, as a Series of one column: '
    'select the column first, as df.groupby(...)["column"].{verb}'
)
STALE_GROUPBY = (
    'this GroupBy was made before df["name"] = ... replaced the frame\'s columns: group the frame again'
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


def w(i):
    return ColRef(f"_w{i}")


def stamp_diff(column, dtype, before):
    """A timestamp column less `before` (its window, or itself), as a
    timestamp less a timestamp gives it: each side's int64 ticks subtracted,
    as a duration of the unit."""
    unit = _dates.timestamp_unit(dtype)
    ticks = Arith("sub", _dates.ticks(ColRef(column), dtype, unit), _dates.ticks(before, dtype, unit))
    return _dates.as_duration(ticks, unit)


def assigned(wins, items, keys=BY_X):
    """The sorted frame with `items` assigned over the projection that keeps
    the columns and appends one column per window."""
    kept = tuple((c, ColRef(c)) for c in COLS)
    inner = Project(SCAN, kept + tuple((f"_w{i}", win) for i, win in enumerate(wins)))
    out = kept + tuple(items.items())
    return Sort(Project(inner, out), keys)


def lag(column, n, partition=(), keys=BY_X):
    return WindowExpr("lag", column, offset=n, partition_by=partition, order_by=keys)


def lead(column, n, partition=(), keys=BY_X):
    return WindowExpr("lead", column, offset=n, partition_by=partition, order_by=keys)


def not_null(*columns):
    return _ops.and_all(tuple(Unary("is_not_null", ColRef(c)) for c in columns))


def missing_key(keys, node, dtype):
    """`node`, missing where a key of `keys` is, a CASE of the type `dtype`."""
    null = Lit(None) if dtype in ("int64", "float64") else Cast(Lit(None), None, arrow=dtype)
    return When(((not_null(*keys), node),), null)


def partitions(plan):
    """The partition-by nodes of an encoded plan, the lowest first."""
    nodes, p = [], plan
    while True:
        kind = p.WhichOneof("node")
        if kind == "partition_by":
            nodes.append(p.partition_by)
            p = p.partition_by.child
        elif kind in ("project", "sort", "filter"):
            p = getattr(p, kind).child
        else:
            return nodes[::-1]


# --- Series.shift of a timestamp -------------------------------------------------------------


def test_shift_of_a_timestamp_column_is_a_lag_window_that_keeps_the_unit():
    df = Env().df.sort_values("x")
    for column, dtype, _ in TIMESTAMPS:
        for n in (1, 3):
            series = df[column].shift(n)
            got = df.assign(r=series)
            assert got._plan == assigned((lag(column, n),), {"r": w(0)}), (column, n)
            assert series.dtype == dtype and got.dtypes["r"] == dtype, (column, n)
        assert df[column].shift().dtype == dtype


def test_shift_of_a_negative_period_of_a_timestamp_is_a_lead_window_that_keeps_the_unit():
    df = Env().df.sort_values("x")
    for column, dtype, _ in TIMESTAMPS:
        got = df.assign(r=df[column].shift(-2))
        assert got._plan == assigned((lead(column, 2),), {"r": w(0)}), column
        assert got.dtypes["r"] == dtype, column


def test_shift_of_zero_of_a_timestamp_is_the_column_itself():
    df = Env().df.sort_values("x")
    assert df.assign(r=df["ts"].shift(0))._plan == df.assign(r=df["ts"])._plan
    assert df["tms"].shift(0).dtype == "timestamp_ms"


def test_a_timestamp_shift_reads_the_order_of_a_frame_sorted_by_the_timestamp_itself():
    df = Env().df.sort_values(["ts", "a"], ascending=[False, True])
    keys = (SortKey("ts", descending=True), SortKey("a"))
    got = df.assign(r=df["ts"].shift(1))
    assert got._plan == assigned((lag("ts", 1, keys=keys),), {"r": w(0)}, keys)


# --- Series.diff of a timestamp --------------------------------------------------------------


def test_diff_of_a_timestamp_column_is_the_column_less_its_shift_as_a_duration_of_the_unit():
    df = Env().df.sort_values("x")
    for column, dtype, duration in TIMESTAMPS:
        for n, win in ((1, lag(column, 1)), (2, lag(column, 2)), (-1, lead(column, 1))):
            series = df[column].diff(n)
            got = df.assign(r=series)
            assert got._plan == assigned((win,), {"r": stamp_diff(column, dtype, w(0))}), (column, n)
            assert series.dtype == duration and got.dtypes["r"] == duration, (column, n)
        assert df.assign(r=df[column].diff())._plan == df.assign(r=df[column].diff(1))._plan


def test_diff_of_zero_rows_of_a_timestamp_is_a_zero_duration_of_the_unit():
    df = Env().df.sort_values("x")
    got = df.assign(r=df["tms"].diff(0))
    zero = stamp_diff("tms", "timestamp_ms", ColRef("tms"))
    assert got._plan == _ops.with_columns(df._plan, (("r", zero),))
    assert got.dtypes["r"] == "duration_ms"


def test_a_timestamp_less_its_own_shift_is_its_diff():
    df = Env().df.sort_values("x")
    for column, _, duration in TIMESTAMPS:
        got = df.assign(r=df[column] - df[column].shift(1))
        assert got._plan == df.assign(r=df[column].diff())._plan, column
        assert got.dtypes["r"] == duration, column


def test_a_timestamp_shift_and_diff_reach_the_wire_with_the_column_type_and_a_nullable_duration():
    env = Env()
    df = env.df.sort_values("x")
    got = df.assign(back=df["tms"].shift(2), step=df["tms"].diff(), step_us=df["ts"].diff())
    root = encode_plan(got._plan, env.sources).plan
    assert root.WhichOneof("node") == "sort"
    back, step, step_us = partitions(root)
    for node, column, offset in ((back, "tms", 2), (step, "tms", 1), (step_us, "ts", 1)):
        assert list(node.partition_keys) == [] and list(node.order_keys) == ["x"]
        (e,) = node.partition_exprs
        assert (e.func, e.column, e.offset) == (member("PF_", "lag"), column, offset)
    types = {f.name: f for f in root.output_schema.fields}
    assert types["back"].arrow_type_id == arrow_id("timestamp_ms") and types["back"].nullable
    assert types["step"].arrow_type_id == arrow_id("duration_ms") and types["step"].nullable
    assert types["step_us"].arrow_type_id == arrow_id("duration_us") and types["step_us"].nullable


# --- GroupBy.shift ---------------------------------------------------------------------------


def test_groupby_shift_is_a_lag_window_per_group_in_the_frame_order_missing_where_the_key_is():
    df = Env().df.sort_values("x")
    for column, dtype in (("b", "int64"), ("x", "float64"), ("s", "string"), ("ts", "timestamp_us"),
                          ("tms", "timestamp_ms")):
        for n, win in ((1, lag(column, 1, ("a",))), (2, lag(column, 2, ("a",))), (-1, lead(column, 1, ("a",)))):
            series = df.groupby("a")[column].shift(n)
            got = df.assign(r=series)
            assert got._plan == assigned((win,), {"r": missing_key(("a",), w(0), dtype)}), (column, n)
            assert series.dtype == dtype and got.dtypes["r"] == dtype, (column, n)
        # periods defaults to 1.
        assert df.assign(r=df.groupby("a")[column].shift())._plan == df.assign(
            r=df.groupby("a")[column].shift(1))._plan


def test_groupby_shift_of_two_keys_partitions_by_both_and_masks_a_missing_value_of_either():
    df = Env().df.sort_values("x")
    got = df.assign(r=df.groupby(["a", "s"])["ts"].shift(1))
    win = lag("ts", 1, ("a", "s"))
    assert got._plan == assigned((win,), {"r": missing_key(("a", "s"), w(0), "timestamp_us")})


def test_groupby_shift_under_dropna_false_keeps_the_group_of_a_missing_key_with_no_mask():
    df = Env().df.sort_values("x")
    got = df.assign(r=df.groupby("a", dropna=False)["ts"].shift(1))
    assert got._plan == assigned((lag("ts", 1, ("a",)),), {"r": w(0)})


def test_groupby_shift_of_a_group_reaches_the_wire_as_a_partitioned_lag_of_the_column_type():
    env = Env()
    df = env.df.sort_values("x")
    got = df.assign(r=df.groupby("a")["ts"].shift(2))
    root = encode_plan(got._plan, env.sources).plan
    (node,) = partitions(root)
    assert list(node.partition_keys) == ["a"] and list(node.order_keys) == ["x"]
    (e,) = node.partition_exprs
    assert (e.func, e.column, e.offset) == (member("PF_", "lag"), "ts", 2)
    types = {f.name: f for f in root.output_schema.fields}
    assert types["r"].arrow_type_id == arrow_id("timestamp_us") and types["r"].nullable


# --- GroupBy.diff ----------------------------------------------------------------------------


def test_groupby_diff_of_a_number_is_the_column_less_its_group_lag_in_the_type_of_series_diff():
    df = Env().df.sort_values("x")
    for n, win in ((1, lag("b", 1, ("a",))), (2, lag("b", 2, ("a",))), (-1, lead("b", 1, ("a",)))):
        series = df.groupby("a")["b"].diff(n)
        node = missing_key(("a",), Cast(Arith("sub", ColRef("b"), w(0)), "float64"), "float64")
        assert df.assign(r=series)._plan == assigned((win,), {"r": node}), n
        assert series.dtype == "float64", n
    floats = df.groupby("a")["x"].diff()
    node = missing_key(("a",), Arith("sub", ColRef("x"), w(0)), "float64")
    assert df.assign(r=floats)._plan == assigned((lag("x", 1, ("a",)),), {"r": node})
    assert floats.dtype == "float64"
    assert df.assign(r=df.groupby("a")["b"].diff())._plan == df.assign(r=df.groupby("a")["b"].diff(1))._plan


def test_groupby_diff_of_a_timestamp_is_a_duration_of_the_unit_per_group():
    df = Env().df.sort_values("x")
    for column, dtype, duration in TIMESTAMPS:
        series = df.groupby("a")[column].diff()
        node = missing_key(("a",), stamp_diff(column, dtype, w(0)), duration)
        assert df.assign(r=series)._plan == assigned((lag(column, 1, ("a",)),), {"r": node}), column
        assert series.dtype == duration, column
    back = df.groupby("a")["ts"].diff(-2)
    node = missing_key(("a",), stamp_diff("ts", "timestamp_us", w(0)), "duration_us")
    assert df.assign(r=back)._plan == assigned((lead("ts", 2, ("a",)),), {"r": node})


def test_groupby_diff_under_dropna_false_has_no_mask_and_reads_the_group_of_a_missing_key():
    df = Env().df.sort_values("x")
    got = df.assign(r=df.groupby("a", dropna=False)["ts"].diff())
    assert got._plan == assigned((lag("ts", 1, ("a",)),), {"r": stamp_diff("ts", "timestamp_us", w(0))})
    assert got.dtypes["r"] == "duration_us"


# --- refusals --------------------------------------------------------------------------------


def test_shift_and_diff_of_a_timestamp_of_an_unsorted_frame_are_refused_by_name():
    df = Env().df
    for verb, call in (
        ("shift(1)", lambda: df["ts"].shift(1)),
        ("shift(-2)", lambda: df["tms"].shift(-2)),
        ("shift(0)", lambda: df["ts"].shift(0)),
        ("diff(1)", lambda: df["ts"].diff()),
        ("shift(1)", lambda: df.groupby("a")["ts"].shift()),
        ("shift(0)", lambda: df.groupby("a")["b"].shift(0)),
        ("diff(1)", lambda: df.groupby("a")["ts"].diff()),
        ("diff(2)", lambda: df.groupby("a")["b"].diff(2)),
    ):
        refuses(call, UnsupportedOperation, NOT_SORTED.format(verb=verb))
    dropped = df.sort_values("x")[["a", "b", "ts"]]
    refuses(lambda: dropped["ts"].shift(), UnsupportedOperation, NOT_SORTED.format(verb="shift(1)"))
    refuses(lambda: dropped.groupby("a")["ts"].diff(), UnsupportedOperation, NOT_SORTED.format(verb="diff(1)"))


def test_pct_change_of_a_timestamp_is_refused_because_it_needs_a_number():
    df = Env().df.sort_values("x")
    for column, dtype, _ in TIMESTAMPS:
        refuses(lambda: df[column].pct_change(), UnsupportedOperation,
                NEEDS_NUMBER.format(verb="pct_change(1)", column=column, dtype=dtype))


def test_shift_and_diff_of_a_duration_or_a_narrow_int_are_refused_with_the_types_the_window_reads():
    df = Env().df.sort_values("x")
    refuses(lambda: df["d"].shift(), UnsupportedOperation, NOT_READ.format(verb="shift(1)", column="d", dtype="duration_us"))
    refuses(lambda: df["n"].shift(), UnsupportedOperation, NOT_READ.format(verb="shift(1)", column="n", dtype="int32"))
    refuses(lambda: df.groupby("a")["d"].shift(2), UnsupportedOperation,
            NOT_READ.format(verb="shift(2)", column="d", dtype="duration_us"))
    refuses(lambda: df.groupby("a")["n"].shift(), UnsupportedOperation,
            NOT_READ.format(verb="shift(1)", column="n", dtype="int32"))
    refuses(lambda: df.groupby("a")["s"].diff(), UnsupportedOperation,
            NEEDS_NUMBER.format(verb="diff(1)", column="s", dtype="string"))


def test_a_groupby_shift_or_diff_needs_one_selected_column_of_a_frame_that_was_not_replaced():
    df = Env().df.sort_values("x")
    gb = df.groupby("a")
    for verb in ("shift", "diff"):
        refuses(lambda: getattr(gb, verb)(), UnsupportedOperation, ONE_COLUMN.format(verb=f"{verb}()"))
        refuses(lambda: getattr(gb[["b", "ts"]], verb)(), UnsupportedOperation, ONE_COLUMN.format(verb=f"{verb}()"))
        refuses(lambda: getattr(gb[["b"]], verb)(), UnsupportedOperation, ONE_COLUMN.format(verb=f"{verb}()"))
    old = df.groupby("a")["b"]
    df["z"] = 1
    refuses(lambda: old.shift(), UnsupportedOperation, STALE_GROUPBY)
    refuses(lambda: old.diff(), UnsupportedOperation, STALE_GROUPBY)
    assert df.groupby("a")["b"].shift().dtype == "int64"


def test_groupby_shift_and_diff_refuse_a_periods_that_is_not_an_int():
    gb = Env().df.sort_values("x").groupby("a")["b"]
    for verb in ("shift", "diff"):
        for bad, name in (("1", "str"), (1.0, "float"), (True, "bool"), (None, "NoneType")):
            refuses(lambda: getattr(gb, verb)(bad), TypeError,
                    f"{verb}() periods must be an int, the number of rows, not a {name}")


def test_groupby_shift_refuses_the_arguments_pandas_has_and_komira_does_not_build_by_name():
    gb = Env().df.sort_values("x").groupby("a")["b"]
    refuses(lambda: gb.shift(1, freq="D"), UnsupportedOperation,
            "shift(freq='D') moves a time index, which komira frames do not have: leave freq=None")
    refuses(lambda: gb.shift(1, fill_value=0), UnsupportedOperation,
            "shift(fill_value=0) is not supported: a row with no row to read is missing, "
            "leave fill_value at its default")
    refuses(lambda: gb.shift(1, suffix="_p"), UnsupportedOperation,
            "shift(suffix='_p') names the columns of a frame shifted by several periods; "
            "a Series shifts once: leave suffix=None")
    refuses(lambda: gb.shift(1, axis=1), UnsupportedOperation,
            "shift(axis=1) runs along a row, and a Series has one column: use axis=0")
    # The defaults are accepted, written out.
    assert gb.shift(1, freq=None, axis=0, fill_value=None, suffix=None).dtype == "int64"
    assert gb.shift(1, axis="index").dtype == "int64"


def test_the_verbs_run_nothing_and_reach_the_session_only_as_plan_bytes():
    env = Env()
    df = env.df.sort_values("x")
    got = df.assign(p=df["ts"].shift(), d=df["ts"].diff(), g=df.groupby("a")["ts"].shift(), h=df.groupby("a")["ts"].diff())
    assert env.stub.calls == []
    got.materialize()
    assert env.stub.calls == [("plan_stream", encode_plan(got._plan, env.sources).SerializeToString())]


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame timestamp shift: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

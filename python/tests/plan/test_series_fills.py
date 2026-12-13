"""`ffill`, `bfill` and `interpolate` of a column of a sorted pandas-shaped
DataFrame (komira/_fills.py, komira/_windows.py) with no libkomira: a frame
over a Parquet scan whose schema is made here. Checked:

- the plan `ffill` and `bfill` build, by equality with a hand-built tree: a
  count window of the column (running forward, or from the row to the end) in
  the frame's sort order, then, in a projection of its own over that one, the
  first (or last) value of the column over the rows that share the count;
- `interpolate`: the windows of its two layers (row number and the two counts;
  then the value and row number that close each run), a third layer under
  them for a column that is not float64, and the CASE over them;
- the answer types: ffill and bfill keep int64, float64 and string,
  interpolate is float64;
- windows that read earlier windows and one-layer windows, together: a
  `cumsum` beside an `ffill` in one assign;
- every refusal by its class and its full message.

    test_series_fills.py
"""

import os
import sys
import tempfile

from komira import _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, Cast, ColRef, Compare, Field, Frame, Lit, Project, Sort, SortKey, Unary, When
from komira._ops import WindowExpr
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "series_fills_test_input.parquet")
FIELDS = (("a", "int64"), ("b", "int64"), ("n", "int32"), ("x", "float64"), ("s", "string"), ("ok", "bool"))
COLS = tuple(name for name, _ in FIELDS)
SCAN = _ops.scan(PATH, "parquet", tuple(Field(name, dtype) for name, dtype in FIELDS))
BY_A = (SortKey("a"),)
FORWARD = Frame("rows", "unbounded_preceding", "current_row")
TO_END = Frame("rows", "current_row", "unbounded_following")
WHOLE = Frame("rows", "unbounded_preceding", "unbounded_following")

NOT_SORTED = (
    "{verb} runs in row order, and this frame is not sorted, so its rows have no order: "
    'sort it first, as df.sort_values("column")'
)
EXPRESSION = (
    "{verb} takes a column of the frame, and this Series is an expression: "
    'assign it as a column first, as df.assign(x=...), then take df["x"]'
)
NOT_READ = (
    "{verb} reads the column {column!r} of type {dtype}, and the window reads int64, float64 and "
    'string columns: assign it as one of those first, as df.assign({column}=df["{column}"].astype("int64"))'
)


class Stub:
    def _plan_stream(self, plan, progress=None):
        raise AssertionError("a Series verb ran a query")


def frame():
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
    return DataFrame._new(Stub(), SCAN, {PATH: parquet_source(PATH, schema.SerializeToString())})


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def kept(columns):
    return tuple((c, ColRef(c)) for c in columns)


def layers(plan):
    """The column names of each projection of `plan` under its sort, the
    lowest first, down to the scan."""
    names = []
    while not isinstance(plan, _ops.Scan):
        if isinstance(plan, Project):
            names.append([name for name, _ in plan.items])
        plan = plan.child
    return names[::-1]


# --- ffill and bfill ----------------------------------------------------------------------------


def test_ffill_counts_the_values_so_far_and_takes_the_first_value_of_each_count():
    df = frame().sort_values("a")
    for column, dtype in (("b", "int64"), ("x", "float64"), ("s", "string")):
        series = df[column].ffill()
        got = df.assign(r=series)
        count = WindowExpr("count", column, order_by=BY_A, frame=FORWARD)
        first = WindowExpr("first_value", column, partition_by=("_w0",), order_by=BY_A, frame=WHOLE)
        one = Project(SCAN, kept(COLS) + (("_w0", count),))
        two = Project(one, kept(COLS + ("_w0",)) + (("_w1", first),))
        assert got._plan == Sort(Project(two, kept(COLS) + (("r", ColRef("_w1")),)), BY_A), column
        assert series.dtype == dtype and got.dtypes["r"] == dtype, column


def test_bfill_counts_the_values_from_the_row_on_and_takes_the_last_value_of_each_count():
    df = frame().sort_values("a")
    got = df.assign(r=df["b"].bfill())
    count = WindowExpr("count", "b", order_by=BY_A, frame=TO_END)
    last = WindowExpr("last_value", "b", partition_by=("_w0",), order_by=BY_A, frame=WHOLE)
    one = Project(SCAN, kept(COLS) + (("_w0", count),))
    two = Project(one, kept(COLS + ("_w0",)) + (("_w1", last),))
    assert got._plan == Sort(Project(two, kept(COLS) + (("r", ColRef("_w1")),)), BY_A)


def test_a_one_layer_window_beside_a_two_layer_one_gives_each_layer_its_projection():
    df = frame().sort_values("a")
    got = df.assign(r=df["b"].ffill(), c=df["b"].cumsum())
    assert layers(got._plan) == [
        list(COLS) + ["_w0", "_w2"],
        list(COLS) + ["_w0", "_w2", "_w1"],
        list(COLS) + ["r", "c"],
    ]


def test_a_series_reading_a_filled_series_reads_its_windows():
    df = frame().sort_values("a")
    out = df["b"].ffill() + 1
    assert out.dtype == "int64"
    assert len(out._windows) == 2
    kept_rows = df[df["b"].ffill() > 1]
    assert kept_rows.columns == list(COLS)


def test_ffill_and_bfill_refuse_what_they_do_not_build():
    df = frame().sort_values("a")
    for verb in ("ffill", "bfill"):
        method = getattr(df["b"], verb)
        refuses(
            lambda: method(limit=1),
            UnsupportedOperation,
            f"{verb}(limit=1) is not supported: fill every missing value, leave limit=None",
        )
        refuses(
            lambda: method(limit_area="inside"),
            UnsupportedOperation,
            f"{verb}(limit_area='inside') is not supported: leave limit_area=None",
        )
        refuses(
            lambda: method(inplace=True),
            UnsupportedOperation,
            f"{verb}(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
            f"assign the result, as df.assign(x=s.{verb}(cond))",
        )
        refuses(
            lambda: method(axis=1),
            UnsupportedOperation,
            f"{verb}(axis=...) is not supported: a Series has one axis and no index levels",
        )
        refuses(lambda: getattr(frame()["b"], verb)(), UnsupportedOperation, NOT_SORTED.format(verb=f"{verb}()"))
        refuses(
            lambda: getattr(df["b"] + 1, verb)(),
            UnsupportedOperation,
            EXPRESSION.format(verb=f"{verb}()"),
        )
        refuses(
            lambda: getattr(df["n"], verb)(),
            UnsupportedOperation,
            NOT_READ.format(verb=f"{verb}()", column="n", dtype="int32"),
        )


def test_the_dataframe_forms_stay_refused_with_the_column_form():
    df = frame().sort_values("a")
    for name in ("ffill", "bfill", "interpolate"):
        e = raised(lambda: getattr(df, name))
        assert type(e) is AttributeError and e.name == name
        assert e.args[0] == (
            f'DataFrame.{name}() of every column is not supported yet: take one column, as df["column"].{name}()'
        )


# --- interpolate ----------------------------------------------------------------------------------


def line(names, x):
    rn, gf, gb, pv, pp, nv, np_ = names
    ref = ColRef

    def f(name):
        return Cast(ref(name), "float64")

    return When(
        (
            (Unary("is_not_null", ref(x)), ref(x)),
            (Compare("eq", ref(gf), Lit(0)), Lit(None)),
            (Compare("eq", ref(gb), Lit(0)), ref(pv)),
        ),
        Arith(
            "add",
            ref(pv),
            Arith(
                "div",
                Arith("mul", Arith("sub", ref(nv), ref(pv)), Arith("sub", f(rn), f(pp))),
                Arith("sub", f(np_), f(pp)),
            ),
        ),
    )


def test_interpolate_of_a_float64_column_is_two_layers_of_windows():
    df = frame().sort_values("a")
    series = df["x"].interpolate()
    names = [name for name, _ in series._windows]
    assert len(names) == 7
    rn, gf, gb, pv, pp, nv, np_ = names
    wins = dict(series._windows)
    assert wins[rn] == WindowExpr("row_number", None, order_by=BY_A)
    assert wins[gf] == WindowExpr("count", "x", order_by=BY_A, frame=FORWARD)
    assert wins[gb] == WindowExpr("count", "x", order_by=BY_A, frame=TO_END)
    assert wins[pv] == WindowExpr("max", "x", partition_by=(gf,))
    assert wins[pp] == WindowExpr("min", rn, partition_by=(gf,))
    assert wins[nv] == WindowExpr("max", "x", partition_by=(gb,))
    assert wins[np_] == WindowExpr("max", rn, partition_by=(gb,))
    assert series._node == line(names, "x")
    assert series.dtype == "float64"
    got = df.assign(r=series)
    assert layers(got._plan) == [
        list(COLS) + ["_w0", "_w1", "_w2"],
        list(COLS) + ["_w0", "_w1", "_w2", "_w3", "_w4", "_w5", "_w6"],
        list(COLS) + ["r"],
    ]
    assert got.dtypes["r"] == "float64"


def test_interpolate_of_another_number_column_projects_it_as_float64_first():
    df = frame().sort_values("a")
    for column in ("b", "n"):
        series = df[column].interpolate()
        names = [name for name, _ in series._windows]
        assert len(names) == 8
        xs, rest = names[0], names[1:]
        assert dict(series._windows)[xs] == Cast(ColRef(column), "float64")
        assert series._node == line(rest, xs)
        assert series.dtype == "float64"
        got = df.assign(r=series)
        assert len(layers(got._plan)) == 4 and got.dtypes["r"] == "float64"


def test_interpolate_refuses_what_it_does_not_build():
    df = frame().sort_values("a")
    refuses(
        lambda: df["s"].interpolate(),
        UnsupportedOperation,
        "interpolate() needs a numeric column, and the column 's' is string",
    )
    refuses(
        lambda: df["x"].interpolate(method="time"),
        UnsupportedOperation,
        "interpolate(method='time') is not supported: only method='linear' is built",
    )
    for name, value in (("limit", 2), ("limit_area", "inside"), ("limit_direction", "both"), ("downcast", "infer")):
        refuses(
            lambda: df["x"].interpolate(**{name: value}),
            UnsupportedOperation,
            f"interpolate({name}={value!r}) is not supported: leave it at its default",
        )
    refuses(
        lambda: df["x"].interpolate(order=2),
        UnsupportedOperation,
        "interpolate(order=2) is not supported: leave it at its default",
    )
    refuses(
        lambda: df["x"].interpolate(inplace=True),
        UnsupportedOperation,
        "interpolate(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
        "assign the result, as df.assign(x=s.interpolate(cond))",
    )
    refuses(
        lambda: frame()["x"].interpolate(),
        UnsupportedOperation,
        NOT_SORTED.format(verb="interpolate()"),
    )
    refuses(
        lambda: (df["x"] + 1).interpolate(),
        UnsupportedOperation,
        EXPRESSION.format(verb="interpolate()"),
    )
    assert df["x"].interpolate(limit_direction="forward")._node == df["x"].interpolate()._node


def test_the_verbs_run_nothing():
    df = frame().sort_values("a")
    df.assign(f=df["b"].ffill(), g=df["b"].bfill(), i=df["x"].interpolate())


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series fills: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

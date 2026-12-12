"""`rank` with method "average", "max" and "first", and `pct=True`, of the
pandas-shaped DataFrame and its GroupBy (komira/_windows.py,
komira/_series.py, komira/_groupby.py) with no libkomira: a frame over a
Parquet scan whose schema is made here, on a session stand-in that records the
plan bytes it is given. Checked:

- pandas' default `rank()` is method "average" and builds;
- "max" and "average" rank by the value alone (the frame's sort is not their
  order), hold the window that is the minimum rank and a second that counts
  the rows of equal value, answer float64, and an average divides a sum by 2;
- "first" is ROW_NUMBER ordered by the value (direction and NULL placement as
  the other methods) and then by the frame's sort order, so ties are broken
  as they appear; on a frame that is not sorted it is refused, with the
  message that says to sort the frame first;
- `pct=True` of each method divides by a count (the values for
  na_option="keep", every row for "top" and "bottom"), answers float64, and
  `pct=False` is the plan it was;
- a GroupBy's rank partitions every window by the keys and is missing where a
  key is under `dropna=True`, with no mask under `dropna=False`;
- the wire: the answer is a nullable float64 column over the rank windows;
- the verbs run nothing and reach the session only as plan bytes.

    test_frame_rank_variants.py
"""

import os
import sys
import tempfile

from komira import _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Arith, Cast, ColRef, Field, Lit, Project, Sort, SortKey, Unary, When, WindowExpr
from komira._plan import encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, member, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_rank_variants_test_input.parquet")
FIELDS = (("a", "int64"), ("b", "int64"), ("x", "float64"), ("s", "string"), ("ts", "timestamp_us"))
COLS = tuple(name for name, _ in FIELDS)
SCAN = _ops.scan(PATH, "parquet", tuple(Field(name, dtype) for name, dtype in FIELDS))
BY_X = (SortKey("x"),)

NOT_SORTED = (
    "{verb} runs in row order, and this frame is not sorted, so its rows have no order: "
    'sort it first, as df.sort_values("column")'
)
FIRST = 'rank(method="first")'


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


def not_null(*columns):
    return _ops.and_all(tuple(Unary("is_not_null", ColRef(c)) for c in columns))


def missing(column, node):
    """`node`, missing where `column` is."""
    return When(((not_null(column), node),), Lit(None))


def assigned(wins, node, keys=None):
    """The frame with `node` assigned as `r` over the projection that keeps the
    columns and appends one column per window, under the frame's sort `keys`."""
    kept = tuple((c, ColRef(c)) for c in COLS)
    inner = Project(SCAN, kept + tuple((f"_w{i}", win) for i, win in enumerate(wins)))
    plan = Project(inner, kept + (("r", node),))
    return plan if keys is None else Sort(plan, keys)


def windows_of(df, series):
    """The window functions the frame holds once `series` is assigned as `r`."""
    return [
        node
        for plan in _ops.walk_plan(df.assign(r=series)._plan)
        if isinstance(plan, Project)
        for _, node in plan.items
        if isinstance(node, WindowExpr)
    ]


def expression_of(df, series):
    """The expression assigned as `r`."""
    for plan in _ops.walk_plan(df.assign(r=series)._plan):
        if isinstance(plan, Project):
            for name, node in plan.items:
                if name == "r":
                    return node
    raise AssertionError("no column r")


def has_node(node, test):
    return any(test(n) for n in _ops.walk(node))


def is_division(node):
    return isinstance(node, Arith) and node.op == "div"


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


# --- average, the default --------------------------------------------------------------------


def test_the_default_rank_is_the_average_method_and_builds_a_float64():
    df = Env().df
    default = df["b"].rank()
    assert default.dtype == "float64"
    assert df.assign(r=default)._plan == df.assign(r=df["b"].rank(method="average"))._plan
    grouped = df.groupby("a")["b"].rank()
    assert grouped.dtype == "float64"
    assert df.assign(r=grouped)._plan == df.assign(r=df.groupby("a")["b"].rank(method="average"))._plan


# --- max and average -------------------------------------------------------------------------


def test_rank_max_and_average_rank_by_the_value_alone_and_hold_the_minimum_rank_window_and_a_count():
    df = Env().df.sort_values("x")
    for method in ("max", "average"):
        for column in ("b", "x", "s", "ts"):
            for ascending in (True, False):
                series = df[column].rank(method=method, ascending=ascending)
                assert series.dtype == "float64", (method, column, ascending)
                wins = windows_of(df, series)
                by_value = (SortKey(column, descending=not ascending),)
                assert WindowExpr("rank", None, order_by=by_value) in wins, (method, column, ascending)
                assert len(wins) >= 2, (method, column, ascending)
                # Neither the frame's sort nor any other column is an order of these windows.
                for win in wins:
                    assert all(key.column == column for key in win.order_by), (method, column, win)


def test_rank_average_divides_a_sum_of_ranks_by_two_and_max_does_not():
    df = Env().df
    average = expression_of(df, df["b"].rank(method="average"))
    assert has_node(average, lambda n: is_division(n) and n.right in (Lit(2), Lit(2.0)))
    top = expression_of(df, df["b"].rank(method="max"))
    assert not has_node(top, lambda n: is_division(n) and n.right in (Lit(2), Lit(2.0)))


def test_rank_max_and_average_under_keep_are_missing_where_the_value_is_and_not_under_bottom_or_top():
    df = Env().df
    for method in ("max", "average"):
        keep = expression_of(df, df["b"].rank(method=method))
        assert isinstance(keep, When) and keep.cases[0][0] == not_null("b"), method
        for option in ("bottom", "top"):
            ranked = expression_of(df, df["b"].rank(method=method, na_option=option))
            assert not (isinstance(ranked, When) and ranked.cases[0][0] == not_null("b")), (method, option)
            first_key = SortKey("b", nulls_first=option == "top")
            assert WindowExpr("rank", None, order_by=(first_key,)) in windows_of(
                df, df["b"].rank(method=method, na_option=option)
            ), (method, option)


def test_a_grouped_rank_max_and_average_partitions_every_window_by_the_keys():
    df = Env().df
    for method in ("max", "average"):
        series = df.groupby(["a", "s"])["b"].rank(method=method)
        assert series.dtype == "float64"
        wins = windows_of(df, series)
        assert len(wins) >= 2
        for win in wins:
            assert win.partition_by[:2] == ("a", "s"), (method, win)
        top = expression_of(df, series)
        assert isinstance(top, When) and top.cases[0][0] == not_null("a", "s"), method
        free = df.groupby("a", dropna=False)["b"].rank(method=method)
        expected = expression_of(df, free)
        assert not (isinstance(expected, When) and expected.cases[0][0] == not_null("a")), method
        for win in windows_of(df, free):
            assert win.partition_by[:1] == ("a",), (method, win)


# --- first -----------------------------------------------------------------------------------


def test_rank_first_is_a_row_number_ordered_by_the_value_then_by_the_frames_sort():
    df = Env().df.sort_values("x")
    for ascending in (True, False):
        order = (SortKey("b", descending=not ascending),) + BY_X
        series = df["b"].rank(method="first", ascending=ascending)
        got = df.assign(r=series)
        want = assigned((WindowExpr("row_number", None, order_by=order),), missing("b", Cast(w(0), "float64")), BY_X)
        assert got._plan == want, ascending
        assert series.dtype == "float64" and got.dtypes["r"] == "float64"
    top = df["b"].rank(method="first", na_option="top")
    order = (SortKey("b", nulls_first=True),) + BY_X
    assert df.assign(r=top)._plan == assigned(
        (WindowExpr("row_number", None, order_by=order),), Cast(w(0), "float64"), BY_X
    )
    bottom = df["s"].rank(method="first", ascending=False, na_option="bottom")
    order = (SortKey("s", descending=True),) + BY_X
    assert df.assign(r=bottom)._plan == assigned(
        (WindowExpr("row_number", None, order_by=order),), Cast(w(0), "float64"), BY_X
    )


def test_rank_first_reads_every_sort_key_of_a_frame_sorted_by_several_columns_and_missing_first():
    df = Env().df.sort_values(["a", "x"], ascending=[False, True], na_position="first")
    keys = (SortKey("a", descending=True, nulls_first=True), SortKey("x", nulls_first=True))
    got = df.assign(r=df["b"].rank(method="first"))
    want = assigned(
        (WindowExpr("row_number", None, order_by=(SortKey("b"),) + keys),), missing("b", Cast(w(0), "float64")), keys
    )
    assert got._plan == want


def test_a_grouped_rank_first_partitions_by_the_keys_and_breaks_ties_by_the_frames_sort():
    df = Env().df.sort_values("x")
    series = df.groupby("a")["b"].rank(method="first", ascending=False)
    win = WindowExpr("row_number", None, partition_by=("a",), order_by=(SortKey("b", descending=True),) + BY_X)
    node = missing("a", missing("b", Cast(w(0), "float64")))
    assert df.assign(r=series)._plan == assigned((win,), node, BY_X)
    assert series.dtype == "float64"
    free = df.groupby("a", dropna=False)["b"].rank(method="first", na_option="bottom")
    win = WindowExpr("row_number", None, partition_by=("a",), order_by=(SortKey("b"),) + BY_X)
    assert df.assign(r=free)._plan == assigned((win,), Cast(w(0), "float64"), BY_X)


def test_rank_first_of_a_frame_that_is_not_sorted_is_refused_with_the_message_to_sort_it_first():
    df = Env().df
    message = NOT_SORTED.format(verb=FIRST)
    refuses(lambda: df["b"].rank(method="first"), UnsupportedOperation, message)
    refuses(lambda: df.groupby("a")["b"].rank(method="first"), UnsupportedOperation, message)
    refuses(lambda: df["b"].rank(method="first", pct=True), UnsupportedOperation, message)
    dropped = df.sort_values("x")[["a", "b"]]
    refuses(lambda: dropped["b"].rank(method="first"), UnsupportedOperation, message)
    # The other methods of a frame that is not sorted build.
    for method in ("min", "max", "average", "dense"):
        assert df["b"].rank(method=method).dtype == "float64", method


# --- pct -------------------------------------------------------------------------------------


def test_rank_pct_divides_the_rank_by_a_count_for_every_method_and_answers_float64():
    df = Env().df.sort_values("x")
    for method in ("min", "max", "average", "first"):
        for option in ("keep", "bottom", "top"):
            plain = df["b"].rank(method=method, na_option=option)
            pct = df["b"].rank(method=method, na_option=option, pct=True)
            assert pct.dtype == "float64", (method, option)
            assert df.assign(r=pct)._plan != df.assign(r=plain)._plan, (method, option)
            assert any(win.func == "count" for win in windows_of(df, pct)), (method, option)
            if method in ("min", "first"):
                assert not any(win.func == "count" for win in windows_of(df, plain)), (method, option)
            assert has_node(expression_of(df, pct), is_division), (method, option)


def test_rank_pct_of_dense_is_float64_over_the_dense_rank_window():
    df = Env().df
    for option in ("keep", "bottom", "top"):
        pct = df["b"].rank(method="dense", na_option=option, pct=True)
        assert pct.dtype == "float64", option
        assert WindowExpr("dense_rank", None, order_by=(SortKey("b", nulls_first=option == "top"),)) in windows_of(
            df, pct
        ), option
        assert has_node(expression_of(df, pct), is_division), option


def test_rank_pct_false_is_the_plan_the_rank_was():
    df = Env().df.sort_values("x")
    for method in ("min", "dense", "max", "average", "first"):
        assert df.assign(r=df["b"].rank(method=method, pct=False))._plan == df.assign(r=df["b"].rank(method=method))._plan
    assert df.assign(r=df["b"].rank(method="min"))._plan == assigned(
        (WindowExpr("rank", None, order_by=(SortKey("b"),)),), missing("b", Cast(w(0), "float64")), BY_X
    )


def test_a_grouped_rank_pct_partitions_every_window_by_the_keys_and_is_missing_where_a_key_is():
    df = Env().df.sort_values("x")
    for method in ("min", "max", "average", "first", "dense"):
        series = df.groupby("a")["b"].rank(method=method, pct=True)
        assert series.dtype == "float64", method
        for win in windows_of(df, series):
            assert win.partition_by[:1] == ("a",), (method, win)
        top = expression_of(df, series)
        assert isinstance(top, When) and top.cases[0][0] == not_null("a"), method


# --- the wire --------------------------------------------------------------------------------


def test_rank_average_and_pct_reach_the_wire_as_a_nullable_float64_over_rank_windows():
    env = Env()
    df = env.df
    got = df.assign(avg=df["b"].rank(), top=df["b"].rank(method="max", pct=True))
    root = encode_plan(got._plan, env.sources).plan
    types = {f.name: f for f in root.output_schema.fields}
    for name in ("avg", "top"):
        assert types[name].arrow_type_id == arrow_id("float64") and types[name].nullable, name
    funcs = {e.func for node in partitions(root) for e in node.partition_exprs}
    assert member("PF_", "rank") in funcs


def test_the_verbs_run_nothing_and_reach_the_session_only_as_plan_bytes():
    env = Env()
    df = env.df.sort_values("x")
    got = df.assign(
        a1=df["b"].rank(),
        a2=df["b"].rank(method="max", pct=True),
        a3=df["b"].rank(method="first"),
        a4=df.groupby("a")["x"].rank(method="average", pct=True),
    )
    assert env.stub.calls == []
    got.materialize()
    assert env.stub.calls == [("plan_stream", encode_plan(got._plan, env.sources).SerializeToString())]


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame rank variants: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

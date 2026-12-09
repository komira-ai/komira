"""`DataFrame.pivot`, `DataFrame.pivot_table`, `komira.pivot_table` and
`komira.crosstab` (komira/_pivot.py) with no libkomira: a frame over a Parquet
scan whose schema is made here, on a session stand-in that records the plan
bytes it is given and answers each with the next table of `answers`. Checked:

- the queries a pivot runs at the call: the distinct values of the columns
  column (their plan, by its bytes) and, for `pivot`, the check for a cell of
  two rows;
- the plan of the frame it returns, by equality with a hand-built node tree,
  and the columns and types of the answer for each reduction;
- the rows left out before the reduction, the fill value, a pivot of no
  value, the cap on the distinct values;
- every refusal by its class and its full message.

    test_frame_pivot.py
"""

import os
import sys
import tempfile

import komira
from komira import _ops, _pivot
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import Agg, ColRef, Compare, Field, Lit, Project, Sort, SortKey, Unary, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_pivot_test_input.parquet")
FIELDS = (
    ("g", "string"),
    ("h", "string"),
    ("a", "int64"),
    ("n", "int32"),
    ("x", "float64"),
    ("k", "int64"),
    ("ok", "bool"),
)
NULL_STRING = _ops.Cast(Lit(None), None, arrow="string")


class Table:
    """The answer of a small plan: one column of `values`."""

    def __init__(self, values):
        self.values = values
        self.num_rows = len(values)

    def column(self, index):
        assert index == 0
        return self

    def to_pylist(self):
        return list(self.values)


class Answer:
    def __init__(self, values):
        self.table = Table(values)

    def to_arrow(self):
        return self.table


class Stub:
    """A session that records each plan it runs and answers with the next of `answers`."""

    def __init__(self, answers=()):
        self.answers = [Answer(values) for values in answers]
        self.calls = []

    def _plan_stream(self, plan, progress=None):
        self.calls.append(plan)
        return self.answers.pop(0)


def frame(answers=(), fields=FIELDS):
    stub = Stub(answers)
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in fields])
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in fields))
    return DataFrame._new(stub, scan, sources), stub, scan


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and (e.args[0] if e.args else "") == message, repr(e)


def keys_present(scan, *names):
    return _ops.filter_(scan, _ops.and_all(tuple(Unary("is_not_null", ColRef(n)) for n in names)))


def distinct_bytes(df, plan, column):
    found = _ops.limit(
        _ops.sort(_ops.distinct(_ops.select(plan, (column,))), (SortKey(column),)), _pivot.PIVOT_LIMIT + 1
    )
    return df._derive(found)._plan_bytes()


# --- pivot_table ---------------------------------------------------------------


def test_pivot_table_sum_is_one_aggregate_of_cases_a_project_and_a_sort_by_the_index():
    df, stub, scan = frame([[1]])
    got = df.pivot_table(values="a", index="g", columns="k", aggfunc="sum")
    below = keys_present(scan, "g", "k")
    hit = Compare("eq", ColRef("k"), Lit(1))
    count = Agg("count", (When(((hit, Lit(1)),), Lit(None)),))
    total = Agg("sum", (When(((hit, ColRef("a")),), Lit(None)),))
    cell = When(
        (
            (Unary("is_not_null", ColRef("__pivot_v0")), ColRef("__pivot_v0")),
            (Compare("gt", ColRef("__pivot_n0"), Lit(0)), Lit(0)),
        ),
        Lit(None),
    )
    inner = _ops.Aggregate(below, ("g",), (("__pivot_n0", count), ("__pivot_v0", total)))
    assert got._plan == Sort(Project(inner, (("g", ColRef("g")), ("1", cell))), (SortKey("g"),))
    assert got.columns == ["g", "1"]
    assert got.dtypes == {"g": "string", "1": "int64"}
    assert stub.calls == [distinct_bytes(df, below, "k")]


def test_pivot_table_names_a_column_per_value_of_a_string_columns_in_ascending_order():
    df, _, _ = frame([["north", "south"]])
    got = df.pivot_table(values="x", index=["g", "k"], columns="h", aggfunc="mean")
    assert got.columns == ["g", "k", "north", "south"]
    assert got.dtypes == {"g": "string", "k": "int64", "north": "float64", "south": "float64"}
    assert isinstance(got._plan, Sort) and got._plan.keys == (SortKey("g"), SortKey("k"))


def test_the_types_of_a_cell_follow_the_reduction_and_the_value_column():
    expected = {
        ("sum", "a"): "int64",
        ("sum", "n"): "int64",
        ("sum", "x"): "float64",
        ("mean", "n"): "float64",
        ("count", "g"): "int64",
        (len, "g"): "int64",
        ("min", "n"): "int32",
        ("max", "x"): "float64",
        ("max", "g"): "string",
        ("min", "a"): "int64",
    }
    for (aggfunc, values), dtype in expected.items():
        df, _, _ = frame([[1, 2]])
        got = df.pivot_table(values=values, index="g", columns="k", aggfunc=aggfunc)
        assert got.dtypes == {"g": "string", "1": dtype, "2": dtype}, (aggfunc, values)


def test_mean_min_and_max_leave_out_the_rows_whose_value_is_missing_and_count_and_sum_keep_them():
    for aggfunc, left_out in (("mean", True), ("min", True), ("max", True), ("sum", False), ("count", False)):
        df, stub, scan = frame([[1]])
        df.pivot_table(values="x", index="g", columns="k", aggfunc=aggfunc)
        names = ("g", "k")
        plan = keys_present(scan, *names)
        if left_out:
            x = ColRef("x")
            inf, minus = Lit(float("inf")), Lit(float("-inf"))
            finite = _ops.BoolOp("and", Compare("gt", x, minus), Compare("lt", x, inf))
            not_nan = _ops.or_all((finite, Compare("eq", x, inf), Compare("eq", x, minus)))
            plan = _ops.filter_(scan, _ops.and_all(tuple(Unary("is_not_null", ColRef(n)) for n in names) + (
                _ops.BoolOp("and", Unary("is_not_null", x), not_nan),
            )))
        assert stub.calls[0] == df._derive(
            _ops.limit(
                _ops.sort(_ops.distinct(_ops.select(plan, ("k",))), (SortKey("k"),)), _pivot.PIVOT_LIMIT + 1
            )
        )._plan_bytes(), aggfunc


def test_fill_value_replaces_a_missing_cell_with_a_literal_of_the_cells_type():
    df, _, _ = frame([[1]])
    got = df.pivot_table(values="a", index="g", columns="k", aggfunc="sum", fill_value=0)
    cell = dict(got._plan.child.items)["1"]
    assert cell.default == Lit(0)
    df, _, _ = frame([[1]])
    got = df.pivot_table(values="x", index="g", columns="k", aggfunc="sum", fill_value=0)
    assert dict(got._plan.child.items)["1"].default == _ops.Cast(Lit(0), "float64")
    assert got.dtypes["1"] == "float64"


def test_a_narrow_int_minimum_is_computed_in_int64_and_cast_back():
    df, _, _ = frame([[1]])
    got = df.pivot_table(values="n", index="g", columns="k", aggfunc="min")
    cell = dict(got._plan.child.items)["1"]
    assert cell.target == "int32" and isinstance(cell.child, When)
    assert got.dtypes["1"] == "int32"


def test_a_pivot_table_of_no_value_has_the_index_columns_and_no_rows():
    df, _, scan = frame([[]])
    got = df.pivot_table(values="a", index="g", columns="k", aggfunc="sum")
    assert got._plan == Sort(_ops.select(keys_present(scan, "g", "k"), ("g",)), (SortKey("g"),))
    assert got.columns == ["g"]


def test_the_module_function_is_the_method():
    df, _, _ = frame([[1]])
    one = komira.pivot_table(df, values="a", index="g", columns="k", aggfunc="sum")
    df2, _, _ = frame([[1]])
    assert one._plan == df2.pivot_table(values="a", index="g", columns="k", aggfunc="sum")._plan
    refuses(
        lambda: komira.pivot_table(1, values="a"),
        TypeError,
        "pivot_table takes a komira DataFrame, not a int",
    )


def test_more_distinct_values_than_the_cap_are_refused():
    df, _, _ = frame([list(range(_pivot.PIVOT_LIMIT + 1))])
    refuses(
        lambda: df.pivot_table(values="a", index="g", columns="k", aggfunc="sum"),
        UnsupportedOperation,
        "pivot_table(columns='k'): 'k' has more than 10000 distinct values; filter the frame first",
    )


def test_pivot_table_refuses_by_name():
    df, _, _ = frame()
    ok = {"values": "a", "index": "g", "columns": "k", "aggfunc": "sum"}

    def call(**changes):
        return lambda: df.pivot_table(**{**ok, **changes})

    refuses(
        call(values=["a", "x"]),
        UnsupportedOperation,
        "pivot_table(values=['a', 'x']) gives a column per pair of value and label, which a komira frame "
        "cannot name: pass one column as a str",
    )
    refuses(
        call(values=None),
        UnsupportedOperation,
        "pivot_table(values=None) pivots every other column: pass one column as values=",
    )
    refuses(
        call(columns=["k", "h"]),
        UnsupportedOperation,
        "pivot_table(columns=['k', 'h']) of several columns is not supported: pass one column as a str",
    )
    refuses(
        call(index=None),
        UnsupportedOperation,
        "pivot_table(index=None) is not supported: komira frames have no index to pivot on; pass index=",
    )
    refuses(
        call(aggfunc="median"),
        UnsupportedOperation,
        "pivot_table(aggfunc='median') is not supported: name one of 'count', 'max', 'mean', 'min', 'sum' or len",
    )
    refuses(
        call(margins=True),
        UnsupportedOperation,
        "pivot_table(margins=True) is not supported: the margins row and column are not built",
    )
    refuses(
        call(dropna=False),
        UnsupportedOperation,
        "pivot_table(dropna=False) keeps missing keys, and a missing columns value would name a column: "
        "leave dropna=True",
    )
    refuses(
        call(observed=False),
        UnsupportedOperation,
        "pivot_table(observed=False) acts on categorical keys, which komira does not have: leave observed=True",
    )
    refuses(
        call(sort=False),
        UnsupportedOperation,
        "pivot_table(sort=False) keeps the order the keys first appear in, which a frame does not have: "
        "leave sort=True",
    )
    refuses(call(zeta=1, alpha=2), UnsupportedOperation, "pivot_table(alpha=...) is not supported")
    refuses(call(values="nope"), KeyError, _ops.unknown_column("nope", tuple(df.columns)).args[0])
    refuses(
        call(values="g"),
        UnsupportedOperation,
        "pivot_table(aggfunc='sum') needs a number column, and the column 'g' is string: "
        "name 'count', 'max', 'min' or len",
    )
    refuses(
        call(values="ok", aggfunc="max"),
        UnsupportedOperation,
        "pivot_table(values='ok') of a column of type bool is not supported yet: "
        "the plan's CASE gives int64, float64 and string values",
    )
    refuses(
        call(columns="x"),
        UnsupportedOperation,
        "pivot_table(columns='x') names columns by the values of a float64 column, which is not supported: "
        "cast it to string first",
    )


def test_a_value_that_names_an_index_column_is_refused():
    df, _, _ = frame([["g"]])
    refuses(
        lambda: df.pivot_table(values="a", index="g", columns="h", aggfunc="sum"),
        UnsupportedOperation,
        "pivot_table: the value 'g' of 'h' is also an index column's name",
    )


# --- pivot ---------------------------------------------------------------------


def test_pivot_runs_the_values_and_the_duplicate_check_and_takes_the_one_value_of_each_cell():
    df, stub, scan = frame([[1, 2], []])
    got = df.pivot(index="g", columns="k", values="a")
    assert got.columns == ["g", "1", "2"]
    assert got.dtypes == {"g": "string", "1": "int64", "2": "int64"}
    assert len(stub.calls) == 2
    assert stub.calls[0] == distinct_bytes(df, scan, "k")
    twice = _ops.limit(
        _ops.filter_(
            _ops.aggregate(scan, ("g", "k"), (("__pivot_n", Agg("count")),)),
            Compare("gt", ColRef("__pivot_n"), Lit(1)),
        ),
        1,
    )
    assert stub.calls[1] == df._derive(twice)._plan_bytes()
    hit = Compare("eq", ColRef("k"), Lit(1))
    cell = Agg("max", (When(((hit, ColRef("a")),), Lit(None)),))
    assert got._plan.child.child.aggs[0] == ("__pivot_v0", cell)
    assert got._plan.keys == (SortKey("g"),)


def test_pivot_of_a_pair_with_two_rows_is_a_value_error():
    df, _, _ = frame([[1], [("g", 1)]])
    refuses(
        lambda: df.pivot(index="g", columns="k", values="a"),
        ValueError,
        "Index contains duplicate entries, cannot reshape",
    )


def test_pivot_refuses_by_name():
    df, _, _ = frame()
    refuses(
        lambda: df.pivot(columns="k", values="a"),
        UnsupportedOperation,
        "pivot() needs index=: komira frames have no index to default to",
    )
    refuses(
        lambda: df.pivot(columns="k", index="g"),
        UnsupportedOperation,
        "pivot() needs values=: komira frames have no index to default to",
    )
    refuses(
        lambda: df.pivot(columns="k", index=["g", "h"], values="a"),
        UnsupportedOperation,
        "pivot(index=['g', 'h']) of several columns is not supported: pass one column as a str",
    )
    refuses(
        lambda: df.pivot(columns="k", index="g", values=["a", "x"]),
        UnsupportedOperation,
        "pivot(values=['a', 'x']) of several columns is not supported: pass one column as a str",
    )
    df, _, _ = frame([[1, None]])
    refuses(
        lambda: df.pivot(columns="k", index="g", values="a"),
        UnsupportedOperation,
        "pivot(columns='k'): a missing value of 'k' would name a column",
    )


# --- crosstab ------------------------------------------------------------------


def test_crosstab_without_values_counts_the_rows_of_each_pair_and_fills_zero():
    df, _, _ = frame([[1, 2]])
    got = komira.crosstab(df["g"], df["k"])
    df2, _, _ = frame([[1, 2]])
    want = df2.pivot_table(values="g", index="g", columns="k", aggfunc=len, fill_value=0)
    assert got._plan == want._plan
    assert got.dtypes == {"g": "string", "1": "int64", "2": "int64"}
    cell = dict(got._plan.child.items)["1"]
    assert cell.default == Lit(0)


def test_crosstab_with_values_and_aggfunc_is_a_pivot_table_with_no_fill():
    df, _, _ = frame([[1]])
    got = komira.crosstab(df["g"], df["k"], values=df["x"], aggfunc="sum")
    df2, _, _ = frame([[1]])
    assert got._plan == df2.pivot_table(values="x", index="g", columns="k", aggfunc="sum")._plan


def test_crosstab_refuses_by_name():
    df, _, _ = frame()
    other, _, _ = frame()
    two = 'crosstab() takes two columns of one frame, as komira.crosstab(df["a"], df["b"])'
    refuses(lambda: komira.crosstab(df["g"], other["k"]), UnsupportedOperation, two)
    refuses(lambda: komira.crosstab(df["g"], df["a"] + 1), UnsupportedOperation, two)
    refuses(lambda: komira.crosstab(df["g"], "k"), UnsupportedOperation, two)
    refuses(
        lambda: komira.crosstab(df["g"], df["k"], values=df["a"]),
        ValueError,
        "values cannot be used without an aggfunc.",
    )
    refuses(
        lambda: komira.crosstab(df["g"], df["k"], aggfunc="sum"),
        ValueError,
        "aggfunc cannot be used without values.",
    )
    refuses(
        lambda: komira.crosstab(df["g"], df["k"], rownames=["r"]),
        UnsupportedOperation,
        "crosstab(rownames=...) is not supported",
    )
    refuses(
        lambda: komira.crosstab(df["g"], df["k"], colnames=["c"]),
        UnsupportedOperation,
        "crosstab(colnames=...) is not supported",
    )
    refuses(
        lambda: komira.crosstab(df["g"], df["k"], normalize=True),
        UnsupportedOperation,
        "crosstab(normalize=True) is not supported: the shares are not built",
    )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame pivot: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

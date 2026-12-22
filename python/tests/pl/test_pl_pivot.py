"""`komira.pl` `LazyFrame.pivot` (komira/pl/_pivot.py) with no library: a frame
over a scan on a session stand-in that answers its schema. Checked:

- the plan of the pivot, by equality with a hand-built tree, for each
  aggregate function: the sum and the length of no row are 0, the mean, the
  minimum and the maximum NULL, and a narrow value column is computed in
  int64 or float64 and cast back;
- the columns and types of the answer, the default index and values, and the
  names of several value columns;
- that nothing runs, and the frame is unordered;
- every refusal by its class and its full message.

    test_pl_pivot.py
"""

import os
import sys
import tempfile

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._ops import Agg, Aggregate, Cast, ColRef, Compare, Field, Lit, Project, Scan, Unary, When, unknown_column
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "pl_pivot_test.parquet")
TYPES = [("id", "int64"), ("g", "string"), ("x", "int64"), ("y", "float64"), ("n", "int32"), ("k", "int64"), ("ok", "bool")]
T = Scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES))


class StandIn(Session):
    def __init__(self):
        self.ran = []

    def _parquet_schema(self, path):
        return pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in TYPES]).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn()


def frame():
    return kpl.scan_parquet(PATH, session=SESSION)


def refused(call, cls, message):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        assert type(e) is cls, (type(e), e)
        text = e.args[0] if isinstance(e, KeyError) else str(e)
        assert text == message, text
        return
    raise AssertionError("the call raised nothing")


def c(name):
    return ColRef(name)


def hit(on, value):
    return Compare("eq", c(on), Lit(value))


def test_a_sum_is_an_aggregate_of_cases_by_the_index_and_is_zero_for_no_row():
    got = frame().pivot("g", ["a", "b"], index="id", values="x", aggregate_function="sum")
    cases = [When(((hit("g", v), c("x")),), Lit(None)) for v in ("a", "b")]
    agg = Aggregate(T, ("id",), (("__pivot_v0", Agg("sum", (cases[0],))), ("__pivot_v1", Agg("sum", (cases[1],)))))
    cell = lambda i: When(((Unary("is_not_null", c(f"__pivot_v{i}")), c(f"__pivot_v{i}")),), Lit(0))
    assert got._plan == Project(agg, (("id", c("id")), ("a", cell(0)), ("b", cell(1))))
    assert got.columns == ["id", "a", "b"]
    assert got._order is None
    assert [str(t) for t in got.schema.values()] == ["int64", "int64", "int64"]
    assert SESSION.ran == []


def test_a_float_sum_is_zero_float_and_a_mean_is_null_for_no_row():
    got = frame().pivot("g", ["a"], index="id", values="y", aggregate_function="sum")
    assert got._plan.items[1][1].default == Lit(0.0)
    mean = frame().pivot("g", ["a"], index="id", values="x", aggregate_function="mean")
    assert mean._plan.items[1][1].default == Lit(None)
    assert [str(t) for t in mean.schema.values()] == ["int64", "double"]


def test_a_length_counts_the_rows_and_is_zero_for_no_row_with_no_case():
    got = frame().pivot("g", ["a"], index="id", values="x", aggregate_function="len")
    one = When(((hit("g", "a"), Lit(1)),), Lit(None))
    assert got._plan == Project(
        Aggregate(T, ("id",), (("__pivot_n0", Agg("count", (one,))),)),
        (("id", c("id")), ("a", c("__pivot_n0"))),
    )
    assert [str(t) for t in got.schema.values()] == ["int64", "int64"]


def test_minimum_and_maximum_keep_the_value_columns_type_and_a_narrow_one_is_cast_back():
    low = frame().pivot("k", [1, 2], index="id", values="n", aggregate_function="min")
    assert low.columns == ["id", "1", "2"]
    cell = low._plan.items[1][1]
    assert cell.target == "int32"
    assert low._plan.child.aggs[0][1].args[0].cases[0][1] == Cast(c("n"), "int64")
    assert [str(t) for t in low.schema.values()] == ["int64", "int32", "int32"]
    text = frame().pivot("k", [1], index="id", values="g", aggregate_function="max")
    assert [str(t) for t in text.schema.values()] == ["int64", "string"]


def test_an_int_on_column_is_compared_with_int_literals():
    got = frame().pivot("k", (7,), index="id", values="x", aggregate_function="max")
    assert got._plan.child.aggs[0][1].args[0].cases[0][0] == hit("k", 7)


def test_the_index_and_the_values_default_to_the_other_columns_and_a_sorted_input_is_read_below_its_sort():
    got = frame().sort("id").pivot("g", ["a"], values="x", aggregate_function="sum")
    assert got._plan.child.keys == ("id", "y", "n", "k", "ok")
    assert got._plan.child.child == T
    assert got._order is None


def test_several_value_columns_are_named_value_separator_item_in_value_major_order():
    got = frame().pivot(
        ["g"], ["a", "b"], index="id", values=["x", "y"], aggregate_function="sum", separator="|"
    )
    assert got.columns == ["id", "x|a", "x|b", "y|a", "y|b"]


def test_pivot_refuses_by_name():
    f = frame()
    ok = {"index": "id", "values": "x", "aggregate_function": "sum"}

    def call(on_columns=("a",), on="g", **changes):
        return lambda: f.pivot(on, on_columns, **{**ok, **changes})

    refused(
        call(aggregate_function=None),
        UnsupportedOperation,
        "pivot: aggregate_function=None takes a cell's one value and fails at collect when a cell has two, "
        "which a plan cannot check: name one of 'len', 'max', 'mean', 'min', 'sum'",
    )
    refused(
        call(aggregate_function="first"),
        UnsupportedOperation,
        "pivot: aggregate_function='first' is not supported; name one of 'len', 'max', 'mean', 'min', 'sum'",
    )
    refused(
        call(maintain_order=True),
        UnsupportedOperation,
        "pivot: maintain_order=True keeps the order the index values first appear in, which a plan does not "
        "have: sort(...) the result",
    )
    refused(
        call(column_naming="combine"),
        UnsupportedOperation,
        "pivot: column_naming='combine' is not supported; 'auto' is",
    )
    refused(call(index=None, values=None), ValueError, "pivot: index and values cannot both be None")
    refused(call(on_columns="ab"), TypeError, "pivot: on_columns must be a list or tuple of values, not a str")
    refused(
        call(on_columns=(1,)),
        TypeError,
        "pivot: on_columns holds the int 1, and the column 'g' is string",
    )
    refused(call(on="nope"), KeyError, unknown_column("nope", tuple(n for n, _ in TYPES)).args[0])
    refused(
        call(on="k", on_columns=(1,), values="g"),
        UnsupportedOperation,
        "pivot: aggregate_function='sum' needs a number column, and the column 'g' is string; "
        "name 'len', 'max' or 'min'",
    )
    refused(
        call(values="g"),
        UnsupportedOperation,
        "pivot: the column 'g' is in both on and values; name another column",
    )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl pivot: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

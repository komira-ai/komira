"""`DataFrame.quantile`, `GroupBy.quantile` and the reduction "quantile" in
`agg` (komira/_frame.py, komira/_groupby.py) with no libkomira: a frame over a
Parquet scan whose schema is made here, on a session stand-in that records
the plan bytes it is given. Checked:

- the plan each builds: one AGGREGATE of `quantile_cont` of each column and
  the fraction as a float literal, by equality with a hand-built node tree
  (the FILTER of missing keys below it and the SORT by the keys above it for
  a group-by), a boolean column cast to float64 and a float32 one widened to
  float64 first, an int fraction as its float, and `agg("quantile")` and
  `agg(q=("x", "quantile"))` at pandas' default fraction 0.5;
- the output: one column per reduced column, each float64; `numeric_only`
  leaves out a column that is not numeric, and without it such a column is
  refused naming it;
- the wire: the encoded aggregate is AGG_QUANTILE_CONT with its fraction;
- every refusal by its class and full message: a list of fractions, a
  fraction outside 0 to 1 (pandas' words) or not a number, an interpolation
  other than "linear", `method="table"` and `axis=1`; a refused call reaches
  no session;
- a reduced frame reaches the session only at its terminal.

The test loads no library. It is of the `plan/` family (python/tests/BUCK).

    test_frame_quantile.py
"""

import os
import sys
import tempfile

from komira import _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import (
    Agg,
    Cast,
    ColRef,
    Field,
    Lit,
    SortKey,
    Unary,
)
from komira._plan import (
    encode_plan,
    parquet_source,
)
from komira._plan._wire import (
    arrow_id,
    field,
    member,
    pb,
)

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "frame_quantile_test_input.parquet")
FIELDS = (("a", "int64"), ("n", "int32"), ("x", "float64"), ("h", "float32"), ("s", "string"), ("ok", "bool"))
HINT = "select the columns to reduce first, or pass numeric_only=True to leave it out"


class Stub:
    """A session that records what the plan door is given."""

    def __init__(self):
        self.calls = []

    def _plan_stream(self, plan, progress=None):
        self.calls.append(plan)
        return object()


class Env:
    def __init__(self):
        self.stub = Stub()
        schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
        self.sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
        self.scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
        self.df = DataFrame._new(self.stub, self.scan, self.sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def quantile(arg, q):
    return Agg("quantile_cont", (arg, Lit(q)))


def grouped(child, keys, aggs):
    """A pandas group-by's plan: the filter of missing keys, the aggregate, the sort."""
    plan = _ops.filter_(child, _ops.and_all(tuple(Unary("is_not_null", ColRef(k)) for k in keys)))
    return _ops.sort(_ops.aggregate(plan, keys, aggs), tuple(SortKey(k) for k in keys))


def test_frame_quantile_is_one_aggregate_of_quantile_cont_per_column():
    env = Env()
    columns = env.df[["a", "x"]]
    got = columns.quantile(0.25)
    want = _ops.aggregate(
        columns._plan,
        (),
        (("a", quantile(ColRef("a"), 0.25)), ("x", quantile(ColRef("x"), 0.25))),
    )
    assert got._plan == want, got._plan
    assert got.dtypes == {"a": "float64", "x": "float64"}
    assert env.stub.calls == []


def test_frame_quantile_defaults_to_the_median_fraction_and_takes_an_int_fraction():
    env = Env()
    x = env.df[["x"]]
    assert x.quantile()._plan == x.quantile(0.5, axis=0, numeric_only=False, interpolation="linear")._plan
    for q in (0, 1):
        plan = x.quantile(q)._plan
        assert plan == _ops.aggregate(x._plan, (), (("x", quantile(ColRef("x"), float(q))),))
        assert type(plan.aggs[0][1].args[1].value) is float


def test_a_boolean_column_is_cast_and_a_float32_one_widened_to_float64():
    env = Env()
    columns = env.df[["ok", "h"]]
    got = columns.quantile(0.75)
    want = _ops.aggregate(
        columns._plan,
        (),
        (
            ("ok", quantile(Cast(ColRef("ok"), "float64"), 0.75)),
            ("h", quantile(Cast(ColRef("h"), "float64"), 0.75)),
        ),
    )
    assert got._plan == want, got._plan


def test_groupby_quantile_groups_by_the_keys():
    env = Env()
    got = env.df.groupby("a")[["x", "n"]].quantile(0.9)
    want = grouped(env.scan, ("a",), (("x", quantile(ColRef("x"), 0.9)), ("n", quantile(ColRef("n"), 0.9))))
    assert got._plan == want, got._plan
    assert got.dtypes == {"a": "int64", "x": "float64", "n": "float64"}


def test_quantile_in_agg_is_the_default_fraction():
    env = Env()
    g = env.df.groupby("a")
    want = grouped(env.scan, ("a",), (("x", quantile(ColRef("x"), 0.5)),))
    assert g.agg(x=("x", "quantile"))._plan == want
    assert g[["x"]].agg("quantile")._plan == g[["x"]].quantile()._plan
    assert env.df.agg(x=("x", "quantile"))._plan == _ops.aggregate(
        env.scan, (), (("x", quantile(ColRef("x"), 0.5)),)
    )


def test_numeric_only_leaves_out_a_string_column_and_without_it_the_column_is_refused():
    env = Env()
    got = env.df[["x", "s"]].quantile(0.5, numeric_only=True)
    assert list(got.dtypes) == ["x"]
    refuses(
        lambda: env.df[["x", "s"]].quantile(0.5),
        UnsupportedOperation,
        f"quantile() needs numeric or boolean columns, and the column 's' is string: {HINT}",
    )
    refuses(
        lambda: env.df.groupby("a")[["s"]].quantile(0.5),
        UnsupportedOperation,
        f"quantile() needs numeric or boolean columns, and the column 's' is string: {HINT}",
    )


def test_the_encoded_aggregate_is_quantile_cont_with_its_fraction():
    env = Env()
    frame = env.df[["x"]].quantile(0.25)
    root = encode_plan(frame._plan, env.sources).plan
    assert root.WhichOneof("node") == "aggregate", root.WhichOneof("node")
    (wire,) = root.aggregate.agg_exprs
    assert wire.func == member("AGG_", "quantile_cont"), wire
    assert wire.has_child0 and wire.has_child1, wire
    assert wire.child1.literal.float_val == 0.25, wire.child1


def test_several_fractions_are_refused_by_name():
    env = Env()
    frame = (
        "quantile() of several fractions gives a frame indexed by them in pandas, and a komira frame "
        "has no index: ask for one fraction at a time, as quantile(0.25)"
    )
    groups = (
        "quantile() of several fractions gives one row per group and fraction in pandas, indexed by both, "
        "and a komira frame has no index: ask for one fraction at a time, as quantile(0.25)"
    )
    for q in ([0.25, 0.75], (0.5,), []):
        refuses(lambda: env.df[["x"]].quantile(q), UnsupportedOperation, frame)
        refuses(lambda: env.df.groupby("a").quantile(q), UnsupportedOperation, groups)
    assert env.stub.calls == []


def test_a_fraction_outside_zero_to_one_or_not_a_number_is_refused():
    env = Env()
    for target in (env.df[["x"]], env.df.groupby("a")):
        for q in (-0.1, 1.5, float("nan")):
            refuses(lambda: target.quantile(q), ValueError, "percentiles should all be in the interval [0, 1]")
        refuses(lambda: target.quantile("0.5"), TypeError, "quantile q must be a number from 0 to 1, not str")
        refuses(lambda: target.quantile(True), TypeError, "quantile q must be a number from 0 to 1, not bool")
    assert env.stub.calls == []


def test_an_interpolation_other_than_linear_is_refused_by_name():
    env = Env()
    for target in (env.df[["x"]], env.df.groupby("a")):
        for how in ("lower", "nearest", "midpoint"):
            refuses(
                lambda: target.quantile(0.5, interpolation=how),
                UnsupportedOperation,
                f"quantile(interpolation={how!r}) is not supported: only 'linear' is, which is SQL's quantile_cont",
            )
    assert env.stub.calls == []


def test_the_table_method_and_a_row_axis_are_refused_by_name():
    env = Env()
    refuses(
        lambda: env.df[["x"]].quantile(0.5, method="table"),
        UnsupportedOperation,
        "quantile(method='table') is not supported: only 'single', a quantile of each column on its own, is",
    )
    refuses(
        lambda: env.df[["x"]].quantile(0.5, axis=1),
        UnsupportedOperation,
        "quantile(axis=1) reduces each row, and a plan reduces columns: use axis=0",
    )
    assert env.stub.calls == []


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("frame quantile: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

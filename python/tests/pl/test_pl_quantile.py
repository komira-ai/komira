"""komira.pl's `Expr.quantile` and `LazyGroupBy.quantile` as plans, with no
library: frames are scans of a stand-in session whose file schema is written
here and whose terminals record the plan bytes they are given. Checked:

- `col(c).quantile(q, interpolation="linear")` in `select` is one AGGREGATE of
  `quantile_cont` of the column and the fraction as a float literal, under
  polars' output name, by equality with a hand-written tree; an int fraction
  is its float; an Int32 column is read as Int64 and a Float32 one as Float64,
  and the Float32 answer is cast back to Float32, polars' type;
- in `group_by().agg(...)` it is the grouped aggregate, and
  `group_by().quantile(q, "linear")` reduces every column that is not a key,
  each under its own name, refusing a column that is not numeric by name;
- each of polars' other methods, "nearest" (polars' default, so also
  `quantile(q)`), "lower", "higher" and "midpoint", is a third argument of the
  aggregate, a string literal of its name, in `select`, in
  `group_by().agg(...)` and in `group_by().quantile`; "linear" has none, so
  its plan is SQL's quantile_cont; encoded, the name is the aggregate's slot 2
  and "linear" populates no slot 2;
- over rows (a window, in `with_columns`) it is refused by name, as the plan
  has no window function for it;
- each refusal by its class and full message: an interpolation that is none
  of polars' five methods (naming them), a fraction outside 0 to 1, a
  fraction that is not a number, and a fraction given as an expression; a
  refused `group_by().quantile` refuses before it reads a column.

The test loads no library and is of the `pl/` family (python/tests/BUCK).

    test_pl_quantile.py
"""

import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._ops import (
    Agg,
    Aggregate,
    Cast,
    ColRef,
    Field,
    Lit,
    Project,
    Scan,
)
from komira._plan._wire import (
    arrow_id,
    field,
    pb,
    vocab,
)

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "pl_quantile.parquet")
TYPES = [
    ("k", "int64"),
    ("x", "int64"),
    ("y", "float64"),
    ("i32", "int32"),
    ("f32", "float32"),
    ("g", "string"),
]
T = Scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES))


class StandIn(Session):
    """A session with no library: schemas from `schemas`, plans recorded."""

    def __init__(self, schemas):
        self.schemas = schemas
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in self.schemas[path]]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn({PATH: TYPES})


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


def quantile(arg, q, method=None):
    if method is None:
        return Agg("quantile_cont", (arg, Lit(q)))
    return Agg("quantile_cont", (arg, Lit(q), Lit(method)))


METHODS = ("nearest", "lower", "higher", "midpoint")


def test_a_quantile_in_select_is_one_aggregate_of_quantile_cont_with_its_fraction():
    lf = frame().select(kpl.col("y").quantile(0.25, interpolation="linear"))
    assert lf._plan == Aggregate(T, (), (("y", quantile(c("y"), 0.25)),)), lf._plan
    assert lf.schema == {"y": pa.float64()}
    named = frame().select(kpl.col("x").quantile(1, "linear").alias("top"))
    assert named._plan == Aggregate(T, (), (("top", quantile(c("x"), 1.0)),)), named._plan
    assert type(named._plan.aggs[0][1].args[1].value) is float
    assert named.schema == {"top": pa.float64()}


def test_an_int32_column_is_read_as_int64_and_a_float32_one_as_float64_and_cast_back():
    lf = frame().select(
        kpl.col("i32").quantile(0.5, interpolation="linear"),
        kpl.col("f32").quantile(0.5, interpolation="linear"),
    )
    want = Project(
        Aggregate(
            T,
            (),
            (
                ("__komira_agg_0", quantile(Cast(c("i32"), "int64"), 0.5)),
                ("__komira_agg_1", quantile(Cast(c("f32"), "float64"), 0.5)),
            ),
        ),
        (("i32", c("__komira_agg_0")), ("f32", Cast(c("__komira_agg_1"), "float32"))),
    )
    assert lf._plan == want, lf._plan
    assert lf.schema == {"i32": pa.float64(), "f32": pa.float32()}


def test_in_group_by_agg_and_as_the_group_by_shortcut_it_is_the_grouped_aggregate():
    agg = frame().group_by("k").agg(kpl.col("x").quantile(0.9, interpolation="linear"))
    assert agg._plan == Aggregate(T, ("k",), (("x", quantile(c("x"), 0.9)),)), agg._plan
    short = frame().select("k", "x", "y").group_by("k").quantile(0.9, "linear")
    picked = frame().select("k", "x", "y")._plan
    assert short._plan == Aggregate(
        picked, ("k",), (("x", quantile(c("x"), 0.9)), ("y", quantile(c("y"), 0.9)))
    ), short._plan
    assert short.columns == ["k", "x", "y"]
    assert SESSION.ran == []


def test_the_group_by_shortcut_refuses_a_column_that_is_not_numeric_by_name():
    refused(
        lambda: frame().select("k", "g").group_by("k").quantile(0.5, "linear"),
        UnsupportedOperation,
        "group_by().quantile(): the column 'g' is of type string, and quantile() needs numbers or booleans; "
        "select the columns to reduce first",
    )


def test_over_rows_it_is_refused_by_name():
    refused(
        lambda: frame().with_columns(kpl.col("y").quantile(0.5, interpolation="linear").alias("q")),
        UnsupportedOperation,
        "with_columns: quantile() of 'y' over rows (a window) is not supported: the plan has no "
        "window function for it; aggregate it in group_by().agg(...) and join the result",
    )


def test_each_method_but_linear_is_a_third_argument_of_its_name():
    for how in METHODS:
        lf = frame().select(kpl.col("y").quantile(0.25, interpolation=how))
        assert lf._plan == Aggregate(T, (), (("y", quantile(c("y"), 0.25, how)),)), lf._plan
        assert lf.schema == {"y": pa.float64()}
        agg = frame().group_by("k").agg(kpl.col("x").quantile(0.9, how))
        assert agg._plan == Aggregate(T, ("k",), (("x", quantile(c("x"), 0.9, how)),)), agg._plan
        short = frame().select("k", "x", "y").group_by("k").quantile(0.5, how)
        picked = frame().select("k", "x", "y")._plan
        assert short._plan == Aggregate(
            picked, ("k",), (("x", quantile(c("x"), 0.5, how)), ("y", quantile(c("y"), 0.5, how)))
        ), short._plan
    # polars' default is "nearest", for the expression and the shortcut.
    lf = frame().select(kpl.col("y").quantile(0.5))
    assert lf._plan == Aggregate(T, (), (("y", quantile(c("y"), 0.5, "nearest")),)), lf._plan
    short = frame().select("k", "x").group_by("k").quantile(0.5)
    assert short._plan == Aggregate(
        frame().select("k", "x")._plan, ("k",), (("x", quantile(c("x"), 0.5, "nearest")),)
    ), short._plan
    # A Float32 column is read as Float64 and its answer cast back, by any method.
    f32 = frame().select(kpl.col("f32").quantile(0.5, "lower"))
    assert f32._plan == Project(
        Aggregate(T, (), (("__komira_agg_0", quantile(Cast(c("f32"), "float64"), 0.5, "lower")),)),
        (("f32", Cast(c("__komira_agg_0"), "float32")),),
    ), f32._plan
    assert f32.schema == {"f32": pa.float32()}
    assert SESSION.ran == []


def test_the_encoded_method_is_slot_two_and_linear_has_none():
    lf = frame().select(
        kpl.col("y").quantile(0.25, "nearest").alias("n"),
        kpl.col("y").quantile(0.25, "midpoint").alias("m"),
        kpl.col("y").quantile(0.25, "linear").alias("l"),
    )
    lf.collect()
    envelope = pb.WirePlanEnvelope()
    envelope.ParseFromString(SESSION.ran.pop())
    plan = envelope.plan
    assert SESSION.ran == []
    aggs = plan.aggregate.agg_exprs
    assert [a.alias_name for a in aggs] == ["n", "m", "l"]
    for a, how in zip(aggs, ("nearest", "midpoint", None)):
        assert a.func == vocab.AGG_QUANTILE_CONT, a
        assert a.has_child0 and a.has_child1 and not a.has_child3, a
        assert a.child1.literal.float_val == 0.25, a
        if how is None:
            assert not a.has_child2, a
        else:
            assert a.has_child2, a
            assert a.child2.literal.kind == vocab.SCALAR_KIND_STRING, a
            assert a.child2.literal.string_val == how, a


def test_an_interpolation_that_is_not_one_of_polars_methods_is_refused_by_name():
    # polars' "equiprobable" is not served; the names are polars' own, in
    # lower case, and must be strings.
    for how in ("equiprobable", "Nearest", "", "linear ", None, 1):
        message = (
            f"quantile: interpolation={how!r} is not supported; use 'nearest', 'lower', 'higher', "
            f"'midpoint' or 'linear'"
        )
        refused(lambda: kpl.col("y").quantile(0.5, interpolation=how), UnsupportedOperation, message)
        refused(lambda: frame().group_by("k").quantile(0.5, how), UnsupportedOperation, message)


def test_a_fraction_outside_zero_to_one_or_not_a_number_is_refused():
    for q in (-0.5, 1.25, float("nan")):
        refused(
            lambda: kpl.col("y").quantile(q, interpolation="linear"),
            ValueError,
            f"quantile should be between 0.0 and 1.0, not {q!r}",
        )
    for q, name in (("0.5", "str"), (True, "bool"), (None, "NoneType")):
        refused(
            lambda: kpl.col("y").quantile(q, interpolation="linear"),
            TypeError,
            f"quantile: the fraction must be a number from 0 to 1, not {name}",
        )
    refused(
        lambda: kpl.col("y").quantile(kpl.lit(0.5), interpolation="linear"),
        UnsupportedOperation,
        "quantile: a fraction given as an expression is not supported; give a number from 0 to 1",
    )
    refused(
        lambda: frame().group_by("k").quantile(2, "linear"),
        ValueError,
        "quantile should be between 0.0 and 1.0, not 2",
    )


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_quantile: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()

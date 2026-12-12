"""`Series.median`, `Series.std` and `Series.var` (komira/_series.py) with no
libkomira: a frame over a Parquet scan whose schema is made here, on a session
stand-in that records the plan bytes it is given and answers with one row.
Checked:

- the plan each runs: one AGGREGATE, over the frame's plan and no keys, of
  `median`, `stddev_samp` or `stddev_pop`, `var_samp` or `var_pop` (by ddof)
  of the Series' expression, with a boolean and a float32 Series cast to
  float64 first; a computed Series reads its expression;
- the answer is a Python float; a missing one is NaN;
- `ddof` 1 (the default) and 0 are served, another is refused naming both,
  and a bool ddof is a `TypeError`;
- `axis` None, 0 and "index" are served, another is pandas' `ValueError`;
  `skipna=False` is refused by name and a `numeric_only` that is not a bool is
  a `TypeError`;
- a Series that is not numeric or boolean, and one that reads windows, are
  refused by name; a refused call runs nothing.

The test loads no library. It is of the `plan/` family (python/tests/BUCK).

    test_series_statistics.py
"""

import math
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
)
from komira._plan import parquet_source
from komira._plan._wire import (
    arrow_id,
    field,
    pb,
)

PATH = os.path.join(tempfile.gettempdir(), "series_statistics_test_input.parquet")
FIELDS = (("n", "int64"), ("x", "float64"), ("h", "float32"), ("s", "string"), ("ok", "bool"))
SPREADS = (("std", "stddev_samp", "stddev_pop"), ("var", "var_samp", "var_pop"))


class Column:
    def __init__(self, values):
        self.values = values

    def to_pylist(self):
        return self.values


class Table:
    def __init__(self, value):
        self.value = value

    def column(self, index):
        assert index == 0
        return Column([self.value])


class Rows:
    def __init__(self, value):
        self.value = value

    def to_arrow(self):
        return Table(self.value)


class Stub:
    """A session that records what the plan door is given and answers `answer`."""

    def __init__(self, answer):
        self.calls = []
        self.answer = answer

    def _plan_stream(self, plan, progress=None):
        self.calls.append(plan)
        return Rows(self.answer)


class Env:
    def __init__(self, answer=2.5):
        self.stub = Stub(answer)
        schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
        sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
        self.scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
        self.df = DataFrame._new(self.stub, self.scan, sources)

    def sent(self, name, func, node):
        """The bytes of the one-row aggregate `func(node)`, named `name`."""
        plan = _ops.aggregate(self.scan, (), ((name, Agg(func, (node,))),))
        return self.df._derive(plan)._plan_bytes()


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def test_median_runs_one_aggregate_of_median_and_returns_a_float():
    env = Env(2.5)
    got = env.df["x"].median()
    assert got == 2.5 and type(got) is float
    assert env.stub.calls == [env.sent("median", "median", ColRef("x"))]


def test_std_and_var_run_the_sample_aggregate_by_default_and_the_population_one_for_ddof_0():
    for verb, sample, population in SPREADS:
        env = Env(4.0)
        assert getattr(env.df["n"], verb)() == 4.0
        getattr(env.df["n"], verb)(ddof=1)
        getattr(env.df["n"], verb)(ddof=0)
        assert env.stub.calls == [
            env.sent(verb, sample, ColRef("n")),
            env.sent(verb, sample, ColRef("n")),
            env.sent(verb, population, ColRef("n")),
        ], verb


def test_a_missing_answer_is_nan_and_an_int_answer_a_float():
    for verb in ("median", "std", "var"):
        got = getattr(Env(None).df["x"], verb)()
        assert type(got) is float and math.isnan(got), (verb, got)
        got = getattr(Env(3).df["n"], verb)()
        assert got == 3.0 and type(got) is float, (verb, got)


def test_a_boolean_and_a_float32_series_are_read_as_float64():
    env = Env()
    env.df["ok"].median()
    env.df["h"].std()
    env.df["h"].var(ddof=0)
    assert env.stub.calls == [
        env.sent("median", "median", Cast(ColRef("ok"), "float64")),
        env.sent("std", "stddev_samp", Cast(ColRef("h"), "float64")),
        env.sent("var", "var_pop", Cast(ColRef("h"), "float64")),
    ]


def test_a_computed_series_reads_its_expression():
    env = Env()
    doubled = env.df["x"] * 2
    doubled.median()
    assert env.stub.calls == [env.sent("median", "median", doubled._node)]


def test_the_axes_of_a_series_are_served_and_another_is_pandas_value_error():
    env = Env()
    for axis in (None, 0, "index"):
        env.df["x"].median(axis=axis)
        env.df["x"].std(axis=axis)
    assert len(env.stub.calls) == 6
    for verb in ("median", "std", "var"):
        for axis in (1, "columns", True):
            refuses(
                lambda: getattr(env.df["x"], verb)(axis=axis),
                ValueError,
                f"No axis named {axis!r} for object type Series",
            )
    assert len(env.stub.calls) == 6


def test_a_ddof_that_is_neither_0_nor_1_is_refused_by_name():
    env = Env()
    for verb, _, _ in SPREADS:
        for ddof in (2, -1):
            refuses(
                lambda: getattr(env.df["x"], verb)(ddof=ddof),
                UnsupportedOperation,
                f"{verb}(ddof={ddof}) is not supported: use ddof=1, the sample {verb}, "
                f"or ddof=0, the population {verb}",
            )
        refuses(lambda: getattr(env.df["x"], verb)(ddof=True), TypeError, f"{verb} ddof must be an int, not bool")
    assert env.stub.calls == []


def test_skipna_false_and_a_numeric_only_that_is_not_a_bool_are_refused():
    env = Env()
    for verb in ("median", "std", "var"):
        refuses(
            lambda: getattr(env.df["x"], verb)(skipna=False),
            UnsupportedOperation,
            f"{verb}(skipna=False) is missing for a column that holds a missing value, "
            "which this release does not build: use skipna=True",
        )
        refuses(
            lambda: getattr(env.df["x"], verb)(numeric_only=1),
            TypeError,
            f"{verb} numeric_only must be a bool, not int",
        )
    assert env.stub.calls == []


def test_a_series_that_is_not_numeric_is_refused_by_name():
    env = Env()
    for verb in ("median", "std", "var"):
        refuses(
            lambda: getattr(env.df["s"], verb)(),
            UnsupportedOperation,
            f"{verb}() needs a numeric or boolean Series, and this one is string",
        )
    assert env.stub.calls == []


def test_a_series_that_reads_windows_is_refused_by_name():
    env = Env()
    running = env.df.sort_values("n")["x"].cumsum()
    for verb in ("median", "std", "var"):
        refuses(
            lambda: getattr(running, verb)(),
            UnsupportedOperation,
            f"{verb}() of a Series that reads windows is not supported: assign it as a column first, "
            'as df.assign(x=...), then take df["x"]',
        )
    assert env.stub.calls == []


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series statistics: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)

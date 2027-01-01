"""komira.pl's `quantile(q, interpolation)` on the real libkomira, for each of
polars' methods "nearest", "lower", "higher", "midpoint" and "linear", over a
Parquet file with ties and nulls, over every row and per group.

Where the answers come from: polars' documented rule for `Expr.quantile`,
worked by hand and written down in ANSWERS (polars is not run here; the
pl_oracle family holds komira to the pinned polars itself). Over the n values
that are not null, sorted, the index is (n - 1) * q, and

- "nearest" takes the value at that index rounded half away from zero;
- "lower" the value at its floor and "higher" the value at its ceiling;
- "midpoint" the mean of those two values (the value itself on an index that
  is whole);
- "linear" interpolates between them by the fraction of the index;

a null is skipped, and a group with no value is null. Every answer is a
Float64, as polars gives for an Int64 column. polars' own example in the
docstring of `Expr.quantile`, the values 0 to 5 at q = 0.3, is held too:
nearest 2.0, higher 2.0, lower 1.0, midpoint 1.5 and linear 1.5.

The table (COLUMNS), sorted values per group, nulls skipped:

    g  k   x: sorted       y: sorted
    a  1   1 3 3 6 8       -1.0 0.25 2.5 2.5 4.0     (and a row of nulls)
    b  2   2 5             -0.75 1.5                 (each has one null)
    c  3   (null)          (null)
    d  4   7               7.25

and over every row x is 1 2 3 3 5 6 7 8, y -1.0 -0.75 0.25 1.5 2.5 2.5 4.0
7.25. The fractions (QS) are 0, 0.25, 0.375, 0.5, 0.625 and 1, each
(n - 1) * q exact in a double. They put the index on a tie (group a of x at
0.375, index 1.5, between 3 and 3), half way between two values (group a at
0.625, index 2.5: nearest rounds up to 6 where rounding to even would give 3;
group b at 0.5, index 0.5), between two values off the half (every row at
0.25, index 1.75), on a value (group a at 0.5, index 2), and at the ends.

- test_each_method_over_every_row: a select of every fraction, for x and y;
- test_each_method_per_group: `group_by(key).agg(...)` under the string key g
  and the integer key k, sorted by the key: a group of one value is that
  value and a group of only nulls is null, under every method;
- test_the_group_by_shortcut: `group_by("g").quantile(q, interpolation)`
  reduces x and y by each method;
- test_the_default_is_nearest: `quantile(q)` and `group_by().quantile(q)`
  with no interpolation answer "nearest", polars' default;
- test_polars_docstring_example;
- test_no_row_is_null: over a filter no row passes, every method is null.

The test is of the `run/` family (python/tests/BUCK):
`pl_quantile_methods_run_test` runs on the real libkomira on each supported
minor (`pl_quantile_methods_run_test_py311`, ...), with the generated plan
modules, protobuf 7.36.2 and pyarrow.

    test_pl_quantile_methods_run.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.parquet as pq

import komira
import komira.pl as kpl
from komira import _native

COLUMNS = {
    "g": (pa.string(), ["a", "a", "a", "a", "a", "a", "b", "b", "b", "c", "d"]),
    "k": (pa.int64(), [1, 1, 1, 1, 1, 1, 2, 2, 2, 3, 4]),
    "x": (pa.int64(), [3, None, 1, 3, 8, 6, 5, None, 2, None, 7]),
    "y": (pa.float64(), [2.5, None, -1.0, 2.5, 4.0, 0.25, None, 1.5, -0.75, None, 7.25]),
}
QS = (0.0, 0.25, 0.375, 0.5, 0.625, 1.0)
METHODS = ("nearest", "lower", "higher", "midpoint", "linear")
NONE = [None] * len(QS)

# polars' answer of each method, per column, over every row ("all") and per
# group, one value per fraction of QS, worked by hand from the rule above.
ANSWERS = {
    "nearest": {
        "x": {
            "all": [1.0, 3.0, 3.0, 5.0, 5.0, 8.0],
            "a": [1.0, 3.0, 3.0, 3.0, 6.0, 8.0],
            "b": [2.0, 2.0, 2.0, 5.0, 5.0, 5.0],
            "c": NONE,
            "d": [7.0] * 6,
        },
        "y": {
            "all": [-1.0, 0.25, 1.5, 2.5, 2.5, 7.25],
            "a": [-1.0, 0.25, 2.5, 2.5, 2.5, 4.0],
            "b": [-0.75, -0.75, -0.75, 1.5, 1.5, 1.5],
            "c": NONE,
            "d": [7.25] * 6,
        },
    },
    "lower": {
        "x": {
            "all": [1.0, 2.0, 3.0, 3.0, 5.0, 8.0],
            "a": [1.0, 3.0, 3.0, 3.0, 3.0, 8.0],
            "b": [2.0, 2.0, 2.0, 2.0, 2.0, 5.0],
            "c": NONE,
            "d": [7.0] * 6,
        },
        "y": {
            "all": [-1.0, -0.75, 0.25, 1.5, 2.5, 7.25],
            "a": [-1.0, 0.25, 0.25, 2.5, 2.5, 4.0],
            "b": [-0.75, -0.75, -0.75, -0.75, -0.75, 1.5],
            "c": NONE,
            "d": [7.25] * 6,
        },
    },
    "higher": {
        "x": {
            "all": [1.0, 3.0, 3.0, 5.0, 6.0, 8.0],
            "a": [1.0, 3.0, 3.0, 3.0, 6.0, 8.0],
            "b": [2.0, 5.0, 5.0, 5.0, 5.0, 5.0],
            "c": NONE,
            "d": [7.0] * 6,
        },
        "y": {
            "all": [-1.0, 0.25, 1.5, 2.5, 2.5, 7.25],
            "a": [-1.0, 0.25, 2.5, 2.5, 2.5, 4.0],
            "b": [-0.75, 1.5, 1.5, 1.5, 1.5, 1.5],
            "c": NONE,
            "d": [7.25] * 6,
        },
    },
    "midpoint": {
        "x": {
            "all": [1.0, 2.5, 3.0, 4.0, 5.5, 8.0],
            "a": [1.0, 3.0, 3.0, 3.0, 4.5, 8.0],
            "b": [2.0, 3.5, 3.5, 3.5, 3.5, 5.0],
            "c": NONE,
            "d": [7.0] * 6,
        },
        "y": {
            "all": [-1.0, -0.25, 0.875, 2.0, 2.5, 7.25],
            "a": [-1.0, 0.25, 1.375, 2.5, 2.5, 4.0],
            "b": [-0.75, 0.375, 0.375, 0.375, 0.375, 1.5],
            "c": NONE,
            "d": [7.25] * 6,
        },
    },
    "linear": {
        "x": {
            "all": [1.0, 2.75, 3.0, 4.0, 5.375, 8.0],
            "a": [1.0, 3.0, 3.0, 3.0, 4.5, 8.0],
            "b": [2.0, 2.75, 3.125, 3.5, 3.875, 5.0],
            "c": NONE,
            "d": [7.0] * 6,
        },
        "y": {
            "all": [-1.0, 0.0, 1.03125, 2.0, 2.5, 7.25],
            "a": [-1.0, 0.25, 1.375, 2.5, 2.5, 4.0],
            "b": [-0.75, -0.1875, 0.09375, 0.375, 0.65625, 1.5],
            "c": NONE,
            "d": [7.25] * 6,
        },
    },
}
GROUPS = ("a", "b", "c", "d")


def table():
    return pa.table({name: pa.array(values, type=t) for name, (t, values) in COLUMNS.items()})


def quantiles(column, how):
    """`column`'s quantile at each fraction of QS by `how`, as `q0`, `q1`, ..."""
    return [kpl.col(column).quantile(q, interpolation=how).alias(f"q{i}") for i, q in enumerate(QS)]


def cells(table):
    """The rows of the Arrow table `table`'s columns q0, q1, ... as lists. A
    collected result is read once, so each test takes its table first."""
    rows = table.to_pylist()
    return [[row[f"q{i}"] for i in range(len(QS))] for row in rows]


def test_each_method_over_every_row(path):
    lf = kpl.scan_parquet(path)
    for how in METHODS:
        for column in ("x", "y"):
            got = lf.select(quantiles(column, how)).collect().to_arrow()
            types = [f.type for f in got.schema]
            assert types == [pa.float64()] * len(QS), types
            want = ANSWERS[how][column]["all"]
            have = cells(got)
            assert have == [want], (how, column, have, want)


def test_each_method_per_group(path):
    lf = kpl.scan_parquet(path)
    for key, names in (("g", GROUPS), ("k", (1, 2, 3, 4))):
        for how in METHODS:
            for column in ("x", "y"):
                got = lf.group_by(key).agg(quantiles(column, how)).sort(key).collect().to_arrow()
                keys = got.column(key).to_pylist()
                assert keys == list(names), (key, keys)
                want = [ANSWERS[how][column][g] for g in GROUPS]
                have = cells(got)
                assert have == want, (key, how, column, have, want)


def test_the_group_by_shortcut(path):
    lf = kpl.scan_parquet(path).select("g", "x", "y")
    for how in METHODS:
        for i, q in enumerate(QS):
            got = lf.group_by("g").quantile(q, how).sort("g").collect().to_arrow().to_pylist()
            want = [
                {"g": g, "x": ANSWERS[how]["x"][g][i], "y": ANSWERS[how]["y"][g][i]} for g in GROUPS
            ]
            assert got == want, (how, q, got, want)


def test_the_default_is_nearest(path):
    lf = kpl.scan_parquet(path)
    got = lf.select([kpl.col("x").quantile(q).alias(f"q{i}") for i, q in enumerate(QS)]).collect().to_arrow()
    have = cells(got)
    assert have == [ANSWERS["nearest"]["x"]["all"]], have
    for i, q in enumerate(QS):
        short = lf.select("g", "y").group_by("g").quantile(q).sort("g").collect().to_arrow().to_pylist()
        assert short == [{"g": g, "y": ANSWERS["nearest"]["y"][g][i]} for g in GROUPS], (q, short)


def test_polars_docstring_example(work):
    path = os.path.join(work, "a.parquet")
    pq.write_table(pa.table({"a": pa.array([0, 1, 2, 3, 4, 5], type=pa.int64())}), path)
    lf = kpl.scan_parquet(path)
    got = lf.select([kpl.col("a").quantile(0.3, how).alias(how) for how in METHODS]).collect().to_arrow().to_pylist()
    assert got == [{"nearest": 2.0, "lower": 1.0, "higher": 2.0, "midpoint": 1.5, "linear": 1.5}], got


def test_no_row_is_null(path):
    lf = kpl.scan_parquet(path).filter(kpl.col("k") > 100)
    for how in METHODS:
        got = lf.select(quantiles("x", how) + [kpl.col("y").quantile(0.5, how).alias("y")]).collect()
        assert got.to_arrow().to_pylist() == [dict({f"q{i}": None for i in range(len(QS))}, y=None)], how


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, "t.parquet")
        pq.write_table(table(), path)
        tests = [
            (test_each_method_over_every_row, path),
            (test_each_method_per_group, path),
            (test_the_group_by_shortcut, path),
            (test_the_default_is_nearest, path),
            (test_polars_docstring_example, work),
            (test_no_row_is_null, path),
        ]
        for test, arg in tests:
            test(arg)
            print("ok", test.__name__)
    print("pl quantile methods: {} cases over libkomira {}".format(len(tests), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])

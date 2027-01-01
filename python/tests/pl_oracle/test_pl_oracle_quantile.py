"""komira.pl's `quantile(q, interpolation)` beside polars itself: for each of
"nearest", "lower", "higher", "midpoint" and "linear", komira's answer is the
pinned polars' answer, value for value, over every row, per group under a
string and an integer key, and by the `group_by().quantile` shortcut, and
`quantile(q)` with no interpolation is polars' default.

The table is the one python/tests/run/test_pl_quantile_methods_run.py holds
to answers worked by hand from polars' rule: groups with ties, nulls, one
value and only nulls, and fractions whose index falls on a tie, half way
between two values, between two values and on a value.

- test_each_method_over_every_row_is_polars
- test_each_method_per_group_is_polars
- test_the_group_by_shortcut_is_polars
- test_the_default_is_polars_default

The test is of the `pl_oracle/` family (python/tests/BUCK): CPython 3.13
alone, the one minor with a pinned polars (1.44.2), on the real libkomira,
with the generated plan modules, protobuf, polars and pyarrow.

    test_pl_oracle_quantile.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import argparse
import os
import sys
import tempfile

import polars as pl
import pyarrow as pa
import pyarrow.parquet as pq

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


def table():
    return pa.table({name: pa.array(values, type=t) for name, (t, values) in COLUMNS.items()})


def quantiles(lib, how):
    """The quantile of x and of y at each fraction of QS by `how`, in `lib`
    (komira.pl or polars); with `how` None, by the default."""
    out = []
    for column in ("x", "y"):
        for i, q in enumerate(QS):
            e = lib.col(column)
            e = e.quantile(q) if how is None else e.quantile(q, interpolation=how)
            out.append(e.alias(f"{column}{i}"))
    return out


def test_each_method_over_every_row_is_polars(path, df):
    for how in (*METHODS, None):
        got = kpl.scan_parquet(path).select(quantiles(kpl, how)).collect().to_arrow().to_pylist()
        want = df.select(quantiles(pl, how)).to_dicts()
        assert got == want, (how, got, want)


def test_each_method_per_group_is_polars(path, df):
    for key in ("g", "k"):
        for how in (*METHODS, None):
            got = (
                kpl.scan_parquet(path).group_by(key).agg(quantiles(kpl, how)).sort(key).collect().to_arrow().to_pylist()
            )
            want = df.group_by(key).agg(quantiles(pl, how)).sort(key).to_dicts()
            assert got == want, (key, how, got, want)


def test_the_group_by_shortcut_is_polars(path, df):
    for how in METHODS:
        for q in QS:
            got = (
                kpl.scan_parquet(path)
                .select("g", "x", "y")
                .group_by("g")
                .quantile(q, how)
                .sort("g")
                .collect()
                .to_arrow()
                .to_pylist()
            )
            want = df.select("g", "x", "y").group_by("g").quantile(q, how).sort("g").to_dicts()
            assert got == want, (how, q, got, want)


def test_the_default_is_polars_default(path, df):
    for q in QS:
        got = kpl.scan_parquet(path).select("g", "x").group_by("g").quantile(q).sort("g").collect()
        want = df.select("g", "x").group_by("g").quantile(q).sort("g").to_dicts()
        assert got.to_arrow().to_pylist() == want, (q, want)


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, "t.parquet")
        pq.write_table(table(), path)
        df = pl.from_arrow(table())
        for test in (
            test_each_method_over_every_row_is_polars,
            test_each_method_per_group_is_polars,
            test_the_group_by_shortcut_is_polars,
            test_the_default_is_polars_default,
        ):
            test(path, df)
            print("ok", test.__name__)
    print("pl_oracle_quantile: komira's quantile is polars' by every method")


if __name__ == "__main__":
    main(sys.argv[1:])

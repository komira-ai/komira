"""The median, the standard deviation, the variance and the quantile of the
pandas- and polars-shaped frames, on the real libkomira, against answers the
pinned DuckDB committed: `//src/tests/helpers/komira_test_oracle:frame_stats`
writes `stats.parquet` (a group key `k`, an integer column `x` and a float
column `f`, with NULLs) and `answers.parquet` (DuckDB's median, stddev_samp,
var_samp, stddev_pop, var_pop and quantile_cont at 0, 0.25, 0.9 and 1 of each
column, over every row, per group and over no row) as a build action that
runs no komira code. This test reads both and computes nothing itself.

Each test is one verb, through every spelling the frames have of it:

- `test_median_equals_duckdb`: `Series.median()`, `DataFrame.median()`,
  `GroupBy.median()`, `agg(("x", "median"))`, and polars' `Expr.median()` in
  `select` and in `group_by().agg`, and `LazyGroupBy.median()`;
- `test_std_equals_duckdb` and `test_var_equals_duckdb`: `ddof=1` (the
  default, the sample one) and `ddof=0` (the population one) of
  `Series.std()`/`var()`, `DataFrame`'s and `GroupBy`'s, and polars'
  `Expr.std()`/`var()` in `select` and in `group_by().agg`;
- `test_quantile_equals_duckdb`: `Series.quantile(q)`,
  `DataFrame.quantile(q)`, `GroupBy.quantile(q)`, `agg(("x", "quantile"))`
  (q = 0.5), polars' `Expr.quantile(q, interpolation="linear")` in `select`
  and in `group_by().agg`, and `LazyGroupBy.quantile(q, "linear")`, at
  q = 0, 0.25, 0.9 and 1.

Every test covers the edges the oracle's table has: NULLs among the values
(skipped), an odd and an even count (the median and the quantiles
interpolate between the two middle values), a group of one value (the sample
deviation and variance are missing, the population ones 0.0), a group of only
NULLs (every statistic is missing), and no row at all (a filter no row
passes: missing). A frame's missing answer is None, and a Series', a Python
float, is NaN, as pandas gives.

The median and the quantiles are compared bit for bit: they sort and
interpolate one value pair, whatever the workers. The deviations and the
variances are compared to 1e-12 relative, since the engine merges the
workers' partial folds in an order a one-pass DuckDB does not have
(docs/design/query_semantics.md, section 2.11).

    test_frame_statistics_answers.py --lib-dir <dir> [--runtime-dir <dir>]

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`, and
`<dir>/frame_stats/` holds the oracle's two files.
"""

import math
import os
import sys

from komira import _native

QUANTILES = {"q0": 0.0, "q25": 0.25, "q90": 0.9, "q100": 1.0}
COLUMNS = ("x", "f")
GROUPS = (1, 2, 3, 4, 5)
# A filter no row passes: every key is from 1 to 5.
NONE = 100


class Oracle:
    """DuckDB's answers, by (scope, k, column) to their row."""

    def __init__(self, lib_dir):
        import pyarrow.parquet as pq

        self.stats = os.path.join(lib_dir, "frame_stats", "stats.parquet")
        rows = pq.read_table(os.path.join(lib_dir, "frame_stats", "answers.parquet")).to_pylist()
        self.rows = {(r["scope"], r["k"], r["col"]): r for r in rows}

    def all(self, column, stat):
        return self.rows[("all", None, column)][stat]

    def group(self, k, column, stat):
        return self.rows[("group", k, column)][stat]

    def none(self, column, stat):
        return self.rows[("none", None, column)][stat]


def same(got, want, exact):
    """Whether a frame's answer `got` is DuckDB's `want`: None for None, and
    a number bit for bit (`exact`) or to 1e-12 relative."""
    if want is None:
        return got is None
    if got is None or type(got) is not float:
        return False
    if exact:
        return got == want and math.copysign(1.0, got) == math.copysign(1.0, want)
    return math.isclose(got, want, rel_tol=1e-12, abs_tol=0.0)


def same_scalar(got, want, exact):
    """A Series' answer: a Python float, NaN where DuckDB's is NULL."""
    if want is None:
        return type(got) is float and math.isnan(got)
    return same(got, want, exact)


class Check:
    """Collects every difference, so a run names them all at once."""

    def __init__(self, verb):
        self.verb = verb
        self.problems = []

    def one(self, what, got, want, exact, scalar=False):
        ok = same_scalar(got, want, exact) if scalar else same(got, want, exact)
        if not ok:
            self.problems.append(f"{what}: got {got!r}, DuckDB {want!r}")

    def done(self):
        assert not self.problems, f"{self.verb}: {len(self.problems)} differ:\n" + "\n".join(self.problems)


def rows_by_key(table):
    """A grouped answer as {k: row}."""
    return {r["k"]: r for r in table.to_pylist()}


def one_row(table):
    rows = table.to_pylist()
    assert len(rows) == 1, rows
    return rows[0]


def frames(oracle, session):
    import komira
    import komira.pl as kpl

    df = komira.read_parquet(oracle.stats, session=session)
    lf = kpl.scan_parquet(oracle.stats, session=session)
    return df, lf


def check_pandas(check, oracle, df, stat, exact, reduce, scalar, name):
    """`reduce(frame)` of the pandas-shaped frame (one row per group, or one
    row), and `scalar(series)` of each column, against `stat`."""
    import komira

    assert isinstance(df, komira.DataFrame)
    whole = one_row(reduce(df[["x", "f"]]).materialize().to_arrow())
    empty = one_row(reduce(df[df["k"] > NONE][["x", "f"]]).materialize().to_arrow())
    grouped = rows_by_key(reduce(df.groupby("k")).materialize().to_arrow())
    assert sorted(grouped) == list(GROUPS), sorted(grouped)
    for c in COLUMNS:
        check.one(f"df[['x', 'f']].{name} {c}", whole[c], oracle.all(c, stat), exact)
        check.one(f"no row: df[...].{name} {c}", empty[c], oracle.none(c, stat), exact)
        for k in GROUPS:
            check.one(f"df.groupby('k').{name} k={k} {c}", grouped[k][c], oracle.group(k, c, stat), exact)
        check.one(f"df[{c!r}].{name}", scalar(df[c]), oracle.all(c, stat), exact, scalar=True)
        check.one(f"no row: df[...][{c!r}].{name}", scalar(df[df["k"] > NONE][c]), oracle.none(c, stat), exact, True)
        check.one(
            f"one group: df[k == 3][{c!r}].{name}", scalar(df[df["k"] == 3][c]), oracle.group(3, c, stat), exact, True
        )
        check.one(
            f"only NULLs: df[k == 4][{c!r}].{name}", scalar(df[df["k"] == 4][c]), oracle.group(4, c, stat), exact, True
        )


def check_polars(check, oracle, lf, stat, exact, expr, name, shortcut=None):
    """`expr(col)` in a select and in group_by().agg, and the group_by
    `shortcut(groups)` if there is one, against `stat`."""
    import komira.pl as kpl

    whole = one_row(lf.select(*[expr(kpl.col(c)) for c in COLUMNS]).collect().to_arrow())
    empty = one_row(lf.filter(kpl.col("k") > NONE).select(*[expr(kpl.col(c)) for c in COLUMNS]).collect().to_arrow())
    grouped = rows_by_key(lf.group_by("k").agg(*[expr(kpl.col(c)) for c in COLUMNS]).collect().to_arrow())
    assert sorted(grouped) == list(GROUPS), sorted(grouped)
    for c in COLUMNS:
        check.one(f"select(col({c!r}).{name})", whole[c], oracle.all(c, stat), exact)
        check.one(f"no row: select(col({c!r}).{name})", empty[c], oracle.none(c, stat), exact)
        for k in GROUPS:
            check.one(f"group_by('k').agg(col({c!r}).{name}) k={k}", grouped[k][c], oracle.group(k, c, stat), exact)
    if shortcut is not None:
        short = rows_by_key(shortcut(lf.group_by("k")).collect().to_arrow())
        for c in COLUMNS:
            for k in GROUPS:
                check.one(f"group_by('k').{name} k={k} {c}", short[k][c], oracle.group(k, c, stat), exact)


def test_median_equals_duckdb(oracle):
    import komira

    check = Check("median")
    with komira.Session() as session:
        df, lf = frames(oracle, session)
        check_pandas(check, oracle, df, "median", True, lambda f: f.median(), lambda s: s.median(), "median()")
        named = rows_by_key(df.groupby("k").agg(x=("x", "median"), f=("f", "median")).materialize().to_arrow())
        for c in COLUMNS:
            for k in GROUPS:
                check.one(f"agg({c}=({c!r}, 'median')) k={k}", named[k][c], oracle.group(k, c, "median"), True)
        check_polars(check, oracle, lf, "median", True, lambda e: e.median(), "median()", lambda g: g.median())
    check.done()


def spread(oracle, verb, stats):
    """`std` or `var` (`verb`), whose DuckDB answers are `stats` by ddof."""
    import komira
    import komira.pl as kpl

    check = Check(verb)
    with komira.Session() as session:
        df, lf = frames(oracle, session)
        for ddof, stat in stats.items():
            name = f"{verb}(ddof={ddof})"
            check_pandas(
                check,
                oracle,
                df,
                stat,
                False,
                lambda f, d=ddof: getattr(f, verb)(ddof=d),
                lambda s, d=ddof: getattr(s, verb)(ddof=d),
                name,
            )
            check_polars(check, oracle, lf, stat, False, lambda e, d=ddof: getattr(e, verb)(ddof=d), name)
        # The default is the sample one.
        check.one(f"df['x'].{verb}()", getattr(df["x"], verb)(), oracle.all("x", stats[1]), False, scalar=True)
        default = one_row(lf.select(getattr(kpl.col("x"), verb)()).collect().to_arrow())
        check.one(f"select(col('x').{verb}())", default["x"], oracle.all("x", stats[1]), False)
    check.done()


def test_std_equals_duckdb(oracle):
    spread(oracle, "std", {1: "std", 0: "std_pop"})


def test_var_equals_duckdb(oracle):
    spread(oracle, "var", {1: "var", 0: "var_pop"})


def test_quantile_equals_duckdb(oracle):
    import komira

    check = Check("quantile")
    with komira.Session() as session:
        df, lf = frames(oracle, session)
        for stat, q in QUANTILES.items():
            name = f"quantile({q})"
            check_pandas(
                check, oracle, df, stat, True, lambda f, q=q: f.quantile(q), lambda s, q=q: s.quantile(q), name
            )
            check_polars(
                check,
                oracle,
                lf,
                stat,
                True,
                lambda e, q=q: e.quantile(q, interpolation="linear"),
                f"quantile({q}, interpolation='linear')",
                lambda g, q=q: g.quantile(q, "linear"),
            )
        # A quantile named in agg() is pandas' default fraction, 0.5: the median.
        named = rows_by_key(df.groupby("k").agg(x=("x", "quantile"), f=("f", "quantile")).materialize().to_arrow())
        for c in COLUMNS:
            for k in GROUPS:
                check.one(f"agg({c}=({c!r}, 'quantile')) k={k}", named[k][c], oracle.group(k, c, "median"), True)
        check.one("df['x'].quantile()", df["x"].quantile(), oracle.all("x", "median"), True, scalar=True)
    check.done()


TESTS = [
    test_median_equals_duckdb,
    test_std_equals_duckdb,
    test_var_equals_duckdb,
    test_quantile_equals_duckdb,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    oracle = Oracle(lib_dir)
    for test in TESTS:
        test(oracle)
    print(f"frame statistics: {len(TESTS)} verbs equal the pinned DuckDB's committed answers")


if __name__ == "__main__":
    main(sys.argv[1:])

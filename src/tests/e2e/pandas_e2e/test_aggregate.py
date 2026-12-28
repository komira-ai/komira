"""(pandas, aggregate) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover the whole frame's sum, mean, min,
max, count, size and nunique, named, over columns with missing values; the
per-column `sum`, `min` and `max` of the frame; and the same over no rows,
where a sum is 0 and a minimum missing. komira answers a one-row frame, pandas
a scalar or a Series, so each case gives pandas the one-row frame its own
reductions make.

    test_aggregate.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "named",
        lambda P, d, o: d.agg(
            total=("v", "sum"),
            mean=("v", "mean"),
            lo=("k", "min"),
            hi=("k", "max"),
            c=("k", "count"),
            rows=("n", "size"),
            u=("k", "nunique"),
        ),
        False,
        lambda P, d, o: P.DataFrame(
            {
                "total": [d["v"].sum()],
                "mean": [d["v"].mean()],
                "lo": [d["k"].min()],
                "hi": [d["k"].max()],
                "c": [d["k"].count()],
                "rows": [len(d)],
                "u": [d["k"].nunique()],
            }
        ),
    ),
    Case("sum", lambda P, d, o: d[["k", "v", "i32"]].sum(), False, lambda P, d, o: d[["k", "v", "i32"]].sum().to_frame().T),
    Case("min", lambda P, d, o: d[["k", "v"]].min(), False, lambda P, d, o: d[["k", "v"]].min().to_frame().T),
    Case("max", lambda P, d, o: d[["k", "v"]].max(), False, lambda P, d, o: d[["k", "v"]].max().to_frame().T),
    Case(
        "over_no_rows",
        lambda P, d, o: d[d["n"] > 100].agg(total=("v", "sum"), lo=("k", "min"), c=("k", "count")),
        False,
        lambda P, d, o: (lambda e: P.DataFrame({"total": [e["v"].sum()], "lo": [e["k"].min()], "c": [e["k"].count()]}))(
            d[d["n"] > 100]
        ),
    ),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "aggregate", cases=CASES)

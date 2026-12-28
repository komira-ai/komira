"""(pandas, window) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover over a frame sorted on its unique
key: `cumsum`, `cummax` and `cummin` (a missing value stays missing at its
row), `rolling(2, min_periods=1).mean()`, and per group of a string key
`rank(method="min")`, `rank(method="dense")` and `transform("sum")`, every row
kept.

    test_window.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "cumulative_and_rolling",
        lambda P, d, o: (lambda s: s.assign(
            cs=s["v"].cumsum(),
            cmax=s["k"].cummax(),
            cmin=s["v"].cummin(),
            ro=s["v"].rolling(2, min_periods=1).mean(),
        )[["n", "v", "k", "cs", "cmax", "cmin", "ro"]])(d.sort_values("n")),
        True,
    ),
    Case(
        "per_group",
        lambda P, d, o: (lambda s: s.assign(
            rk=s.groupby("s")["i32"].rank(method="min"),
            dn=s.groupby("s")["i32"].rank(method="dense"),
            tr=s.groupby("s")["i32"].transform("sum"),
        )[["n", "s", "rk", "dn", "tr"]])(d.sort_values("n")),
        True,
    ),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "window", cases=CASES)

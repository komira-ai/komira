"""(pandas, topn) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover the first rows of a sort,
`sort_values(...).head(n)`, descending and ascending over keys with missing
values (which sort last in both directions).

    test_topn.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("largest_three", lambda P, d, o: d.sort_values(["v", "n"], ascending=[False, True]).head(3), True),
    Case("smallest_four", lambda P, d, o: d.sort_values(["k", "n"]).head(4), True),
    Case("over_a_filter", lambda P, d, o: d[d["flag"]].sort_values(["i32", "n"], ascending=False).head(2), True),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "topn", cases=CASES)

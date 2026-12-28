"""(pandas, union) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `concat` of two overlapping filters
of the frame (every row of each, a union all), and of a frame with itself.

    test_union.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("overlapping", lambda P, d, o: P.concat([d[d["n"] < 8], d[d["n"] > 4]]), False),
    Case("with_itself", lambda P, d, o: P.concat([d[["n", "s"]], d[["n", "s"]]]), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "union", cases=CASES)

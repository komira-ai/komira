"""(pandas, join_cross) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `merge(how="cross")` of a filtered
left frame and the right frame, the column named on both sides suffixed.

    test_join_cross.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("cross", lambda P, d, o: d[d["n"] < 4][["n", "v"]].merge(o[["j", "v"]], how="cross"), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "join_cross", cases=CASES)

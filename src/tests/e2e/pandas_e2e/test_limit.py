"""(pandas, limit) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `head` and `tail` of a sorted frame,
`head(0)` (the columns and no row), and a head longer than the frame.

    test_limit.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("head", lambda P, d, o: d.sort_values("n").head(5), True),
    Case("tail", lambda P, d, o: d.sort_values("n").tail(3), True),
    Case("head_zero", lambda P, d, o: d.sort_values("n").head(0), True),
    Case("head_past_the_end", lambda P, d, o: d.sort_values("n").head(100), True),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "limit", cases=CASES)

"""(pandas, in_list) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `isin` with a list of integers over
a column with missing values (a missing value is in no list), of strings with
a non-ASCII value, of floats, an empty list, and `isin` as a computed column
of a column never missing.

    test_in_list.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("ints", lambda P, d, o: d[d["k"].isin([-4, 0, 6, 100])], False),
    Case("strings", lambda P, d, o: d[d["s"].isin(["alpha", "été"])], False),
    Case("floats", lambda P, d, o: d[d["v"].isin([0.25, -0.5])], False),
    Case("empty_list", lambda P, d, o: d[d["k"].isin([])], False),
    Case("computed", lambda P, d, o: d.assign(m=d["n"].isin([1, 2, 3, 12]))[["n", "m"]], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "in_list", cases=CASES)

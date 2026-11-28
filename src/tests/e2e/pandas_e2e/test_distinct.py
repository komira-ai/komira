"""(pandas, distinct) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `drop_duplicates` of whole rows of a
projection, of a column with missing values (a missing value is one value),
with `keep="last"`, and with `keep=False` (only the rows no other row equals).

    test_distinct.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("rows", lambda P, d, o: d[["s", "flag"]].drop_duplicates(), False),
    Case("with_missing", lambda P, d, o: d[["k"]].drop_duplicates(), False),
    Case("keep_last", lambda P, d, o: d[["s", "flag"]].drop_duplicates(keep="last"), False),
    Case("keep_none", lambda P, d, o: d[["s", "flag"]].drop_duplicates(keep=False), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "distinct", cases=CASES)

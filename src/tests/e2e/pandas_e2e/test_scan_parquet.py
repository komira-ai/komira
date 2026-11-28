"""(pandas, scan_parquet) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover the left file read whole, as a
multiset of rows and sorted on its unique key, and the right file
read whole.

    test_scan_parquet.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("whole_file", lambda P, d, o: d, False),
    Case("whole_file_sorted", lambda P, d, o: d.sort_values("n"), True),
    Case("right_file", lambda P, d, o: o, False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "scan_parquet", cases=CASES)

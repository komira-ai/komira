"""(pandas, sort) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `sort_values` by an integer key with
missing values (last by default, in either direction, and first with
`na_position="first"`), by a float, by strings with a non-ASCII value, by a
boolean, and by keys in mixed directions; the unique `n` is always the last
key, so the order is total.

    test_sort.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("int_ascending", lambda P, d, o: d.sort_values(["k", "n"]), True),
    Case("int_descending_missing_last", lambda P, d, o: d.sort_values(["k", "n"], ascending=False), True),
    Case("missing_first", lambda P, d, o: d.sort_values(["k", "n"], na_position="first"), True),
    Case("float", lambda P, d, o: d.sort_values(["v", "n"]), True),
    Case("strings", lambda P, d, o: d.sort_values(["s", "n"]), True),
    Case("bool", lambda P, d, o: d.sort_values(["flag", "n"]), True),
    Case("mixed_directions", lambda P, d, o: d.sort_values(["s", "n"], ascending=[False, True]), True),
    Case("then_project", lambda P, d, o: d.sort_values(["i32", "n"])[["n", "i32"]], True),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "sort", cases=CASES)

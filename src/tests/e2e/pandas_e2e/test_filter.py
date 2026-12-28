"""(pandas, filter) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover a boolean mask of a comparison on an
integer column with missing values, on a float, on a string and of two
columns; `&` and `|`; a boolean column and its `~`; a function of the frame as
the mask. A comparison with a missing value keeps no row on either side.

    test_filter.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("int_greater", lambda P, d, o: d[d["k"] > 3], False),
    Case("int_equal", lambda P, d, o: d[d["k"] == -4], False),
    Case("int32_less_or_equal", lambda P, d, o: d[d["i32"] <= 2], False),
    Case("float_less_or_equal", lambda P, d, o: d[d["v"] <= 0.25], False),
    Case("string_equal", lambda P, d, o: d[d["s"] == "beta"], False),
    Case("string_non_ascii", lambda P, d, o: d[d["s"] == "été"], False),
    Case("two_columns_compared", lambda P, d, o: d[d["k"] > d["n"]], False),
    Case("and", lambda P, d, o: d[(d["k"] > 0) & (d["v"] < 1.0)], False),
    Case("or", lambda P, d, o: d[(d["k"] >= 6) | (d["s"] == "alpha")], False),
    Case("bool_column", lambda P, d, o: d[d["flag"]], False),
    Case("negated_bool_column", lambda P, d, o: d[~d["flag"]], False),
    Case("function_of_the_frame", lambda P, d, o: d[lambda f: f["v"] > 0], False),
    Case("filter_then_sort", lambda P, d, o: d[d["i32"] > 0].sort_values("n"), True),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "filter", cases=CASES)

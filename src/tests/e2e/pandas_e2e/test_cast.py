"""(pandas, cast) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `astype` of an integer column with
missing values to float64, of int32 to int64 and to float64, of an integer to
string, and of int32, with zeros, to bool.

    test_cast.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "astype",
        lambda P, d, o: d.assign(
            kf=d["k"].astype("float64"),
            il=d["i32"].astype("int64"),
            idbl=d["i32"].astype("float64"),
            ns=d["n"].astype("string"),
            ib=d["i32"].astype("bool"),
        )[["n", "kf", "il", "idbl", "ns", "ib"]],
        False,
    ),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "cast", cases=CASES)

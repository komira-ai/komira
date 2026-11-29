"""(pandas, string_functions) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `str.lower`, `upper`, `len`,
`startswith`, `endswith`, a literal `contains` and `replace`, `slice` and
`pad` over strings with a non-ASCII value, and a literal `contains` as a mask.

    test_string_functions.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "functions",
        lambda P, d, o: d.assign(
            lo=d["s"].str.lower(),
            up=d["s"].str.upper(),
            ln=d["s"].str.len(),
            sw=d["s"].str.startswith("al"),
            ew=d["s"].str.endswith("a"),
            ct=d["s"].str.contains("et", regex=False),
            rp=d["s"].str.replace("a", "A", regex=False),
            sl=d["s"].str.slice(1, 3),
            pd=d["s"].str.pad(8, side="right", fillchar="-"),
        )[["n", "lo", "up", "ln", "sw", "ew", "ct", "rp", "sl", "pd"]],
        False,
    ),
    Case("contains_as_mask", lambda P, d, o: d[d["s"].str.contains("ta", regex=False)], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "string_functions", cases=CASES)

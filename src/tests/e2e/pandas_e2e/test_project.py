"""(pandas, project) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover a list of columns in another order,
one column, after a filter, and `rename`, `add_prefix` and `add_suffix`.

    test_project.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("reordered", lambda P, d, o: d[["s", "n", "k"]], False),
    Case("one_column", lambda P, d, o: d[["flag"]], False),
    Case("filter_then_project", lambda P, d, o: d[d["n"] > 6][["n", "s"]], False),
    Case("rename", lambda P, d, o: d.rename(columns={"k": "key", "s": "text"}), False),
    Case("add_prefix", lambda P, d, o: d[["n", "v"]].add_prefix("p_"), False),
    Case("add_suffix", lambda P, d, o: d[["n", "v"]].add_suffix("_q"), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "project", cases=CASES)

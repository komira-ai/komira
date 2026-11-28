"""(polars, scan_csv) of the surface capability matrix: komira.pl answers as polars does.

A CSV file with a semicolon separator, a header and an empty field, scanned
by komira.pl's scan_csv and by polars' with the same separator: the scan's
column names are the header's before anything runs, and a filter and a
computed column over it give polars' frame (polars_oracle.py says how frames
are compared; the empty field is a null in both).

    test_scan_csv.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import os
import sys

import polars as pl

import komira.pl as kpl
import polars_oracle


def semicolon_file(session, work):
    path = os.path.join(work, "people.csv")
    with open(path, "w", encoding="utf-8") as f:
        f.write("name;age\nann;31\nbob;\ncy;7\n")
    lf_k = kpl.scan_csv(path, separator=";", session=session)
    assert lf_k.columns == ["name", "age"], lf_k.columns
    program = lambda P, lf: lf.filter(P.col("name") != "cy").select("name", (P.col("age") + 1).alias("next"))
    polars_oracle.check("csv", program(kpl, lf_k), program(pl, pl.scan_csv(path, separator=";")), False)


if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "scan_csv", edges=[semicolon_file])

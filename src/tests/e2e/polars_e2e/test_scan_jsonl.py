"""(polars, scan_jsonl) of the surface capability matrix: komira.pl answers as polars does.

A JSON Lines file of four rows, with a null string and a null float, scanned
by komira.pl's scan_ndjson and by polars': a filter, a projection and a
computed column over it give polars' frame (polars_oracle.py says how frames
are compared).

    test_scan_jsonl.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import json
import os
import sys

import polars as pl

import komira.pl as kpl
import polars_oracle


def events_file(session, work):
    path = os.path.join(work, "events.ndjson")
    with open(path, "w", encoding="utf-8") as f:
        for i, (name, score) in enumerate([("a", 1.5), ("b", None), ("c", -2.0), (None, 4.25)]):
            f.write(json.dumps({"n": i, "name": name, "score": score}) + "\n")
    program = lambda P, lf: lf.filter(P.col("n") > 0).select("n", "name", (P.col("score") * 2).alias("twice"))
    polars_oracle.check("ndjson", program(kpl, kpl.scan_ndjson(path, session=session)), program(pl, pl.scan_ndjson(path)), False)


if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "scan_jsonl", edges=[events_file])

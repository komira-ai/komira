"""komira.pl's plans of the frame programs the TypeScript frame shares.

Each program of node/tests/frame_programs.ts that has a golden is written here
with komira.pl, polars' spelling of the same calls (`>` for `gt`, `&` for
`and`, `%` for `rem`, `/` for `div` over floats, `group_by` for `groupBy`),
over a scan of the trips table from a stand-in session whose
`komira_parquet_schema` answer is the table's schema. Its plan bytes must
equal the golden `<program>.hex` that the TypeScript frame's test
(node/tests/frame_goldens.test.ts) holds the TypeScript program to, so a
program is the same plan from either language. The goldens directory must
hold exactly the programs written here.

    test_frame_plan_goldens.py --golden <node/tests/fixtures/frame_plans>
"""

import argparse
import os
import sys

import komira.pl as kpl
from komira import Session
from komira._plan._wire import arrow_id, field, pb

# The trips table's path in every golden; never opened.
PATH = "/stand-in/trips.parquet"

# node/tests/frame_programs.ts, TRIPS_COLUMNS.
TRIPS_COLUMNS = [
    ("id", "int64"),
    ("zone", "string"),
    ("fare", "float64"),
    ("passengers", "int32"),
    ("tip", "float32"),
    ("paid", "bool"),
]


class StandIn(Session):
    """A session with no library whose one file is the trips table."""

    def __init__(self):
        pass

    def _parquet_schema(self, path):
        assert path == PATH, path
        fields = [field(n, arrow_id(t), True) for n, t in TRIPS_COLUMNS]
        return pb.WireSchema(fields=fields).SerializeToString()

    def close(self):
        pass


def c(name):
    return kpl.col(name)


# The programs by name, in name order: node/tests/frame_programs.ts, PROGRAMS.
PROGRAMS = {
    "aggregate_select": lambda t: t.select(
        c("fare").sum(),
        c("id").count().alias("rows"),
        c("tip").mean().alias("mean_tip"),
        c("passengers").max().alias("most"),
        c("zone").n_unique().alias("zones"),
    ),
    "arithmetic": lambda t: t.select(
        "id",
        (c("fare") * 2).alias("double"),
        (c("passengers") + 1).alias("more"),
        (c("fare") - c("tip")).alias("net"),
        (c("fare") / 4).alias("quarter"),
        (c("passengers") * c("passengers")).alias("squared"),
        (c("tip") + 1).alias("tip_more"),
    ),
    "compare": lambda t: t.select(
        "id",
        (c("fare") == 10).alias("eq"),
        (c("fare") != 10).alias("neq"),
        (c("passengers") > 2).alias("gt"),
        (c("passengers") >= c("id")).alias("gt_eq"),
        (c("tip") < 1).alias("lt"),
        (c("zone") <= kpl.lit("north")).alias("lt_eq"),
    ),
    "design_example": lambda t: t.filter(c("fare") > 10).group_by("zone").agg(c("fare").sum()),
    "filter": lambda t: t.filter(((c("fare") > 10) & c("zone").is_not_null()) | ~c("paid")),
    "filter_column": lambda t: t.filter(c("paid")),
    "group_by_agg": lambda t: t.group_by("zone").agg(
        c("fare").min().alias("least"),
        c("fare").max().alias("most"),
        c("fare").mean().alias("mean"),
        c("passengers").sum(),
        c("tip").count().alias("tips"),
        c("passengers").n_unique().alias("sizes"),
        c("paid").sum().alias("paid"),
    ),
    "group_by_len": lambda t: t.group_by(["zone", "paid"]).len(),
    "group_by_statistics": lambda t: t.group_by("zone").agg(
        c("fare").median().alias("median"),
        c("fare").std().alias("std"),
        c("tip").var().alias("var"),
    ),
    "modulo": lambda t: t.select(
        "id",
        (c("id") % 3).alias("by_three"),
        (c("passengers") % -2).alias("by_minus_two"),
        (c("id") % c("passengers")).alias("by_passengers"),
    ),
    "nulls": lambda t: t.select(
        "id",
        c("zone").is_null().alias("no_zone"),
        c("fare").is_not_null().alias("has_fare"),
    ),
    "scan_parquet": lambda t: t,
    "select": lambda t: t.select("zone", c("fare").alias("price"), "id"),
    "select_literal": lambda t: t.select("id", kpl.lit(1).alias("one"), kpl.lit(2.5).alias("half")),
}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--golden", required=True)
    golden = parser.parse_args().golden
    files = sorted(os.listdir(golden))
    want = sorted(name + ".hex" for name in PROGRAMS)
    assert files == want, f"the goldens are {files}, and the programs written here {want}"
    session = StandIn()
    failed = []
    for name, build in PROGRAMS.items():
        with open(os.path.join(golden, name + ".hex")) as f:
            expected = f.read().strip()
        got = build(kpl.scan_parquet(PATH, session=session))._encode().hex()
        if got != expected:
            failed.append(f"{name}: the plan is {got}, and the golden {expected}")
    if failed:
        sys.exit("\n".join(failed))
    print(f"ok: {len(PROGRAMS)} programs equal their goldens")


if __name__ == "__main__":
    main()

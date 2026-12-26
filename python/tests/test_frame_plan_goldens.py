"""komira.pl's plans of the frame programs the TypeScript frame shares.

Each program of node/tests/frame_programs.ts that has a golden is written here
with komira.pl, polars' spelling of the same calls (`>` for `gt`, `&` for
`and`, `%` for `rem`, `/` for `div` over floats, `group_by` for `groupBy`),
over a scan of the trips table from a stand-in session whose
`komira_parquet_schema` answer is the table's schema, or, for a program of
the table's CSV or NDJSON copy (SOURCES), whose `komira_csv_binding` or
`komira_json_binding` answer is a binding of TEXT_COLUMNS. Its plan bytes must
equal the golden `<program>.hex` that the TypeScript frame's test
(node/tests/frame_goldens.test.ts) holds the TypeScript program to, so a
program is the same plan from either language. The programs of
node/tests/reshape_programs.ts are frame_reshape_programs.py's. The goldens
directory must hold exactly the programs of the two.

    test_frame_plan_goldens.py --golden <node/tests/fixtures/frame_plans>
"""

import argparse
import os
import sys

import komira.pl as kpl
import pyarrow as pa
from komira import Session
from komira._plan._wire import arrow_id, field, pb, vocab

from frame_reshape_programs import RESHAPE_PROGRAMS

# The trips table's path in every golden; never opened.
PATH = "/stand-in/trips.parquet"
# The events table's path in every golden; never opened.
EVENTS_PATH = "/stand-in/events.parquet"
# The paths of its CSV and NDJSON copies; never opened.
CSV_PATH = "/stand-in/trips.csv"
NDJSON_PATH = "/stand-in/trips.ndjson"
# node/tests/frame_programs.ts, CSV_SEPARATOR.
CSV_SEPARATOR = ";"

# node/tests/frame_programs.ts, TRIPS_COLUMNS.
TRIPS_COLUMNS = [
    ("id", "int64"),
    ("zone", "string"),
    ("fare", "float64"),
    ("passengers", "int32"),
    ("tip", "float32"),
    ("paid", "bool"),
]

# node/tests/frame_programs.ts, EVENTS_COLUMNS.
EVENTS_COLUMNS = [
    ("id", "int64"),
    ("label", "string"),
    ("day", "date32"),
    ("due", "date32"),
    ("at", "timestamp_us"),
    ("ends", "timestamp_us"),
    ("day_text", "string"),
    ("at_text", "string"),
    ("maybe_text", "string"),
]

# node/tests/frame_programs.ts, TEXT_COLUMNS.
TEXT_COLUMNS = [
    ("id", "int64"),
    ("zone", "string"),
    ("fare", "float64"),
    ("passengers", "int64"),
    ("tip", "float64"),
    ("paid", "bool"),
]


def binding(path, kind, variant, orientation):
    """A stand-in binding of the file at `path`: TEXT_COLUMNS, each nullable
    (node/tests/frame_goldens.test.ts writes the same)."""
    fields = [field(n, arrow_id(t), True) for n, t in TEXT_COLUMNS]
    return pb.WireScanBinding(
        kind_name=kind,
        name=path,
        schema=pb.WireSchema(fields=fields),
        variant_tag=variant,
        orientation=orientation,
    ).SerializeToString()


class StandIn(Session):
    """A session with no library whose files are the trips and events
    tables. A write's plan is kept in `written`, and answered as written."""

    def __init__(self):
        self.written = None

    def _parquet_schema(self, path):
        assert path in (PATH, EVENTS_PATH), path
        columns = TRIPS_COLUMNS if path == PATH else EVENTS_COLUMNS
        fields = [field(n, arrow_id(t), True) for n, t in columns]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_write(self, plan):
        self.written = plan
        return 0

    def _csv_binding(self, path, *, delimiter, header):
        assert (path, delimiter, header) == (CSV_PATH, CSV_SEPARATOR, True), (path, delimiter, header)
        return binding(path, "csv", vocab.SOURCE_VARIANT_CSV, vocab.SOURCE_KIND_ROW)

    def _json_binding(self, path):
        assert path == NDJSON_PATH, path
        return binding(path, "json", vocab.SOURCE_VARIANT_JSON, vocab.SOURCE_KIND_COLUMNAR)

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
    "cast": lambda t: t.select(
        "id",
        c("fare").cast("int64", strict=False).alias("fare_int"),
        c("passengers").cast("float64", strict=False).alias("p_float"),
        c("tip").cast("float64", strict=False).alias("tip_wide"),
        c("id").cast("int32").alias("id_int32"),
        c("passengers").cast("string", strict=False).alias("p_text"),
        c("fare").cast("float64", strict=False).alias("same"),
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
    "dt_epoch": lambda t: t.select(
        "id",
        c("day").dt.epoch("d").alias("days"),
        c("day").dt.epoch().alias("day_us"),
        c("at").dt.epoch("s").alias("seconds"),
        c("at").dt.epoch("ms").alias("millis"),
    ),
    "dt_total": lambda t: t.select(
        "id",
        (c("ends") - c("at")).dt.total_seconds().alias("seconds"),
        (c("ends") - c("at")).dt.total_days().alias("days"),
        (c("ends") - c("at")).dt.total_days(fractional=True).alias("fraction"),
        (c("due") - c("day")).dt.total_days().alias("due_in"),
    ),
    "dt_truncate": lambda t: t.select(
        "id",
        c("day").dt.truncate("1mo").alias("month"),
        c("day").dt.truncate("1w").alias("week"),
        c("at").dt.truncate("1d").alias("at_day"),
    ),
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
    "head": lambda t: t.sort("id").head(3),
    "head_default": lambda t: t.sort("id").head(),
    "head_past_end": lambda t: t.sort("id").head(100),
    "head_then_filter": lambda t: t.sort("id", descending=True).head(6).filter(c("paid")),
    "head_zero": lambda t: t.sort("id").head(0),
    "join_anti": lambda t: t.join(t.filter(c("paid")).select("id"), on="id", how="anti"),
    "join_cross": lambda t: t.filter(c("id") < 4)
    .select("id")
    .join(t.filter(c("id") > 10).select("id", "zone"), how="cross", suffix="_other"),
    "join_full": lambda t: t.filter(c("id") < 8)
    .select("id", "zone")
    .join(t.filter(c("id") > 4).select("id", "fare"), on="id", how="full"),
    "join_full_coalesce": lambda t: t.filter(c("id") < 8)
    .select("id", "zone")
    .join(t.filter(c("id") > 4).select("id", "fare"), on="id", how="full", coalesce=True),
    "join_inner": lambda t: t.select("id", "zone", "fare").join(
        t.filter(c("passengers") > 2).select("id", "passengers", "zone"), on="id"
    ),
    "join_inner_keys": lambda t: t.select("id", "fare").join(
        t.select(c("id").alias("trip"), "tip"), left_on="id", right_on=c("trip"), how="inner"
    ),
    "join_left": lambda t: t.select("id", "fare").join(t.filter(c("paid")).select("id", "tip"), on=["id"], how="left"),
    "join_right": lambda t: t.filter(c("id") < 6).select("id", "zone").join(t.select("id", "fare"), on="id", how="right"),
    "join_semi": lambda t: t.join(t.filter(c("paid")).select("id"), on="id", how="semi"),
    "limit": lambda t: t.sort("fare", descending=True, nulls_last=True).limit(4),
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
    "scan_csv": lambda t: t,
    "scan_csv_sorted": lambda t: t.filter(c("fare") > 10).sort("id").select("id", "zone", "fare"),
    "scan_ndjson": lambda t: t,
    "scan_parquet": lambda t: t,
    "select": lambda t: t.select("zone", c("fare").alias("price"), "id"),
    "select_literal": lambda t: t.select("id", kpl.lit(1).alias("one"), kpl.lit(2.5).alias("half")),
    "sink_csv": lambda t: t.select("id", "zone", "fare"),
    "sink_ndjson": lambda t: t.select("id", "zone", "fare", "paid"),
    "sink_parquet": lambda t: t.filter(c("fare") > 10),
    "sink_parquet_snappy": lambda t: t.sort("id"),
    "sort": lambda t: t.sort(["fare", "id"]),
    "sort_descending": lambda t: t.sort(["fare", "id"], descending=True),
    "sort_nulls_last": lambda t: t.sort(["fare", "id"], nulls_last=True),
    "sort_per_key": lambda t: t.sort(
        ["zone", "fare", "id"], descending=[False, True, False], nulls_last=[True, True, False]
    ),
    "sort_then_group_by": lambda t: t.sort("id").group_by("zone").len(),
    "sort_then_select": lambda t: t.sort(["passengers", "id"], descending=True, nulls_last=True)
    .filter(c("fare").is_not_null())
    .select("id", "passengers", c("fare").alias("price")),
    "sort_then_with_columns": lambda t: t.sort("id").with_columns((c("fare") + 1).alias("fare")),
    "str_case": lambda t: t.select(
        "id",
        c("label").str.to_lowercase().alias("lower"),
        c("label").str.to_uppercase().alias("upper"),
        c("label").str.len_chars().alias("chars"),
    ),
    "str_match": lambda t: t.select(
        "id",
        c("label").str.starts_with("so").alias("starts"),
        c("label").str.ends_with("st").alias("ends"),
        c("label").str.contains("e", literal=True).alias("has_e"),
    ),
    "str_parse": lambda t: t.select(
        "id",
        c("day_text").str.to_date().alias("day"),
        c("at_text").str.to_datetime().alias("at"),
        c("maybe_text").str.strptime(pa.date32(), "%d/%m/%Y", strict=False).alias("maybe"),
    ),
    "str_split": lambda t: t.select("id", c("label").str.split("-").alias("parts")),
    "str_strip": lambda t: t.select(
        "id",
        c("label").str.strip_chars().alias("both"),
        c("label").str.strip_chars_start(" ").alias("start"),
        c("label").str.strip_chars_end("t ").alias("end"),
    ),
    "window_broadcast": lambda t: t.select("id", "fare", c("fare").sum().alias("total"), c("passengers").count().alias("n")),
    "window_cum_over": lambda t: t.with_columns(c("fare").cum_sum().over("zone", order_by="id").alias("zone_run")),
    "window_cumulative": lambda t: t.sort("id").with_columns(
        c("fare").cum_sum().alias("run_fare"),
        c("passengers").cum_count().alias("run_n"),
        c("passengers").cum_min().alias("low"),
        c("passengers").cum_max(reverse=True).alias("high_back"),
    ),
    "window_fill": lambda t: t.sort("id").select(
        "id",
        "fare",
        c("fare").forward_fill().alias("ffill"),
        c("fare").backward_fill().alias("bfill"),
        c("fare").interpolate().alias("line"),
    ),
    "window_filter": lambda t: t.filter(c("fare") > c("fare").mean()),
    "window_over": lambda t: t.with_columns(
        c("fare").sum().over("zone").alias("zone_fare"),
        c("passengers").mean().over(c("zone")).alias("zone_mean"),
        c("passengers").max().over("zone", "paid").alias("most"),
    ),
    "window_rank": lambda t: t.select(
        "id",
        c("passengers").rank("min").alias("r_min"),
        c("passengers").rank("dense").alias("r_dense"),
        c("passengers").rank("max").alias("r_max"),
        c("passengers").rank().alias("r_avg"),
        c("passengers").rank("min", descending=True).alias("r_desc"),
        c("passengers").rank("min").over("zone").alias("zone_rank"),
    ),
    "window_rolling": lambda t: t.sort("id").select(
        "id",
        c("fare").rolling_sum(2).alias("sum2"),
        c("fare").rolling_mean(3, min_samples=1).alias("mean3"),
        c("passengers").rolling_min(2).alias("min2"),
        c("passengers").rolling_max(3, min_samples=2).alias("max3"),
    ),
    "window_shift": lambda t: t.sort("id").select(
        "id",
        c("fare").shift().alias("prev"),
        c("fare").shift(-2).alias("next2"),
        c("passengers").diff().alias("step"),
        c("zone").shift(1).alias("prev_zone"),
    ),
    "with_columns": lambda t: t.with_columns(
        (c("fare") * 2).alias("double"),
        (c("passengers") + 1).alias("passengers"),
        kpl.lit(1).alias("one"),
    ),
    # node/tests/reshape_programs.ts, RESHAPE_PROGRAMS.
    **RESHAPE_PROGRAMS,
}

# The programs of the trips table's CSV and NDJSON copies and of the events
# table: node/tests/frame_programs.ts, `source`.
SOURCES = {
    "dt_epoch": "events",
    "dt_total": "events",
    "dt_truncate": "events",
    "scan_csv": "csv",
    "scan_csv_sorted": "csv",
    "scan_ndjson": "ndjson",
    "str_case": "events",
    "str_match": "events",
    "str_parse": "events",
    "str_split": "events",
    "str_strip": "events",
    **dict.fromkeys(RESHAPE_PROGRAMS, "csv"),
}

# The programs that write their rows, and how: node/tests/frame_programs.ts,
# `sink`. The golden is the plan the sink hands the plan door, writing to
# SINK_PATHS[format].
SINKS = {
    "sink_csv": ("csv", None),
    "sink_ndjson": ("ndjson", None),
    "sink_parquet": ("parquet", None),
    "sink_parquet_snappy": ("parquet", "snappy"),
}

# The file each sink writes in every golden; never written.
SINK_PATHS = {
    "csv": "/stand-in/out.csv",
    "ndjson": "/stand-in/out.ndjson",
    "parquet": "/stand-in/out.parquet",
}


def scan(name, session):
    """The scan the program `name` reads, as the TypeScript test scans it."""
    source = SOURCES.get(name)
    if source == "events":
        return kpl.scan_parquet(EVENTS_PATH, session=session)
    if source == "csv":
        return kpl.scan_csv(CSV_PATH, separator=CSV_SEPARATOR, session=session)
    if source == "ndjson":
        return kpl.scan_ndjson(NDJSON_PATH, session=session)
    return kpl.scan_parquet(PATH, session=session)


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
        frame = build(scan(name, session))
        if name in SINKS:
            fmt, compression = SINKS[name]
            sink = getattr(frame, "sink_" + fmt)
            if compression is None:
                sink(SINK_PATHS[fmt])
            else:
                sink(SINK_PATHS[fmt], compression=compression)
            got = session.written.hex()
        else:
            got = frame._encode().hex()
        if got != expected:
            failed.append(f"{name}: the plan is {got}, and the golden {expected}")
    if failed:
        sys.exit("\n".join(failed))
    print(f"ok: {len(PROGRAMS)} programs equal their goldens")


if __name__ == "__main__":
    main()

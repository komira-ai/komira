from pathlib import Path

import komira
import komira.pl as kpl

Path("sales.csv").write_text(
    "sold_on,amount\n"
    "2026-10-01,10.5\n"
    "2026-10-01,4.5\n"
    "2026-10-02,20.0\n"
    "2026-10-05,7.5\n"
    "2026-10-07,8.5\n"
    "2026-10-31,4.0\n"
    "2026-11-02,6.5\n"
    "2026-11-03,9.5\n"
)

lf = kpl.scan_csv("sales.csv")

# polars-shaped: dt.truncate cuts each date down to the start of its day, week
# (Monday) or month; group_by the result, aggregate, and sort the buckets by date.
for unit, every in (("day", "1d"), ("week", "1w"), ("month", "1mo")):
    rows = (
        lf.with_columns(kpl.col("sold_on").dt.truncate(every).alias("bucket"))
        .group_by("bucket")
        .agg(kpl.col("amount").sum().alias("total"), kpl.len().alias("n"))
        .sort("bucket")
    )
    print(unit, rows.collect().to_arrow().to_pylist())

# pandas-shaped: resample by the date column. pandas labels a day by itself, a
# week ("W") by the Sunday that ends it, and a month by its first day ("MS") or
# its last ("ME"). The buckets come in no order, so they are sorted in Python.
df = komira.read_csv("sales.csv")
for rule in ("D", "W", "MS", "ME"):
    totals = df.resample(rule, on="sold_on")["amount"].sum()
    print(rule, sorted(totals.materialize().to_arrow().to_pylist(), key=lambda r: r["sold_on"]))

# polars-shaped: group_by_dynamic names each window by its start, as
# col("sold_on").dt.truncate(every) does (a week starts on Monday).
for every in ("1d", "1w", "1mo"):
    windows = lf.group_by_dynamic("sold_on", every=every).agg(
        kpl.col("amount").sum().alias("total"), kpl.len().alias("n")
    )
    print(every, sorted(windows.collect().to_arrow().to_pylist(), key=lambda r: r["sold_on"]))

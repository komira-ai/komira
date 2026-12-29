from datetime import datetime, timedelta
from pathlib import Path

import komira
import komira.pl as kpl

# Unix timestamps in seconds and in milliseconds.
Path("events.csv").write_text(
    "unix_s,unix_ms\n"
    "1788220800,1788220800123\n"
    "1788224461,1788224461500\n"
    "1788438896,1788438896007\n"
)

# pandas-shaped: komira.to_datetime reads the integers as a count of the unit
# given since the Unix epoch, as pandas does.
df = komira.read_csv("events.csv")
df["ts"] = komira.to_datetime(df["unix_s"], unit="s")
df["ts_ms"] = komira.to_datetime(df["unix_ms"], unit="ms")
rows = df.sort_values("unix_s").materialize().to_arrow().to_pylist()
for row in rows:
    print(row["unix_s"], row["ts"])
for row in rows:
    print(row["unix_ms"], row["ts_ms"])

# polars-shaped: from_epoch reads the integers in the unit given, and
# .dt.epoch gives them back in a unit of your choice.
back = (
    kpl.scan_csv("events.csv")
    .with_columns(
        kpl.from_epoch("unix_s").alias("ts"),
        kpl.from_epoch("unix_ms", time_unit="ms").alias("ts_ms"),
    )
    .select(
        kpl.col("unix_s"),
        kpl.col("ts").dt.epoch("s").alias("back_s"),
        kpl.col("unix_ms"),
        kpl.col("ts_ms").dt.epoch("ms").alias("back_ms"),
    )
    .sort("unix_s")
    .collect()
    .to_arrow()
    .to_pylist()
)
for row in back:
    print(row)

# Each timestamp equals Python's own count from the epoch.
epoch = datetime(1970, 1, 1)
for row in rows:
    assert row["ts"] == epoch + timedelta(seconds=row["unix_s"])
    assert row["ts_ms"] == epoch + timedelta(milliseconds=row["unix_ms"])

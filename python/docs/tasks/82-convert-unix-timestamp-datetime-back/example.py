from pathlib import Path

import komira

# Unix timestamps in seconds and in milliseconds.
Path("events.csv").write_text(
    "unix_s,unix_ms\n"
    "1788220800,1788220800123\n"
    "1788224461,1788224461500\n"
    "1788438896,1788438896007\n"
)

df = komira.read_csv("events.csv")

# To a datetime: komira.to_datetime reads an integer as a count of seconds
# ("s"), milliseconds ("ms"), microseconds ("us") or nanoseconds ("ns")
# since the Unix epoch, as pandas.to_datetime does.
df["ts"] = komira.to_datetime(df["unix_s"], unit="s")
df["ts_ms"] = komira.to_datetime(df["unix_ms"], unit="ms")

# And back: astype("int64") is the count in the column's own unit, which is
# microseconds here; divide it for seconds.
df["back_us"] = df["ts_ms"].astype("int64")
df["back_s"] = df["ts"].astype("int64") / 1_000_000

print(df.dtypes)
for row in df.sort_values("unix_s").materialize().to_arrow().to_pylist():
    print(row["ts"], row["ts_ms"], row["back_us"], row["back_s"])

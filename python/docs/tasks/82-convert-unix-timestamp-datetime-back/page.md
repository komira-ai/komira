# How do I convert a Unix timestamp to a datetime and back?

`komira.to_datetime(s, unit="s")` turns a column of Unix seconds (or `"ms"`, `"us"`, `"ns"`) into a datetime column, and `s.astype("int64")` turns a datetime column back into a count, in the column's own unit.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
{'unix_s': 'int64', 'unix_ms': 'int64', 'ts': 'timestamp_us', 'ts_ms': 'timestamp_us', 'back_us': 'int64', 'back_s': 'float64'}
2026-09-01 00:00:00 2026-09-01 00:00:00.123000 1788220800123000 1788220800.0
2026-09-01 01:01:01 2026-09-01 01:01:01.500000 1788224461500000 1788224461.0
2026-09-03 12:34:56 2026-09-03 12:34:56.007000 1788438896007000 1788438896.0
```

## Notes

- `komira.to_datetime(s, unit=...)` takes a Series of integers. `unit` is `"s"`, `"ms"`, `"us"` or `"ns"`, and `"ns"` when you leave it out, as in pandas. A missing count stays missing.
- `"s"`, `"ms"` and `"us"` give `timestamp_us` and `"ns"` gives `timestamp_ns`, where pandas gives `datetime64[ns]` for each. Python receives a value as a `datetime.datetime`.
- `astype("int64")` of a datetime column is its count since the Unix epoch in the column's unit: microseconds for `timestamp_us`, nanoseconds for `timestamp_ns`, as pandas gives for `datetime64[us]` and `datetime64[ns]`. Before 1970 the count is negative.
- A count of seconds or milliseconds too large for a microsecond timestamp raises an overflow error when the frame runs; it does not wrap.
- A float count (`1788220800.5`) is refused by name: round it and cast it with `astype("int64")` first. Text, `format=`, `utc=True` and `errors="coerce"` are refused by name as well.

## Related

- How do I filter rows by a date range? (rank 83, works)
- How do I split events into sessions by time gap? (rank 84, works)
- How do I group by month or week? (rank 80, works; no page yet)
- How do I fill gaps in a time series so every date is present? (rank 81, gap; no page yet)

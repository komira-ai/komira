# How do I convert a Unix timestamp to a datetime and back?

In the pandas-shaped frame `komira.to_datetime(df["unix_s"], unit="s")` (or `unit="ms"`) makes a timestamp column. In the polars-shaped frame `kpl.from_epoch("unix_s")` (or `time_unit="ms"`) makes one, and `.dt.epoch("s")` (or `"ms"`) gives the Unix timestamp back.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.to_datetime(s, unit=...)` reads the integers as a count of `"s"`, `"ms"`, `"us"` or `"ns"` (pandas' default) since the Unix epoch, as pandas does: the result is a timestamp in that unit, which Python receives as a `datetime.datetime`. A missing value stays missing.
- `kpl.from_epoch(column, time_unit="s")` reads a count of `"s"`, `"ms"` or `"us"` as a Datetime in microseconds (`"ns"` gives nanoseconds, `"d"` a Date), and `.dt.epoch(time_unit)` counts the units since 1970-01-01, rounding down before 1970 as polars does.

## Related

- How do I filter rows by a date range? (rank 83, works)
- How do I split events into sessions by time gap? (rank 84, works)
- How do I group by month or week? (rank 80, works)
- How do I fill gaps in a time series so every date is present? (rank 81, gap; no page yet)

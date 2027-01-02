# How do I convert a Unix timestamp to a datetime and back?

Read the integer column as a Datetime with `from_epoch("unix_s")` (or `from_epoch("unix_ms", "ms")` for milliseconds), and turn a Datetime back into a count with `col("ts").dt.epoch("s")`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `from_epoch(column, time_unit)` reads the integer as a count of `"s"` (the default), `"ms"` or `"us"` since 1970-01-01 UTC, giving a Datetime in microseconds; `"ns"` gives one in nanoseconds and `"d"` a Date. The answer keeps the column's name, so the example gives it another with `alias`.
- `dt.epoch(time_unit)` counts `"s"`, `"ms"`, `"us"` or `"ns"` since 1970-01-01 as an Int64, rounded toward minus infinity. A Datetime read from milliseconds gives back the same milliseconds, as the `back_ms` column shows.
- Datetime text is read with `col("login").str.to_datetime()` (ISO 8601 with a space or a `T` between date and time, or a `format`), then counted the same way. The CSV reader keeps such text as a string column.
- `print(result)` cannot show a Datetime column yet (komira-ai/komira#3089), so the example writes the Datetimes with `sink_csv` and prints the file: `YYYY-MM-DD HH:MM:SS`, with the fraction of a second only when there is one (`.5` for 500 ms).
- The Datetimes carry no time zone: a Unix timestamp counts from midnight UTC, and the times shown are UTC.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23, partial)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79, partial)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
- [How do I split events into sessions by time gap?](../84-split-events-sessions-time-gap/page.md) (rank 84)

# How do I extract year, month and weekday from a date column?

Take the ISO weekday, Monday 1 to Sunday 7, from the day count: `(col("d").dt.epoch("d").cast("int64") + 3) % 7 + 1`; take the month and the week as the date each starts on with `col("d").dt.truncate("1mo")` and `dt.truncate("1w")`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- This page shows part of the task. The Mojo package has no `dt.year()`, `dt.month()`, `dt.day()` or `dt.weekday()` yet (komira-ai/komira#3088), so the year and the month are not shown as numbers. The example finds the weekday from the day count instead, and gives the month as its first day.
- `dt.epoch("d")` counts the days since 1970-01-01, a Thursday (ISO weekday 4), as an Int32; `cast("int64")` makes it a number `%` takes. `%` takes the sign of the divisor, as in Python and polars, so the weekday is right before 1970 too: 1969-12-28 is a Sunday, 7.
- The weekday is an ordinary column: `filter(col("weekday") >= 6)` keeps the rows on a weekend.
- A NULL date gives a NULL weekday, and a filter drops it.
- `print(result)` cannot show a Date column yet (komira-ai/komira#3089), so the table of dates is written with `sink_csv` and the file is printed.
- A CSV column whose every value is `YYYY-MM-DD` is read as a Date, so no conversion is needed first.

## Related

- How do I parse strings into dates? (rank 23, no Mojo page yet)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- How do I add days to a date or take the difference between dates? (rank 79, no Mojo page yet)
- How do I filter rows by a date range? (rank 83, no Mojo page yet)

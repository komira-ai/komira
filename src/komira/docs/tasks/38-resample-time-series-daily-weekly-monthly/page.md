# How do I resample a time series to daily, weekly or monthly?

Cut each date down to the start of its day, week or month with `col("sold_on").dt.truncate(every)`, `every` being `"1d"`, `"1w"` or `"1mo"`, then group by the result and aggregate.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `dt.truncate("1w")` starts the week on Monday, as polars does: 2026-10-01, a Thursday, is in the week of 2026-09-28. A multiple such as `"2d"` and any other duration are refused by name when the frame runs.
- `group_by` takes column names, so the truncated date is added with `with_columns(...).alias("bucket")` and grouped by that name. polars' `group_by_dynamic` is not in the Mojo package; truncating and grouping gives the same windows, each named by its start.
- `print(result)` cannot show a Date column yet (komira-ai/komira#3089): it prints one line saying the result could not be printed. The example writes each table with `sink_csv` and prints the file, whose dates are `YYYY-MM-DD`.
- A bucket with no rows has no row in the answer: 2026-10-12 and 2026-10-19 had no sales, so their weeks are missing rather than 0.
- The CSV reader reads a column whose every value is `YYYY-MM-DD` as a Date, and `dt.truncate` of a Date gives a Date. A Datetime column keeps its unit, cut to midnight.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
- How do I fill gaps in a time series so every date is present? (rank 81, gap; no page yet)

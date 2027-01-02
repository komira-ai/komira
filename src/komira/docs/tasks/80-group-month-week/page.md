# How do I group by month or week?

Cut each date down to the start of its period with `col("order_date").dt.truncate("1mo")` (or `"1w"` for the week), add it as a column, then `group_by` that column and aggregate.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The CSV reader reads a column whose every value is `YYYY-MM-DD` as a Date, and `dt.truncate` of a Date gives a Date: the first day of the month for `"1mo"`, the Monday of the week for `"1w"`. 2027-01-01 is a Friday, so its week starts on 2026-12-28, in the year before.
- `group_by` takes column names, so the period is added with `with_columns(...).alias("month_start")` and grouped by that name. The period's start names each group, and `sort` orders the groups by date.
- `print(result)` cannot show a Date column yet (komira-ai/komira#3089), so the example writes each table with `sink_csv` and prints the file, whose dates are `YYYY-MM-DD`.
- Grouping by the year and the month as two number columns needs `dt.year()` and `dt.month()`, which the package does not have yet (komira-ai/komira#3088); the truncated date stands for both.
- A period with no rows has no row in the answer: no orders fell in the weeks of 2027-01-11, 2027-01-18, 2027-01-25, 2027-02-08 and 2027-02-15, so those weeks are missing rather than 0.

## Related

- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- How do I fill gaps in a time series so every date is present? (rank 81, gap; no page yet)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)

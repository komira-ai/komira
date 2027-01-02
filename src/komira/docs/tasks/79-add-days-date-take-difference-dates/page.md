# How do I add days to a date or take the difference between dates?

Subtract one date column from another and count the days with `(col("ship_date") - col("order_date")).dt.total_days()`. To add days, move the date's day count: `from_epoch(col("order_date").dt.epoch("d").cast("int64") + 7, "d")`. The Mojo package cannot print a date or move one by months yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `scan_csv` reads ISO text (`2027-01-30`) as a date. A date less a date is a duration, and `dt.total_days()` counts its whole days, an Int64; across a leap day (2028-02-27 to 2028-03-01) that is 3.
- `dt.epoch("d")` is the count of days since 1970-01-01, an Int32; `+` computes over Int64 and Float64, so `cast("int64")` comes before the number of days. `from_epoch(count, "d")` reads the count back as a date, so the number added between them moves the date by that many days. The moved date compares with another date column, once both are columns of the frame.
- A constant date is ISO text put in a column of its own, `with_columns(lit("2028-02-27").alias("start"))`, and read as a date by `col("start").str.to_date()`: `str.to_date` reads a column, not a literal. It moves the same way, and `is_between` counts both ends.
- This page shows part of the task. The package cannot show a date: `print` cannot write a date cell, and a cast of a date to `"string"` is refused; `probe_as_text.mojo` beside this page tries the cast and must fail with the line in `probe_as_text.error.txt` (komira-ai/komira#3090). `dt.month()` and `dt.day()` are not in it (komira-ai/komira#3088), and it has no duration value and no `dt.offset_by`, so nothing moves a date by a month (komira-ai/komira#3108). The program prints day counts and the ids the comparisons keep instead.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23, partial)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76, partial)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77, partial)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)

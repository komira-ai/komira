# How do I parse strings into dates?

`scan_csv` reads ISO text (`2026-09-15`) as a date. For any other layout, `col("shipped").str.to_date("%m/%d/%Y")` reads the text by the format.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- A CSV column of `YYYY-MM-DD` values is a date column as it is read. A column of text in another layout, here `09/18/2026`, is a string column, and `str.to_date(format)` reads it by `%Y`, `%m`, `%d` and `%%`, with other text matched as it is; without a format it reads ISO 8601. `str.to_datetime(format)` gives a Datetime instead, and also reads `%H`, `%M`, `%S` and `%.f`.
- A date less a date is a duration, and `dt.total_days()` counts its days. Selected as a column, the count filters as any number does.
- A text that does not match, or names a day that does not exist (`2026-11-31`), fails the query; with `strict=False` it is NULL, as the last table shows.
- This page shows part of the task. The Mojo package cannot show the date itself yet: `print` cannot write a date cell, and a cast of a date to `"string"` is refused; `probe_as_text.mojo` beside this page tries the cast and must fail with the line in `probe_as_text.error.txt`. A date column compared with ISO text (`col("ordered") >= "2026-10-01"`) is refused by the engine, the package has no date literal, and `dt.year()`, `dt.month()` and `dt.day()` are not in it yet. The program prints day counts and Booleans instead. These are tracked by komira-ai/komira#3090.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79, partial)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)

# How do I filter rows by a date range?

Put the bounds in date columns and filter with `col("order_date").is_between(col("start"), col("end"))`, which keeps both ends; `closed="left"` leaves the end out.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The CSV reader reads a column whose every value is `YYYY-MM-DD` as a Date.
- The package has no date literal, and a date column compared with ISO text is refused (komira-ai/komira#3090). So each bound is ISO text put in a column of its own, `with_columns(lit("2026-09-03").alias("start"))`, and read as a date by `col("start").str.to_date()`: `str.to_date` reads a column, not a literal.
- `is_between` takes `closed`: `"both"` (the default), `"left"`, `"right"` or `"none"`. The second frame's end is seven days after its start, `from_epoch(col("start").dt.epoch("d").cast("int64") + 7, "d")`, with the end left out: a week.
- `filter` takes several conditions and keeps the rows where every one holds, so `>=` the start and `<` the end is the same half-open range.
- `print(result)` cannot show a Date column yet (komira-ai/komira#3089), so the first table is written with `sink_csv` and the file printed; the others print only ids and items.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23, partial)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79, partial)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)

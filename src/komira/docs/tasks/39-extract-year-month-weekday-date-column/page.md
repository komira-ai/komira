# How do I extract year, month and weekday from a date column?

Compute the parts from the day count `n = col("d").dt.epoch("d").cast("int64")`: the ISO weekday, Monday 1 to Sunday 7, is `(n + 3) % 7 + 1`, and the year, month and day come from the integer arithmetic of the example.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- This form is partial: the Mojo package has no `dt.year()`, `dt.month()`, `dt.day()` or `dt.weekday()` yet, nor weekday and month names (komira-ai/komira#3088). The example finds each part from the day count instead: the weekday with `%`, and the year, month and day with Howard Hinnant's `civil_from_days`, written as column arithmetic.
- `dt.epoch("d")` counts the days since 1970-01-01, a Thursday (ISO weekday 4), as an Int32; `cast("int64")` makes it a number `//` and `%` take. Both floor, as in Python and polars, so the parts are right before 1970 too: 1969-12-28 is a Sunday, 7. The arithmetic also holds for a leap day (2028-02-29) and for January and February, which it counts with the year before until its last step.
- Each step of the arithmetic is a column of its own, added by `with_columns`. Written as one expression, the plan nests more deeply than the engine reads, and `collect()` raises `PLAN_WIRE_TOO_DEEP`.
- The parts are ordinary columns: `filter(col("weekday") >= 6)` keeps the rows on a weekend. A NULL date gives NULL parts, and a filter drops it.
- `dt.truncate("1mo")` gives the month as the date it starts on ([rank 38](../38-resample-time-series-daily-weekly-monthly/page.md)).
- A CSV column whose every value is `YYYY-MM-DD` is read as a Date, so no conversion is needed first. `print(result)` cannot show a Date column yet (komira-ai/komira#3089), so the example prints `id` beside the parts.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79, partial)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)

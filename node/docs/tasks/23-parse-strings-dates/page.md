# How do I parse strings into dates?

`scanCsv` reads ISO text (`2026-09-15`) as a date. For any other format, call `col("shipped").str.toDate("%m/%d/%Y")`, which reads the text by the format.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` types a column of `YYYY-MM-DD` values as a date (`Date32<DAY>` in `apache-arrow`), so `dt.year()`, `dt.month()`, `dt.day()`, a subtraction and comparisons with `date(2026, 10, 1)` work on it with no parsing step.
- A column of text in another layout, here `09/15/2026`, is a string column. `str.toDate(format)` reads it by the format (`%Y`, `%m`, `%d` and text as it is) and gives a date column; `str.toDatetime` gives a datetime, and `str.strptime(DataType.Date, format)` is the same as `toDate`. Without a format the text is read as ISO 8601.
- A value that does not match the format makes `collect()` reject, so a bad row is found rather than turned into a null. `strict: false` turns it into a null instead.
- The date literals are `date(year, month, day)`. A date minus a date is a duration, and `dt.totalDays()` counts its days.
- The example prints the parts of each date, which are integers, rather than the date values themselves.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A frame has no promised row order unless it is sorted, so each frame that has more than one row ends in `sort("id")`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

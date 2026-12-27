# How do I extract year, month and weekday from a date column?

`col("d").dt.year()`, `col("d").dt.month()` and `col("d").dt.day()` read the parts of a date column; the weekday number comes from `col("d").dt.epoch("d")`, the days since 1970-01-01, with `.add(3).rem(7).add(1)` (Monday is 1, Sunday 7), and a name for it is looked up in TypeScript, since the `dt` namespace has no weekday name yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: komira's TypeScript frame has no weekday, and no weekday name, in its `dt` namespace (komira-ai/komira#2393). The example finds the weekday number from the day count instead, and maps it to a name with an array in TypeScript.
- `scanCsv("days.csv")` reads the file when the frame is collected. A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- 1970-01-01 was a Thursday, isodow 4, so `(days + 3) % 7 + 1` is the ISO weekday and `(days + 4) % 7` counts Sunday as 0, as JavaScript's `Date.prototype.getDay` does. The remainder is negative for a date before 1970, so these two expressions are for dates from 1970 on.
- `dt.year()`, `dt.month()` and `dt.day()` are 32-bit integers, which a row gives as a number.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column such as `id` is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort("id")`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

# How do I resample a time series to daily, weekly or monthly?

`col('sold_on').dt.truncate('1d' | '1w' | '1mo')` cuts each date down to the start of its bucket; `groupBy` that bucket and `agg`, once per unit.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is scanned with `scanCsv('sales.csv', { session: s })`. A column whose every value is `YYYY-MM-DD` is read as a date.
- `dt.truncate('1w')` starts the week on Monday: 2026-10-01 and 2026-10-02 fall in the week of 2026-09-28. The units are `'1d'`, `'1w'` and `'1mo'`; a multiple such as `'2d'` is refused by name. The loop passes the unit as an argument.
- The example prints the bucket's parts, `dt.year()`, `dt.month()` and `dt.day()`, which are integers, rather than the date value itself, and sorts by them: the three give the buckets in date order.
- `amount` is a float column, so `sum` is a float: `String` writes `15` where Python writes `15.0`, and `7.5` as it is. Every sum here is exact in binary.
- A bucket with no rows has no row in the answer: komira does not fill gaps, so a day, week or month without sales is missing rather than 0 (filling the gaps is komira-ai/komira#2343).
- `toArrow()` gives an `apache-arrow` `Table`. `n` is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. The year, month and day are 32-bit integers, which a row gives as numbers.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- How do I group by month or week? (rank 80)
- How do I fill gaps in a time series so every date is present? (rank 81)
- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)

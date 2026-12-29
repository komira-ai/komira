# How do I add days to a date or take the difference between dates?

Take the difference in days with `col('ship_date').minus(col('order_date')).dt.totalDays()`, and add days to a date once its row is in TypeScript, where `apache-arrow` gives the date as milliseconds.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial, unlike the Python one: it takes the difference on the frame and adds the days in TypeScript. A frame form that shifts a date column (a timedelta or an offset) is not built yet: the TypeScript frame has no duration literal, so a date plus a number of days is refused by name.
- The CSV file is scanned with `scanCsv('orders.csv', { session: s })`, which reads a column whose every value is `YYYY-MM-DD` as a date.
- The difference of two date columns is a duration, and `dt.totalDays()` is its whole days, so it is negative when `ship_date` is before `order_date`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year. It answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch, midnight UTC. Adding 7 days of milliseconds and writing the result with `toISOString`, which writes UTC, gives the date a week on with no time zone in between.
- Rows come back in no promised order unless the frame sorts them, so the frame ends in `sort`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)

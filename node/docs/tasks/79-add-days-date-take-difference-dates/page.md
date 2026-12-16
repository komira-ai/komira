# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` in SQL, and add days to a date once its row is in TypeScript, where `apache-arrow` gives the date as milliseconds.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial, as the Python one is: it takes the difference in SQL and adds the days in TypeScript. A frame form that shifts a date column (a timedelta or an offset) is not built yet.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. `read_csv` reads a column whose every value is `YYYY-MM-DD` as a date.
- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year. It answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch, midnight UTC. Adding 7 days of milliseconds and writing the result with `toISOString`, which writes UTC, gives the date a week on with no time zone in between.
- In SQL, adding days works for a constant date: `DATE '2028-02-27' + INTERVAL '7' DAY` is folded to 2028-03-05 when the query is bound.
- Rows come back in no promised order unless the query sorts them, so the query ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)

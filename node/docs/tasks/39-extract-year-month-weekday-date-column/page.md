# How do I extract year, month and weekday from a date column?

`year(d)`, `month(d)` and `isodow(d)` (Monday is 1, Sunday 7) in the SQL text read the parts of a date column; map the number to a weekday name in TypeScript, since SQL `dayname` is not available yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: komira's SQL cannot yet give the weekday as a name. `dayname()` and `monthname()` are refused by name (komira-ai/komira#2393); `probe_dayname.ts` beside this page tries `dayname` and must throw the line of `probe_dayname.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it. Until then the example maps `isodow` to a name with an array in TypeScript.
- The CSV file is read in the query, with `read_csv('days.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: `isodow` counts Monday as 1 and Sunday as 7, while `dayofweek` (also `weekday`) counts Sunday as 0 and Saturday as 6. JavaScript's `Date.prototype.getDay` counts as `dayofweek` does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

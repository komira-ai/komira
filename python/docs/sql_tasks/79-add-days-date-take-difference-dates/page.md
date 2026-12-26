# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)`, and add days with `+ 7` or `+ INTERVAL '7' DAY`, to a date column or a constant date.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- A date plus or minus a number of days (`order_date + 7`, `order_date - 7`, `7 + order_date`) is a date, as in DuckDB. A date plus or minus an `INTERVAL` (`order_date + INTERVAL '7' DAY`, the units day, week, month and year, the interval on either side, or `date_add(order_date, INTERVAL '1' MONTH)`) is a timestamp at midnight, as in DuckDB; compared with a date column it compares as that date at midnight, so the `WHERE` above keeps only the orders that shipped on a later day than three days on.
- A month or a year keeps the day of the month, or takes the month's last day when that day does not exist: 2027-01-30 plus a month is 2027-02-28, 2028-02-29 minus a year is 2027-02-28.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the dates as ISO text and answers one column, `Count`, with the number of rows it wrote (4). `read_csv` reads a column whose every value is `YYYY-MM-DD` back as a date.
- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year, and 2026-12-30 to 2027-01-03 is 4. It answers an integer, NULL when either date is NULL.
- `DATE '2028-02-27' + INTERVAL '7' DAY` is 2028-03-05; the last query uses the sum as the end of a `BETWEEN`, which keeps both ends. A constant date plus a constant interval is worked out when the query is prepared and stays a date, where DuckDB answers a timestamp; compared with a date column it selects the same rows.
- The interval's count must be a constant: `INTERVAL (n) DAY` with a column for the count is refused by name, as is a date plus an integer column.
- The example prints months and days, which are integers, and not a date or a timestamp itself: the Python lines and the TypeScript lines print a date differently, and no expression turns a date into text yet.
- There is no interval value in a query, so `date - date` giving an interval is not available: use `date_diff`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)

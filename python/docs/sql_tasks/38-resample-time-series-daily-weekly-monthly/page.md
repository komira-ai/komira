# How do I resample a time series to daily, weekly or monthly?

`date_trunc('day' | 'week' | 'month', <date>)` cuts each date down to the start of its bucket; `GROUP BY` that bucket and aggregate.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- `date_trunc('week', ...)` starts the week on Monday: 2026-10-01 and 2026-10-02 fall in the week of 2026-09-28. The other units are `'day'`, `'month'`, `'quarter'` and `'year'`.
- The CSV reader types a column of `YYYY-MM-DD` values as a date, and `date_trunc` of a date gives a date (DuckDB widens the date and gives a timestamp; the day it names is the same).
- The example prints the bucket's parts, `year`, `month` and `day`, which are integers, rather than the date itself: the Python lines and the TypeScript lines print a date differently, and an integer the same.
- The amounts are whole cents, so `sum` and every value printed is an integer: a float would print as `15.0` in Python and `15` in JavaScript. A `sum()` of an integer column is a `DECIMAL(38, 0)`, which both print as its digits.
- A bucket with no rows has no row in the answer: komira does not fill gaps, so a day, week or month without sales is missing rather than 0 (filling the gaps is komira-ai/komira#2343). A row with no date is in no bucket.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- How do I group by month or week? (rank 80)
- How do I fill gaps in a time series so every date is present? (rank 81)
- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)

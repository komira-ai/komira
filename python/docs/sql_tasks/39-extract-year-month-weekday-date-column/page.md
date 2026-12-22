# How do I extract year, month and weekday from a date column?

`year(d)`, `month(d)` and `isodow(d)` (Monday is 1, Sunday 7) read the parts of a date column; the weekday as a name, `dayname`, is not available yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- This form is partial: the weekday as a name (`Monday`) is not available yet. `dayname()` and `monthname()` are refused by name (komira-ai/komira#2393); `probe_dayname.sql` beside this page tries `dayname` and must fail with the line of `probe_dayname.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it. Until then, map the number to a name with `CASE`, as the example labels weekend days.
- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: `isodow` counts Monday as 1 and Sunday as 7, while `dayofweek` (also `weekday`) counts Sunday as 0 and Saturday as 6. Row 3 is a Sunday and shows both.
- `quarter`, `dayofyear` and `week` read a date too, and for a timestamp column `hour`, `minute` and `second`. Every part is an integer.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

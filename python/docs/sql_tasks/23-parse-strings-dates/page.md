# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, rebuild the text in ISO form with `substr` and `concat`, write it to a file, and read that file. `CAST` and `strptime` do not parse text yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- This form is partial: SQL cannot yet turn text into a date inside a query. `CAST(<text> AS DATE)` and `strptime` are refused by name (komira-ai/komira#2366); `probe_cast_date.sql` and `probe_strptime.sql` beside this page try both and must fail with the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `read_csv` types a column of `YYYY-MM-DD` values as a date, so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- The other format is rebuilt as text: `substr(text, start, length)` takes each part of `MM/DD/YYYY` by its position, and `concat` joins the parts in ISO order. Written to a CSV file with `COPY`, the column reads back as a date. The rebuild takes characters by position, so it trusts every value to be in that format.
- The example prints the parts of each date, `year`, `month` and `day`, which are integers: the Python lines and the TypeScript lines print a date differently, and an integer the same.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

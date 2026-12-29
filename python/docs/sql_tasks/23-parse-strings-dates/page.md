# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, `strptime(text, format)` parses the text in the query, and `CAST(text AS DATE)` and `TRY_CAST` parse ISO text held as text.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- `CAST(<text> AS DATE)` and `CAST(<text> AS TIMESTAMP)` accept what DuckDB accepts: optional leading and trailing whitespace; `YYYY-MM-DD` with `-`, `/`, `\` or a space as the separator (the same one twice); a month and day of one or two digits; an optional ` (BC)`; and, for `DATE`, text after the day that is not a digit is ignored, where `TIMESTAMP` reads it as a time of day and refuses other text. Text that does not parse, and a day that does not exist (`2026-02-30`), fail the query under `CAST` and give NULL under `TRY_CAST`. A NULL gives NULL. See <https://duckdb.org/docs/stable/sql/expressions/cast.html>.
- `strptime(text, format)` and `try_strptime(text, format)` give a `TIMESTAMP` (microseconds), as DuckDB does; `try_strptime` gives NULL for text that does not match. The format is a constant string. The directives read are `%Y %y %-y %m %-m %d %-d %b %h %B %a %A %H %-H %I %-I %p %M %-M %S %-S %f %g %j %-j %c %x %X %T %%`. See <https://duckdb.org/docs/stable/sql/functions/dateformat.html>.
- This form is partial (komira-ai/komira#2366): these are refused by name, `%z` and `%Z` (DuckDB answers a `TIMESTAMP WITH TIME ZONE`), `%n` (a `TIMESTAMP_NS`), the week-based `%G %V %u %U %W %w`, a list of formats, and a format that is not a constant.
- `read_csv` types a column of `YYYY-MM-DD` values as a date, so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- `us_orders.csv` and `mixed_orders.csv` are read as text: `MM/DD/YYYY` is not ISO, and `unknown` is no date. `strptime` is written once per output column; each gives the same `TIMESTAMP`, and `year`, `month` and `day` read it as they read a date.
- The example prints the parts of each date, `year`, `month` and `day`, which are integers: the Python lines and the TypeScript lines print a date differently, and an integer the same.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

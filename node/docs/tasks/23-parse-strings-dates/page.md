# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, `strptime(text, format)` parses the text in the query, and `TRY_CAST(text AS DATE)` reads ISO text held as text.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `strptime(text, format)` and `try_strptime` give a timestamp, as DuckDB does, and `CAST(<text> AS DATE)` and `TRY_CAST` read DuckDB's date text; the SQL page of this task lists what each accepts. A value that does not parse fails the query under `strptime` and `CAST`, and is NULL under `try_strptime` and `TRY_CAST`.
- This form is partial (komira-ai/komira#2366): `strptime` refuses by name the directives `%z`, `%Z`, `%n` and the week-based `%G %V %u %U %W %w`, a list of formats, and a format that is not a constant.
- The CSV files are read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `read_csv` types a column of `YYYY-MM-DD` values as a date (`Date32<DAY>` in `apache-arrow`), so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- `us_orders.csv` and `mixed_orders.csv` are read as text: `MM/DD/YYYY` is not ISO, and `unknown` is no date.
- The example prints the parts of each date, which are integers, rather than the date values themselves.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

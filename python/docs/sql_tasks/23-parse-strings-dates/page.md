# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, rebuild the text in ISO form with `substr` and `concat`, write it to a file, and read that file. `CAST` and `strptime` do not parse text yet.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- This form is partial: SQL cannot yet turn text into a date inside a query. `CAST(<text> AS DATE)` and `strptime` are refused by name (komira-ai/komira#2366); `probe_cast_date.sql` and `probe_strptime.sql` beside this page try both and must fail with the refusals in their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `read_csv` types a column of `YYYY-MM-DD` values as a date, so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- The other format is rebuilt as text: `substr(text, start, length)` takes each part of `MM/DD/YYYY` by its position, and `concat` joins the parts in ISO order. Written to a CSV file with `COPY`, the column reads back as a date. The rebuild takes characters by position, so it trusts every value to be in that format.
- The example prints the parts of each date, `year`, `month` and `day`, which are integers, rather than the date itself.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)

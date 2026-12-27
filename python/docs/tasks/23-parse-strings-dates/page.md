# How do I parse strings into dates?

komira reads ISO text (`2026-09-15`) as a date when it reads the file. For any other format, the pandas-shaped frame parses the text with `komira.to_datetime(s, format=...)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `read_csv` types a column of `YYYY-MM-DD` values as a date (`date32`), so `.dt.year`, `.dt.month`, date differences and comparisons with a `datetime.date` work on it with no parsing step.
- `komira.to_datetime(s, format="%m/%d/%Y")` reads the text by a format of `%` directives, as pandas does, and `.dt.date` keeps the day, a `date32` column. A value that does not match the format, or names a day that does not exist, fails the query; `errors="coerce"` makes it a missing value instead.
- A date column less a date is a duration, and `.dt.days` counts its days. In the polars-shaped frame the same reads are `pl.col("shipped").str.to_date("%m/%d/%Y")` and `.dt.total_days()`.
- komira's SQL cannot parse text yet: `CAST(<text> AS DATE)` and `strptime` are refused by name (komira-ai/komira#2366). `probe_cast_date.py` and `probe_strptime.py` beside this page try both and must fail with the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I filter rows by a date range? (rank 83, works; no page yet)

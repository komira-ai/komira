# How do I parse strings into dates?

komira reads ISO text (`2026-09-15`) as a date when it reads the file. For any other format, the DataFrame parses the text with `komira.to_datetime(s, format=...)`; SQL cannot yet, so the SQL form parses with pyarrow first and gives komira the dates.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `register_csv` types a column of `YYYY-MM-DD` values as a date (`date32`), so `year`, `month`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- komira's SQL cannot parse text itself yet: `CAST(<text> AS DATE)` and `CAST(<text> AS TIMESTAMP)` are refused by name, and so is `strptime` (komira-ai/komira#2366). `probe_cast_date.py` and `probe_strptime.py` beside this page try both and must fail with the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- The program parses with `pyarrow.compute.strptime` (a format of `%` directives, as in Python), casts the result to a date, and writes Parquet for komira to read. A value that does not match the format raises in pyarrow, so a bad row is found before komira sees it.
- The DataFrame form reads the text with `komira.to_datetime(s, format="%m/%d/%Y")`, as pandas does, and `.dt.date` keeps the day. A value that does not match the format, or names a day that does not exist, fails the query; `errors="coerce"` makes it a missing value instead. A date column less a date is a duration, and `.dt.days` counts its days, as `date_diff('day', ...)` does. In the polars-shaped frame the same reads are `pl.col("shipped").str.to_date("%m/%d/%Y")` and `.dt.total_days()`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, partial)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I filter rows by a date range? (rank 83, works; no page yet)

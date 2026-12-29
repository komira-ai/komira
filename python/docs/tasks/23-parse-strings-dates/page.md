# How do I parse strings into dates?

komira reads ISO text (`2026-09-15`) as a date when it reads the file. A string column of ISO text casts with `astype("date32[pyarrow]")`, and for any other format the pandas-shaped frame parses the text with `komira.to_datetime(s, format=...)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `read_csv` types a column of `YYYY-MM-DD` values as a date (`date32`), so `.dt.year`, `.dt.month`, date differences and comparisons with a `datetime.date` work on it with no parsing step.
- `komira.to_datetime(s, format="%m/%d/%Y")` reads the text by a format of `%` directives, as pandas does, and `.dt.date` keeps the day, a `date32` column. A value that does not match the format, or names a day that does not exist, fails the query; `errors="coerce"` makes it a missing value instead.
- A date column less a date is a duration, and `.dt.days` counts its days. In the polars-shaped frame the same reads are `pl.col("shipped").str.to_date("%m/%d/%Y")` and `.dt.total_days()`.
- A text that is not ISO is parsed by `komira.to_datetime` on the pandas-shaped frame and `str.to_date` on the polars-shaped one, not by a cast.
- A string column of ISO text casts to a date with `astype({"shipped": "date32[pyarrow]"})`, as in pandas, which casts through pyarrow: `"date32[pyarrow]"`, `"date32[day][pyarrow]"` and `pd.ArrowDtype(pa.date32())` read exactly `YYYY-MM-DD` (no surrounding spaces, no one-digit month or day, no time of day), a missing value stays missing, and any other text fails the query. A bare `"date32"` and `pa.date32()` are `TypeError`s, as in pandas.
- In SQL, `CAST(<text> AS DATE)`, `TRY_CAST` and `strptime(text, format)` parse text inside the query (the SQL form of this task).
- Still refused, so this form is partial (komira-ai/komira#2366): `komira.to_datetime` reads the directives `%Y %m %d %H %M %S %f %%` and refuses the others by name, and `astype` of text to a timestamp dtype is refused; read the text with `komira.to_datetime` instead.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39, works)
- How do I add days to a date or take the difference between dates? (rank 79, partial; no page yet)
- How do I filter rows by a date range? (rank 83, works; no page yet)

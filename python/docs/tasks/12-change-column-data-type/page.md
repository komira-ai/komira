# How do I change a column's data type?

Cast it: `df.astype({"col": "int64"})` on the pandas-shaped frame or `pl.col("col").cast("int64")` on the polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `astype` takes a pyarrow type, a komira name (`"int64"`, `"float64"`, `"string"`), a pandas spelling (`"Int64"`, `"str"`) or `int`, `float` and `str`. `dtypes` shows the result.
- Text to a number works in `astype` and in polars `cast` (the example does it), and each reads text as its own library does: `astype` as pandas (Python's `int()` and `float()`: spaces and `_` between digits are allowed, `'2.5'` is no integer), polars `cast` as polars (ASCII digits and a sign, no spaces).
- Number to number, and integer to text, work in both (the example's last line casts an integer column to `"string"` and another to `"float64"`). A float to an integer rounds half to even (2.5 becomes 2) in `astype`, where pandas truncates toward zero (komira-ai/komira#2376); polars `cast` truncates, as polars does. Check a float column before casting it down.
- `astype("date32[pyarrow]")` on a string column reads `YYYY-MM-DD` text as pandas does (rank 23); a bare `"date32"` is pandas' `TypeError`. The polars-shaped `cast` of text to a date is not changed.
- A value that does not convert fails the query; `astype(errors="ignore")` is refused.
- `DataFrame.astype` and `Series.astype` are newer than the PyPI release 0.1.1623.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23, partial)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34, works)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17, partial)

# How do I look at the first rows, row count and columns of a dataset?

Read the column names from `df.columns`, take the first rows of a sorted frame with `head(n)`, and count the rows with `df.agg(n=(column, "size"))` or `kpl.len()`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `df.columns` and `df.dtypes` (and `lf.columns`) come from the schema the engine inferred when the file was read; they run no query. `dtypes` gives each column's Arrow type name, such as `int64` and `float64`.
- `head(n)` of an unsorted frame returns some `n` rows. Sort first, with keys that leave no ties among the rows you keep. `tail(n)` takes the last rows of a sorted frame.
- `size` counts the rows and `count` counts the values that are not NULL, so `df.count()` shows the NULLs: `fare` has four values in five rows. In polars-shaped code the row count is `kpl.len()`, named `len` in the result; `kpl.col("fare").count()` counts the values that are not NULL.
- `len(df)` and `len(lf)` raise `UnsupportedOperation`, because a frame is a plan and the count needs a query to run. Count the rows as example.py does.
- `df.shape`, `df.size` and `df.empty` are refused: `.shape needs a query to run: count rows with df.agg(n=(column, "size")).materialize()`. `df.iloc[:5]` and `df[:5]` are refused too; write `df.sort_values(...).head(5)`.
- `df.info()` and `df.describe()` are refused: `.info() reports on a pandas object; run with materialize(), then call to_pandas().info()`. That needs pandas installed. For summary statistics computed by komira, see the related task on them below.
- `komira.pl.count()` is refused: `komira.pl.count() is refused: it named both questions in polars; say komira.pl.len() for rows or komira.pl.col(name).count() for non-null values`.

## Related

- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62, works)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65, works)

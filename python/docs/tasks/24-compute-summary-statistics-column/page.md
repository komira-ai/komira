# How do I compute summary statistics of a column?

Aggregate the column in SQL (`count`, `min`, `max`, `sum`, `avg`), or call the reduction on a pandas-shaped frame (`df[["price"]].median()`, `.std()`, `.var()`, `.quantile(q)`, and `df["price"].median()`, `.std()`, `.var()` and `.quantile(q)` for one number) or a polars-shaped expression.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A missing value (an empty field in a CSV file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `sum` of an integer column is a `Decimal` in SQL, as in DuckDB, where its type is a 128-bit integer.
- `df.mean()`, `df.max()` and the other reductions of a frame give one row; select the column first (`df[["price"]]`) to get only its statistic.
- `median()`, `quantile(q)`, `std()` and `var()` skip missing values, as the other statistics do. Over one value the sample `std()` and `var()` are missing (`None`) and the population ones 0; over no value every one of them is missing.
- In the pandas-shaped frame `std()` and `var()` take `ddof=1` (the sample one, the default) or `ddof=0` (the population one); any other `ddof` is refused by name. The polars-shaped `std(ddof)` and `var(ddof)` take the same two. The same reductions work on `df.groupby(...)` and in `df.agg(...)`.
- `median()` and `quantile(q)` run over integer and float columns and give a float. A 32-bit float column is widened to a 64-bit one before the median or the quantile is taken, so it gives the 64-bit answer. Over a decimal column or a column that is not a number the engine refuses them by name.
- `df["price"].median()`, `.std()`, `.var()` and `.quantile(q)` are the `Series` methods that run a query: like pandas each gives a Python float (NaN when the column has no values). `df[["price"]].quantile(q)` gives a one-row frame instead, and `df.groupby(...).quantile(q)` a row per group. A quantile interpolates linearly between the two nearest values; it takes one `q` from 0 to 1, and a list of fractions and an `interpolation` other than `"linear"` are refused by name.
- The polars-shaped `quantile(q, interpolation="linear")` is the same quantile. polars' default interpolation is `"nearest"`, which is refused by name, so write `interpolation="linear"`; `group_by(...).quantile(q, "linear")` takes it for every column that is not a key.
- The statistics are printed rounded to three places so that the output does not depend on the last bit of a float.
- This form is partial: `df.describe()` is refused with a pointer to `to_pandas().describe()`; ask for each statistic as above.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62, works)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63, works)

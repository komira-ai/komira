# How do I compute summary statistics of a column?

Aggregate the column in SQL (`count`, `min`, `max`, `sum`, `avg`), or call the reduction on a pandas-shaped frame or a polars-shaped expression; the median and the standard deviation are not run yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A missing value (an empty field in a CSV file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `sum` of an integer column is a `Decimal` in SQL, as in DuckDB, where its type is a 128-bit integer.
- `df.mean()`, `df.max()` and the other reductions of a frame give one row; select the column first (`df[["price"]]`) to get only its statistic.
- Not run yet: `median`, `stddev`, `var` and their SQL spellings, on the SQL, pandas-shaped and polars-shaped sides alike, grouped or not: komira-ai/komira#2367. The engine refuses them when the query runs, and `probe_median.py` beside this page tries `df[["price"]].median()` and must fail with the line in `probe_median.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- Percentiles (`quantile_cont`, `approx_quantile`) are refused by name in SQL, and `df.describe()` is refused with a pointer to `to_pandas().describe()`.
- A `Series` has no reductions of its own: take them from the frame.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62, works)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63, works)

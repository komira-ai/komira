# How do I count the rows of a table?

On a pandas-shaped frame use `df.agg(n=(column, "size"))`, and on a polars-shaped one `select(len())`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `"size"` counts every row; `"count"` skips the rows where the column is missing, so the two differ when a column has gaps.
- A komira frame is a plan, not rows, so `len(df)` raises an error telling you to run a query, and `df.shape`, `df.size` and `df.empty` are refused the same way. Write `df.agg(n=(column, "size")).materialize()`.
- Per group, `df.groupby(key).size()` gives the row count as a column named `size`, sorted by the key.
- `kpl.len()` is an `Int64` named `len`, where polars answers a `UInt32`.
- The count comes back as a one-row table, a list holding one dict such as `{'n': 5}`, so read `to_arrow().to_pylist()[0]["n"]` for the number.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9, works)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
- How do I get the distinct values of a column? (rank 63, works)

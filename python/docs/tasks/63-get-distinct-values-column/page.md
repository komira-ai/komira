# How do I get the distinct values of a column?

Use `drop_duplicates()` on a one-column pandas-shaped frame (and `agg(name=(column, "nunique"))` for how many), or `unique()` and `n_unique()` on a polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A distinct has no promised row order: add `sort_values` or `sort` before you rely on the order, as the example does.
- `drop_duplicates(subset=[...])` keeps whole rows, one for each value of the named columns. Select the column, before or after, as `df[["region"]].drop_duplicates()`, to get the distinct values of one column or of a few.
- `Series.unique()` is refused by name and `Series.nunique()` does not exist: a column is not a list of values until it runs. Select it as a one-column frame (`df[["region"]]`) instead, and use `DataFrame.nunique()` or `agg(name=(column, "nunique"))` to count, or count the rows of the distinct frame with `"size"`.
- `nunique` does not count a missing value; polars-shaped `n_unique` counts a missing value as one value, as polars does. `nunique(dropna=False)` is refused.
- On the polars-shaped frame, `unique(keep="first")`, `keep="last"` and `maintain_order=True` are refused, since a plan has no row order; sort the result instead.

## Related

- How do I count the rows of a table? (rank 62, works)
- How do I find (not drop) duplicate rows? (rank 57, works; no page yet)
- How do I take the first or last N rows? (rank 65, works)
- How do I validate data: nulls, uniqueness, ranges? (rank 59, works; no page yet)

# How do I group by a column and sum another column?

Call `df.groupby("region")["amount"].sum()` (or `agg(total=("amount", "sum"))` to name the output) on a pandas-shaped frame, or `group_by("region").agg(kpl.col("amount").sum())` on a polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `groupby(...)` sorts the groups by their keys, as pandas does (`sort=True`); with `sort=False` the rows come back in no promised order. A polars-shaped `group_by` promises no order either, so sort the answer with `.sort(...)`.
- A pandas-shaped `groupby` leaves out the rows whose key is missing; `dropna=False` keeps them as one group, last. The polars-shaped `group_by` keeps a NULL key as a group of its own.
- Missing values are skipped by `sum`. A group with no values sums to 0 in the pandas-shaped frame; `sum(min_count=1)` leaves it missing.
- The key columns come first in the answer and are always columns: a komira frame has no index, so `as_index` changes nothing.
- A sum of an integer column is `int64`, and a sum of a float column, as in the example, is `float64`. A polars-shaped `.alias("total")` names the output column, as `agg(total=...)` does on the pandas-shaped frame.
- `agg` takes the name of a reduction (`"sum"`, `"mean"`, `"min"`, `"max"`, `"count"`, `"size"`, `"nunique"`), not a Python function. `komira.NamedAgg` is refused: use a tuple, `agg(out=("column", "func"))`.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9, works)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- How do I compute several aggregates at once with named outputs? (rank 25, works; no page yet)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)

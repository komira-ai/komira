# How do I count rows per group?

Use `df.groupby(keys).size()`, or `agg(name=(column, "size"))` to name the count, on a pandas-shaped frame, or `group_by(keys).len()` on a polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `groupby(...).size()` counts rows and names its column `size`; `agg(orders=("order_id", "size"))` counts the same rows under the name you give. The polars-shaped `len()` names its column `len` (pass a name to change it).
- `groupby(...).count()` is different: it counts the values that are not missing, per column. `size()` and `"size"` count rows.
- `groupby` sorts by its keys, as pandas does; add `sort_values` to rank groups by their count. The polars-shaped frame returns no promised order, so sort it.
- pandas' `Series.value_counts()` is refused by name; `df.groupby(column).size()` with `sort_values("size", ascending=False)` is the spelling its message gives.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4, works)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9, works)

# How do I count how many times each value appears?

Group by the column and count the rows: `df.groupby("city").size()` or `agg(n=(column, "size"))` on a pandas-shaped frame, or `group_by("city").len()` on a polars-shaped one; then sort the counts.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `groupby(column).size()` counts the rows of each group in a column named `size`; the polars-shaped `group_by(column).len()` names it `len` (an `Int64`, where polars gives `UInt32`). `agg(n=(column, "size"))` names it as you say.
- Sort the counts: no grouping promises a row order. Rows with the same count have no promised order among themselves, so add the value as a second sort key, as the example does.
- `size` counts every row of a group. `count` counts the rows where a column is not missing, and `nunique` the distinct values.
- A pandas-shaped `groupby` leaves out the rows whose value is missing (`dropna=False` keeps them as one group); the polars-shaped `group_by` counts NULL as a value of its own.
- `Series.value_counts` is refused: a pandas `value_counts` gives a Series indexed by the values, and a komira Series has no index. The message, printed last in the example, names the spelling to use.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4, works)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)
- How do I compute several aggregates at once with named outputs? (rank 25, works; no page yet)

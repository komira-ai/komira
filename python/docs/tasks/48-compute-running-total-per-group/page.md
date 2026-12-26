# How do I compute a running total per group?

Sort a pandas-shaped frame and take `groupby(key)[column].cumsum()`, or sort a polars-shaped one and take `pl.col(column).cum_sum().over(key)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Each row is added to the rows before it in its group, one row at a time, even where two rows share a sort value.
- A pandas-shaped `cumsum()`, `cummin()` and `cummax()` follow the order the frame was sorted into, so call `sort_values` first; on a frame that is not sorted they are refused, since it has no row order.
- `groupby(key)[column].transform("cumsum")` is refused today (`transform` takes count, max, mean, min or sum); use `cumsum()` on the group.
- A missing value stays missing in the running total (`skipna=True`).
- The new column is assigned to the frame and runs with it; `materialize()` runs the frame. On the polars-shaped frame `with_columns` adds it and `collect()` runs it.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47, partial)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, works)

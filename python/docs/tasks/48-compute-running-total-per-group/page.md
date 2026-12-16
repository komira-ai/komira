# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ...)` in SQL, or sort a pandas-shaped frame and take `groupby(key)[column].cumsum()`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The window frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it in its partition; without `ROWS`, SQL's default frame treats rows with equal `ORDER BY` values as one step.
- A pandas-shaped `cumsum()`, `cummin()` and `cummax()` follow the order the frame was sorted into, so call `sort_values` first; on a frame that is not sorted they are refused, since it has no row order.
- `groupby(key)[column].transform("cumsum")` is refused today (`transform` takes count, max, mean, min or sum); use `cumsum()` on the group.
- A missing value stays missing in the running total (`skipna=True`).
- The new column is assigned to the frame and runs with it; `materialize()` runs the frame.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47, partial)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, works)

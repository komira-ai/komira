# How do I get the top N rows per group?

On the pandas-shaped frame, rank within each group and keep the rows ranked N or better: `groupby(key)[column].rank(method="first")` on a sorted frame numbers the rows of each group. On the polars-shaped frame, filter on `rank("ordinal").over(key)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `rank <= 2` keeps the first two rows of each group. Rows tied on every sort key are numbered in no promised order: sort by a key that tells them apart (`["region", "amount", "rep"]`) when the cut can fall inside a tie.
- `groupby("region")["amount"].rank(method="min", ascending=False)` ranks each row within its group. `method="min"` gives tied rows the same rank, so a tie at the cut keeps more than N rows; `method="first"` gives tied rows the order of the frame's sort, so sort the frame first (it is refused on a frame that is not sorted, which has no row order). On the polars-shaped frame `rank("ordinal").over("region")` does the same. `groupby().head(n)`, `groupby().cumcount()`, `groupby().nlargest(n)` and `DataFrame.nlargest` are not there: pandas' `head` keeps each group's first rows in the frame's row order and index, and `nlargest(keep="first")` breaks ties by that order, and a frame has neither (komira-ai/komira#2377).
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.
- For the single top row per group, keep `rank == 1`, or take the group's `max` and merge it back.

## Related

- How do I remove duplicate rows? (rank 13, works; no page yet)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)

# How do I sort rows by one or more columns?

Call `sort_values` on a pandas-shaped frame or `sort` on a polars-shaped one with a list of columns and a list of directions.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Every key has its own direction: `ascending=[True, False]` in `sort_values`, `descending=[False, True]` in `sort`.
- Rows that tie on every key come out in no promised order, because no sort is stable. Add a column that breaks the ties, as example.py adds `name`.
- Where NULLs go depends on the skin. `sort_values` puts NULLs last in both directions; `na_position="first"` moves them to the front. polars puts them first, and `nulls_last=True` moves them to the end. `na_position` applies to every key of the call; `nulls_last` takes one bool for all keys or a list with one per key.
- `sort_values(kind="stable")`, `sort_values(kind="mergesort")` and `sort(maintain_order=True)` are refused, because they ask for a stable sort; `sort_values(inplace=True)` and `sort_values(key=...)` are refused too. Sort by more columns, or assign the sort key as a column first and sort by it.
- `sort_index` is refused, since a komira frame has no index. `sort_values` and `sort` return a new frame; the order holds when the frame runs at `materialize()` or `collect()`.
- A sorted frame keeps its order through `head`, a filter and a column selection that keeps the sort columns, so `sort_values("score", ascending=False).head(3)` gives the three highest scores.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65, works)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47, partial)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)

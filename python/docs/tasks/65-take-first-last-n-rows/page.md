# How do I take the first or last N rows?

Sort, then take N: `sort_values(...).head(n)` / `.tail(n)` on a pandas-shaped frame, and `sort(...).head(n)` / `.tail(n)` on a polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A table has no row order of its own, so "first" and "last" mean first and last by a sort. Without a sort, `head(n)` returns some `n` rows, and the example sorts so its output is the same on every run.
- `tail(n)` needs a sorted frame and keeps that sort's order: it is the first `n` rows of the reversed sort, sorted back. On an unsorted frame it is refused, and so is `tail` after `head`: take the tail before the head. Or sort descending and take `head(n)`, as the example does for the last two by `id`.
- A negative count (`head(-2)`, `tail(-2)`) is refused, since it needs the row count: sort and ask for the rows you want.
- Rows that tie on the sort key at the cut come out in no promised order: add a column to break the ties (`sort_values(["score", "id"])`).
- The pandas names `iloc` and `loc` are refused, since a komira frame has no index: use `sort_values(...).head(n)`.
- On the polars-shaped frame, `slice(offset, length)` with an offset, and `tail`, need a sorted frame, and `top_k(k, by=...)` / `bottom_k(k, by=...)` take the largest or smallest `k` rows in no particular order.

## Related

- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)

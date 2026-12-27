# How do I get the top N rows per group?

Number the rows in each group with `ROW_NUMBER() OVER (PARTITION BY ... ORDER BY ...)` in a subquery and keep the first N, or on the pandas-shaped frame rank within each group and keep the rows ranked N or better: `rank(method="first")` on a sorted frame numbers the rows as `ROW_NUMBER` does.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `rn <= 2` and `rn < 3` keep the first two rows of each group, and `rn BETWEEN 1 AND 2`, `rn IN (1, 2)` give the same rows. Rows tied on every `ORDER BY` key are numbered in no promised order, in DuckDB too: add a key that tells them apart (`ORDER BY amount DESC, rep`) when the cut can fall inside a tie. `RANK() OVER (...) AS rk` with `rk <= 2` keeps every row tied within the first two places, as DuckDB does, so a tie at the cut keeps more than two rows. A NULL in the `PARTITION BY` column forms one group of its own, and NULLs in the `ORDER BY` column come last in both directions.
- `QUALIFY` filters on the window's result without the subquery: `SELECT region, rep, amount FROM sales QUALIFY row_number() OVER (PARTITION BY region ORDER BY amount DESC) <= 2`.
- The subquery needs an alias (`ranked` in `example.py`). `SELECT *` next to a window function works.
- On the pandas-shaped frame, `groupby("region")["amount"].rank(method="min", ascending=False)` ranks each row within its group. `method="min"` gives tied rows the same rank, so a tie at the cut keeps more than N rows; `method="first"` gives tied rows the order of the frame's sort, so sort the frame first (it is refused on a frame that is not sorted, which has no row order). On the polars-shaped frame `rank("ordinal").over("region")` does the same. `groupby().head(n)`, `groupby().cumcount()`, `groupby().nlargest(n)` and `DataFrame.nlargest` are not there: pandas' `head` keeps each group's first rows in the frame's row order and index, and `nlargest(keep="first")` breaks ties by that order, and a frame has neither (komira-ai/komira#2377).
- Rows come back in no promised order unless sorted: add `ORDER BY` or `sort_values`.
- For the single top row per group, write `rn = 1` or `rn <= 1`, or take the group's `max` and join it back.

## Related

- How do I remove duplicate rows? (rank 13, works; no page yet)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)

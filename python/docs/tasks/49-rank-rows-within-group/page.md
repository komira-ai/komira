# How do I rank rows within a group?

In SQL use `RANK()`, `DENSE_RANK()` or `ROW_NUMBER()` with `OVER (PARTITION BY ... ORDER BY ...)`; in the pandas-shaped frame use `groupby(key)[column].rank(method="min")` or `method="dense"`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `RANK` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `DENSE_RANK` does not skip (1, 1, 2); `ROW_NUMBER` gives every row its own number, so add a tie-breaker to the `ORDER BY` (here `rep`) to make it deterministic.
- pandas-shaped `rank` returns float64, as pandas does, and `ascending=False` ranks the largest value first. `method="min"` matches SQL `RANK` and `method="dense"` matches `DENSE_RANK`; `na_option` takes `"keep"`, `"top"` and `"bottom"`.
- pandas' default `method="average"` and `method="first"` are refused today, each with an error naming `min` and `dense`; pass the method explicitly. Use SQL `ROW_NUMBER` for the `"first"` behaviour. `rank(pct=True)` is refused too.
- To keep only some ranks, filter with `QUALIFY`, which runs after the window functions (`QUALIFY rank() OVER (...) = 1`, or on the rank's alias), or compute the rank in a subquery and filter it in the outer `WHERE`. `SELECT *` next to a window function works. pandas `groupby(...).cumcount()` is not supported.
- A named window (`OVER w` with a `WINDOW` clause) is refused: write the window inline in each `OVER (...)`.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47, partial)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, works)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)

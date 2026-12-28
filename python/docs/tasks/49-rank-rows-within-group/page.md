# How do I rank rows within a group?

On the polars-shaped frame use `pl.col(column).rank(method).over(key)` with `"min"`, `"dense"`, `"max"`, `"average"` or, on a sorted frame, `"ordinal"`; on the pandas-shaped frame use `groupby(key)[column].rank(method=...)` with `"min"`, `"dense"`, `"max"`, `"average"` or, on a sorted frame, `"first"`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `"min"` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `"dense"` does not skip (1, 1, 2); `"ordinal"` gives every row its own number in the frame's sort order, so sort by a tie-breaker too (here `rep`) to make it deterministic. It is refused on a frame that is not sorted.
- The polars-shaped `rank` returns an Int64 (polars gives UInt32), and a Float64 for `"average"`; `descending=True` ranks the largest value first.
- pandas-shaped `rank` returns float64, as pandas does, and `ascending=False` ranks the largest value first; `na_option` takes `"keep"`, `"top"` and `"bottom"`.
- `method="max"` gives tied rows the highest of their ranks and pandas' default `"average"` the mean of the lowest and highest. `method="first"` numbers tied rows in the frame's sort order, as `"ordinal"` does, so it needs a sorted frame and is refused on one that is not. `pct=True` divides each rank by the number of values in the group (`"dense"`: by the number of distinct values).
- To keep only some ranks, filter on the rank: `df[rank <= 2]` or `lf.filter(... <= 2)` ([rank 47](../47-get-top-n-rows-per-group/page.md)). pandas `groupby(...).cumcount()` is not supported.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47, partial)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, works)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)

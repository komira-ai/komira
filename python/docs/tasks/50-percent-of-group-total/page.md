# How do I compute each row's percent of its group total?

Divide a pandas-shaped column by `groupby(...).transform("sum")`, the group total beside each row; `.round(1)` on the column keeps one decimal.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `transform("sum")` is a Series of the frame: it can sit inside any column expression, as in `df["amount"] / ... * 100`, or be assigned as a column of its own, which goes after the frame's columns.
- `Series.round` rounds halves to even, as pandas does: 2.5 rounds to 2. This example has no exact half.
- Each row stays: `transform("sum")` puts the group total beside every row, unlike `groupby(...).sum()`, which collapses the rows. `transform` takes `"sum"`, `"mean"`, `"min"`, `"max"` or `"count"`.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)

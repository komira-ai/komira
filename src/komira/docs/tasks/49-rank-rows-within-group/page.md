# How do I rank rows within a group?

Rank inside a window: `col("amount").rank("min", descending=True).over("region")` ranks each row among the rows of its region.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `rank` takes polars' methods: `"min"` gives tied values their lowest rank and leaves a gap after them, as SQL's `RANK` does; `"dense"` leaves no gap, as `DENSE_RANK` does; `"ordinal"` numbers the rows one by one, as `ROW_NUMBER` does; `"max"` gives tied values their highest rank, and `"average"` (the default) the mean of their ranks, as a Float64.
- `"ordinal"` numbers tied values in the order of `over`'s `order_by`, here by rep: a frame has no row order, so without `order_by` (or a `sort` before it) `"ordinal"` is refused when the frame is collected (`EXPRESSION_UNSUPPORTED`).
- Without `over`, `rank` ranks every row of the frame, as the second table does.
- To keep the best of each region, the rows a descending `"min"` rank gives 1, the third table keeps the rows whose amount is their region's largest: `filter(col("amount") == col("amount").max().over("region"))`; both north reps tie. To filter on a rank, make it a column with `with_columns` first and filter on that column: a `rank` inside `over` written in `filter` itself is refused when the frame is collected today (komira-ai/komira#3091).
- A NULL ranks NULL and takes no rank. The ranks are Int64 (polars: UInt32).
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, partial)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, partial)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)

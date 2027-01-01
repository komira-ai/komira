# How do I get the top N rows per group?

Number the rows of each group with `col("amount").rank("ordinal", descending=True).over("region", order_by=["rep"])` and keep the numbers up to N with `filter`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `rank` inside `over("region")` ranks each row within its region, largest first with `descending=True`. `"ordinal"` gives every row its own number, as SQL's `ROW_NUMBER` does, and numbers tied values in the order of `over`'s `order_by`: a frame has no row order, so without `order_by` (or a `sort` before it) `"ordinal"` is refused when the frame is collected (`EXPRESSION_UNSUPPORTED`).
- To keep the rows that tie at the N-th place, rank with `"min"` instead, which gives tied values one rank, as SQL's `RANK` does.
- Make the rank a column first, with `with_columns`, and filter on that column. A `rank` inside `over` written in `filter` itself, as SQL's `QUALIFY` does, is refused when the frame is collected today (komira-ai/komira#3091).
- The top row of each region needs no rank: `filter(col("amount") == col("amount").max().over("region"))` keeps the rows whose amount is their region's largest, as the second table does. A `max` inside `over` can sit in `filter` itself; where two rows tie at the top, it keeps both.
- A group with fewer than N rows keeps all of them: north has one rep.
- polars' `group_by(...).head(n)` is not in the Mojo package: number the rows as above.
- `sort` takes one direction for all its columns, so the first table sorts by region and then by the row number, which is largest amount first.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, partial)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)

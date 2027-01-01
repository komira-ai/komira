# How do I sort rows by one or more columns?

Sort the frame with `sort("team", "score")`: the keys in order, upwards unless `descending=True`, NULLs first unless `nulls_last=True`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `descending` and `nulls_last` hold for every key of one `sort`; polars' list of one direction per key is not in the Mojo package yet. For one key upwards and another downwards, the example adds a column that ranks a key from the top, `col("score").rank("dense", descending=True)`, sorts by it upwards and drops it with `select`. The rank works on text as on numbers, and a NULL ranks NULL, so `nulls_last` still places it.
- NULLs come first by default, as in polars; SQL's `ORDER BY` puts them last. Cy has no score, so `nulls_last=True` puts Cy after the other red rows.
- Rows with equal keys come in no promised order: add a key, as the last frame does with `name`, when the order of ties matters.
- A frame has no row order without `sort`, so a frame that prints more than one row ends in `sort`. `select` after `sort` keeps the order.

## Related

- How do I look at the first rows, row count and columns of a dataset? (rank 5, no Mojo page yet)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)

# How do I take the first or last N rows?

Sort, then `head(n)`: `sort("id").head(2)` is the first two rows, and `sort("id", descending=True).head(2)` the last two.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- A frame's rows come in no promised order, so `head(n)` of an unsorted frame returns some `n` rows. Sort first, by keys that leave no ties among the rows you keep.
- There is no `tail` in the Mojo package: sort downwards and take `head(n)`, then sort upwards again to list the rows in their own order.
- `head()` with no count takes 5, and a count past the end takes every row; a negative count is refused when the frame runs.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)

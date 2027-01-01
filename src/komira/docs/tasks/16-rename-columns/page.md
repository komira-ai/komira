# How do I rename columns?

Name each column with `alias` in `select`: `orders.select(col("order_id").alias("id"), ...)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `select` keeps only the columns it lists, so to rename one column and keep the others, list them all, the renamed one with `alias`, as the second table does. `select` takes either expressions or names, not both in one call, so every column there is written `col(...)`.
- `alias` names a computed column too. `with_columns` adds it after the columns the frame has, or replaces the column of that name, and leaves the others as they are.
- Two outputs of one verb with one name are refused when the frame is collected, with the code `NAME_DUPLICATED`, as the last line shows.
- polars' `LazyFrame.rename({...})` is not in the Mojo package: rename with `alias` as above.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- How do I change a column's data type? (rank 12, no Mojo page yet)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17, partial)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)

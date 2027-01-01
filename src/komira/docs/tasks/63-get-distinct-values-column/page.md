# How do I get the distinct values of a column?

Keep the column and take its distinct rows: `select("region").unique()`, sorted for a stable order.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `unique()` keeps one row per distinct row, in no order, so the frame ends in `sort`. NULL is a value of its own, as in polars: a NULL equals a NULL here, and `sort` puts it first.
- There is no `n_unique` in the Mojo package: the count of distinct values is the row count of `unique()`, `select(komira.len())`. `drop_nulls()` before the count leaves NULL out.
- `select` of two columns, then `unique()`, gives the distinct pairs.
- `keep="none"` keeps only the rows whose value no other row has. `unique("region")` on a subset keeps one whole row per value, any one of them; `keep="first"` and `keep="last"` need a row order, which a frame does not promise, and `collect` refuses them.
- To use the values in Mojo, read them from the sorted answer with `table().value_str(column, row)`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)

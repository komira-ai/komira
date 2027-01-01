# How do I select or drop columns?

Name the columns to keep with `select("order_id", "customer", "amount")`, or give column expressions such as `col("amount").alias("total")`. To drop columns, select the ones that stay.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- This page shows part of the task. The Mojo package has no `drop` yet, which in polars keeps every column but the ones named: komira-ai/komira#3086. Until it lands, drop columns by selecting the rest, as the example does to drop `region` and `note`.
- `select` keeps the columns in the order you name them, not in the file's order. `column_names()` of a collected frame lists the columns; `head(0)` collects no rows, only the names.
- A name the frame does not have fails when the frame runs, and the error names it and lists the frame's columns.
- Rows come in no promised order unless the frame sorts them, so a frame that prints more than one row ends in `sort`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)

# How do I turn a table into a list of dicts?

Collect the frame and build a `List[Dict[String, String]]` from `result.table()`, one `Dict` per row from column name to value.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- A Mojo `Dict` holds values of one type, so the frame casts every column to text, `col("id").cast("string")`, and `to_dicts` reads each cell with `value_str`. `column_names()` gives the keys, in the frame's order.
- The other shape, one list per column, is a `Dict[String, List[String]]` built the same way.
- To keep a value's type, read it with the reader of its column: `value_i64` for an integer, `value_f64`, `value_str` and `value_bool` for the others (see [rank 33](../33-turn-query-result-pandas-polars-arrow/page.md)).
- The `Table` belongs to the `Result`, so the program keeps the `Result` while it reads it. The value readers do not say a cell is NULL; ask the column with `is_null_at` first, as [rank 68](../68-loop-over-rows-table/page.md) does.
- Rows come in no promised order unless the frame sorts them, so the frame ends in `sort("id")`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I loop over the rows of a table?](../68-loop-over-rows-table/page.md) (rank 68)

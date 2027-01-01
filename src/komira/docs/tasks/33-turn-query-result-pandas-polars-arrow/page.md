# How do I turn a query result into pandas, polars or Arrow?

`collect()` gives a `Result`, and `result.table()` lends its rows as an Arrow `Table`. pandas and polars are Python libraries; in Mojo the answer is Arrow.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- A `Result` prints as a table, and has `num_rows()`, `num_columns()` and `column_names()`.
- `table()` lends the rows as a `Table` of the package `arrow`, which `komira` depends on: `column_index(name)` finds a column, and `value_i64(column, row)`, `value_f64`, `value_str` and `value_bool` read a cell. The Table belongs to the Result, so the program keeps the Result while it reads it.
- Collecting the frame again runs it again, and gives a new `Result`.
- Rows come in no promised order unless the frame sorts them, so the frame ends in `sort("order_id")`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)

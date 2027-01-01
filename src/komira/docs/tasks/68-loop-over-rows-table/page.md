# How do I loop over the rows of a table?

Collect the frame, then loop over `range(table.num_rows())` of `result.table()` and read each cell with `value_i64(column, row)` or `value_str(column, row)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `table()` lends the rows as a `Table` of the package `arrow`, which `komira` depends on: `column_index(name)` finds a column, and `value_i64`, `value_f64`, `value_str` and `value_bool` read a cell. The `Table` belongs to the `Result`, so the program keeps the `Result` while it loops.
- The value readers do not say a cell is NULL. The rows come in batches, `chunk(i)` for `i` in `range(num_chunks())`, and a batch's `column_at(c).is_null_at(row)` says whether a cell is NULL before it is read.
- A loop that sums or filters is work the frame does in the engine: `group_by(...).agg(...)` leaves the loop a few rows to print.
- Rows come in no promised order unless the frame sorts them, so each frame ends in `sort`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I turn a table into a list of dicts?](../67-turn-table-list-dicts/page.md) (rank 67)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)

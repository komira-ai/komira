# How do I concatenate (stack) tables with the same columns?

Call `concat([jan, feb])`: it puts the rows of one frame after the rows of the other and keeps every row.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- A frame is a value that is not copied implicitly, so a list holds `jan.copy()` of a frame the program uses again.
- Every frame of a `concat` has the same column names, in the same order, and the same types. Frames whose columns differ are refused when the stack is collected, with the code `EXPRESSION_UNSUPPORTED`, as the last line shows; a missing column is not filled with nulls.
- To tag each row with the table it came from, add a constant column to each frame, `with_columns(lit("jan").alias("month"))`, and `select` the columns in one order, as the second table does.
- `concat` keeps rows that repeat; `unique()` on the result drops them, as the two counts show: 4 rows for a file stacked on itself, 2 after `unique()`.
- The rows of a `concat` come back in no promised order, so the example sorts before it prints.

## Related

- How do I join two tables on a key? (rank 10, no Mojo page yet)
- How do I remove duplicate rows? (rank 13, no Mojo page yet)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)

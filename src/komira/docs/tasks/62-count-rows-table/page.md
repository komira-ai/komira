# How do I count the rows of a table?

Count in the engine with `select(komira.len())`: the answer is one row holding the count.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `komira.len()` counts every row, as polars' `pl.len()`, and `col("score").count()` counts the values that are not NULL: five items, four scores. `import komira` and `komira.len()` keep Mojo's own `len` usable; `from komira import len` hides it.
- To count the rows that match a condition, `filter` first; to count per group, `group_by(...).agg(komira.len())`.
- The count is a cell of the answer: `table().value_i64(0, 0)` reads it, and `Int(...)` makes it a Mojo `Int`.
- A collected `Result` answers `num_rows()` too, but it holds every row it counts; `select(komira.len())` returns one row however big the file is.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)

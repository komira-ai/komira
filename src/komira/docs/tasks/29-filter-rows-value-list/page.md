# How do I filter rows where a value is in a list?

Filter by an `==` per value joined with `|`: `filter((col("region") == "east") | (col("region") == "north"))`; negate it with `~`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- polars' `is_in([...])` is not in the Mojo package yet. A comparison per value, joined with `|`, keeps the same rows, and `~` keeps the others.
- For a list the program holds, build the predicate from it, as the example's `is_in(column, values)` does: one `==` per value, joined with `|`. It is a function of the program, not of the package.
- A NULL region equals no value, so a row with one is kept by neither the filter nor its negation.
- Numbers work the same way: `col("order_id") == 2`.
- Rows come in no promised order unless the frame sorts them, so each frame ends in `sort`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)

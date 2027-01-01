# How do I standardize inconsistent category spellings?

Trim and lower-case the column, `col("category").str.strip_chars().str.to_lowercase()`, then map the known misspellings through a lookup table with a left join and `fill_null`, or with `when/then/otherwise` for a few.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The first table shows the spellings as they are, each between brackets, `"[" + col("category") + "]"`, so the spaces show: eight values for three categories.
- `str.strip_chars()` removes the whitespace at both ends and `str.to_lowercase()` the case. `strip_chars` takes a column, not a computed string, so it comes first.
- The left join on the cleaned value keeps every sale; the table's `clean` is NULL where it has no fix, and `col("clean").fill_null(col("category"))` keeps the cleaned value there.
- For a few fixes, `when(col("category") == "tys").then("toys").otherwise(col("category"))` needs no table.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, partial)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55, partial)

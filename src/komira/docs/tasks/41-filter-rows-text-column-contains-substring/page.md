# How do I filter rows where a text column contains a substring?

Filter with `col("name").str.contains("Widget", literal=True)`: the rows whose name contains the text stay.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `str.contains` takes only `literal=True`, the text itself, so `(` and `.` need no escaping. A regular expression, polars' default, is refused when the frame runs, with the message the example prints (komira-ai/komira#3087).
- The match is case-sensitive. For a match that ignores case, lower-case the column with `str.to_lowercase()` and look for the lower-case text.
- `str.starts_with` and `str.ends_with` take the text as it is too. `~` keeps the rows that do not contain the text.
- A NULL name gives NULL, not false, and `filter` keeps only true: product 6 is in no answer, with `~` or without.
- Rows come in no promised order unless the frame sorts them, so a frame that prints more than one row ends in `sort`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I extract part of a string with a regex? (rank 40, no Mojo page yet)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)

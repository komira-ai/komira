# How do I replace specific values such as 'N/A' with null?

Pick NULL where the value is a placeholder and the value elsewhere: `when(col("score") == -1).then(None).otherwise(col("score")).alias("score")`, with the placeholders joined by `|` when there are several. The Mojo package's `scan_csv` takes no list of spellings to read as NULL, so the example reads them as values and replaces them after, and this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `then(None)` gives NULL, and `otherwise(col(...))` keeps the value; `alias` gives the new column its old name, so `with_columns` replaces the column in place.
- The package has no `is_in`, so several placeholders are one `==` each joined with `|`. `nulled` in the example builds that condition from a list of spellings and runs over each text column. Matching is exact, so `N/A` and `n/a` are listed apart.
- After the replacement the values are real NULLs: `count`, `min` and `sum` skip them, as the third table shows, where `min` of the raw column finds the placeholder -99.
- polars' `scan_csv(null_values=[...])` is not in the Mojo package, nor is pandas' `replace`: komira-ai/komira#2401. There is no probe beside this page, because a probe must compile and a keyword the package does not have does not.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I filter rows by a list of values?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)

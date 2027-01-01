# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `select(komira.len())`, take the first rows of a sorted frame with `head(n)`, and read the columns from a result's `column_names()` or its printed table.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- `head(n)` of an unsorted frame returns some `n` rows. Sort first, with keys that leave no ties among the rows you keep. `head()` with no count takes 5.
- `head(0)` returns no rows, and its result still has the file's columns: `print` writes their names and types, and `column_names()` gives the names as a list.
- `komira.len()` counts the rows and `col("fare").count()` the values that are not NULL, so the two side by side show the missing fare: four values in five rows.
- A collected `Result` also answers `num_rows()` and `num_columns()`, but it holds every row it counts; `select(komira.len())` counts in the engine and returns one row.
- `print` shows at most 20 rows of a result, then the row count.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- How do I sort rows by one or more columns? (rank 8, no Mojo page yet)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)

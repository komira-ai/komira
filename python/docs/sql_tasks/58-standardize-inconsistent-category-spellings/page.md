# How do I standardize inconsistent category spellings?

Trim and lower-case the column, then map the remaining misspellings with a lookup table joined in or a `CASE`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (8). A second `COPY` writes `fixes.csv`, one row.
- The first query shows the spellings as they are, each between brackets so that its spaces show: eight values for three categories.
- `trim()` removes the spaces at both ends and `lower()` fixes the case, so `Books`, `  books` and `BOOKS ` become `books` and group together.
- A lookup table (`fixes.csv`, joined with `LEFT JOIN` and `coalesce`) turns known misspellings into the right value and leaves every other value as cleaned; a `CASE` does the same for a few fixes.
- The `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and the example prints it as its digits.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- How do I replace specific values such as 'N/A' with null? (rank 55)

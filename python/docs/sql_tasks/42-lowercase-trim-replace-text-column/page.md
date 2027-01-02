# How do I lowercase, trim and replace text in a column?

Call `lower`, `trim` and `replace` on the column in the `SELECT` list; they nest, so one expression does all three.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `trim(s)` takes the spaces off both ends of a value and leaves the ones inside, as the second query shows: `' cy   LEE'` keeps its three inner spaces. `ltrim` and `rtrim` take them off one end only. With a second argument, `trim(s, chars)`, `ltrim(s, chars)` and `rtrim(s, chars)` take off any of the characters of `chars` instead of spaces, as DuckDB does.
- `replace(s, from, to)` replaces every occurrence of `from`, and matches it as plain text, not as a pattern. `lower` and `upper` change the case of every letter.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)

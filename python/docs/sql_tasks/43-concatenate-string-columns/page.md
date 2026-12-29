# How do I concatenate string columns?

Join the columns and the text between them with `||`, or call `concat`, or `concat_ws` with a separator, in the `SELECT` list. `||` gives NULL when any value is NULL; `concat` and `concat_ws` skip a NULL value.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- `a || b` is NULL when either side is NULL, as in DuckDB, so Bo's name in the last query is NULL. A side that is not a string is refused by name: DuckDB casts it to text, and here you write `CAST(x AS VARCHAR)`.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true, QUOTE '')` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `QUOTE ''` makes `COPY` write no quotes, so Bo's empty middle initial is an empty field, which `read_csv` reads back as NULL. With the default quote `COPY` writes it as `""`, which reads back as an empty string, and `concat_ws` keeps an empty string: Bo's name would have two spaces. A literal NULL string is refused today in a query of literal rows.
- `concat` joins its arguments as they are and skips a NULL one. `concat_ws(sep, ...)` puts `sep` between the values and skips a NULL one together with its separator, so Bo's name has one space, not two.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)

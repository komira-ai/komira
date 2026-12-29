# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `read_csv('<file>', delim = '|')`, read a file with no header line with `read_csv('<file>', header = false)`, and skip the lines above the header with `read_csv('<file>', skip = n)`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, ...)`, which answers one column, `Count`, with the number of rows it wrote. `DELIMITER` is the character `COPY` writes between the cells, and `HEADER false` writes no header line; a cell that holds the delimiter is quoted (`"Bo, Jr."`).
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`).
- Lines above the header: `read_csv('<file>', skip = n)` skips the first `n` lines, as DuckDB's `skip` does, and the next line holds the column names (or the first record, with `header = false`). A skipped line ends at a line feed, a carriage return plus line feed, or a lone carriage return, and a quote in it does not open a field. A negative `skip` is refused, and a `skip` that leaves no line to read is refused with `CSV_SKIP_PAST_END`.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)

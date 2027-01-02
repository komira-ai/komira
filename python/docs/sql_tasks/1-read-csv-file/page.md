# How do I read a CSV file?

Read it in the query with `read_csv('<file>')`: `SELECT * FROM read_csv('people.csv')` takes the column names from the header line and the types from the rows.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- An empty field reads as NULL, printed `NULL`.
- Every value the example prints is an integer or a string. A float would print as `7.0`, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- `read_csv` takes options after the file name, each written `name = value`: `header` (`true` by default) and `delim` (one character; `sep` and `delimiter` are the same option). With `header = false` the header line is read as a row, so here every column is text, and the columns are named `column0`, `column1`, ... as DuckDB names them.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I read a Parquet file? (rank 15)
- How do I read many files matching a pattern into one table? (rank 19)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)

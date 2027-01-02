# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `count(*)`, take the first rows with `ORDER BY ... LIMIT n`, and read the column names from a `LIMIT 0` query over the file.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'trips.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- The CSV file is read in the query, with `read_csv('<file>')`.
- `count(*)` counts the rows. `count(fare)` counts the values that are not NULL, so it shows the missing fare: 4 values in 5 rows.
- `LIMIT` with no `ORDER BY` returns some rows, not the first ones. Sort first, with keys that leave no ties among the rows you keep.
- `SELECT * FROM read_csv('trips.csv') LIMIT 0` returns no rows, so the output is the column names and `(0 rows)`.
- Every value the example prints is an integer or a string. A float would print as `7.0`, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- `DESCRIBE` fails with a syntax error today; the `LIMIT 0` query gives the column names. A column's type is not printed: `typeof` is refused by name today.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)

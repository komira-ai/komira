# How do I write a table to Parquet?

Run `COPY (query) TO 'file.parquet' (FORMAT parquet)`: it writes the query's rows to one Parquet file and answers how many it wrote.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- `COPY` writes the rows of any query, so it also writes a whole table (`COPY (SELECT * FROM read_csv('orders.csv')) TO ...`). Put an `ORDER BY` in the query when the file's row order matters.
- It answers one row, `Count`, the rows written. The write replaces an existing file.
- `COMPRESSION zstd` in the options picks the codec the file is written with, as in DuckDB.
- SQL has no statement that prints a file, so the example reads each file back with `read_parquet`.
- One file per `COPY`. Add `PARTITION_BY (<columns>)` to write a directory of files partitioned by those columns, as DuckDB does.
- Every value the example prints is an integer or a string, and `sum` of an integer column is a `DECIMAL(38, 0)`, which prints as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

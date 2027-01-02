# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Name the file in the query: its path in `FROM 'sales.csv'`, or `read_csv('<file>')` and `read_parquet('<file>')`. A CSV file and a Parquet file join in one query, and `WITH` names a table that is no file. SQL text cannot name a DataFrame: a DataFrame is a frame of the Python package, whose verbs are the query ([the frame page of this question](../../tasks/37-run-sql-csv-parquet-file/page.md)).

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The two input files are made in the example itself: `COPY (<query of literal rows>) TO '<file>'` writes a CSV file with `(FORMAT csv, HEADER true)` and a Parquet file with `(FORMAT parquet)`, and answers one column, `Count`, with the number of rows it wrote (5 and 3).
- `FROM '<path>'` picks the reader from the extension (`.csv`, `.parquet`, `.json`, `.jsonl` or `.ndjson`; any other extension, such as `.tsv` or `.csv.gz`, is refused by name, so spell the reader out). `read_csv('<path>')`, `read_parquet('<path>')` and `read_json('<path>')` say the same by name; `read_parquet` also takes a pattern of many files (rank 19).
- A DataFrame is an object of an SDK, which SQL text cannot name. In SQL, a table that is no file is a query of its own, which `WITH` names, as the last statement does.
- `avg` answers a float, which prints as `82.5` and `200.0`, so this example prints `min` and `max`, which answer an integer: every value it prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I write a table to Parquet? (rank 27)

# How do I read a partitioned dataset and skip partitions you do not need?

Name the glob in `read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`: the `key=value` directories become columns, and a `WHERE` on one of them leaves the other directories unread.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The dataset is made in the example itself: `COPY (<query of literal rows>) TO 'sales' (FORMAT parquet, PARTITION_BY (yr, region))` writes one directory per `yr` and `region` and answers one column, `Count`, with the number of rows it wrote (6).
- The partition columns (`yr`, `region`) come after the data columns, typed from their values: whole numbers as integers, dates as dates, timestamps as timestamps, other text as strings.
- A glob such as `sales/yr=2029/*/*.parquet` reads one partition's directories alone; `hive_partitioning = false` leaves the key columns out.
- A glob that matches no file, and files whose schemas differ, are refused by name.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read Parquet or CSV files from S3? (rank 31)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

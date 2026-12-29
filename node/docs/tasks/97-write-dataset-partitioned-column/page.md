# How do I write a dataset partitioned by a column?

Add `PARTITION_BY (<columns>)` to a `COPY` run through `s.sql`: it writes one `column=value` directory per distinct value, one file in each, and answers how many rows it wrote.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, `column=value`, and one file per directory named `data_0.parquet`. `PARTITION_BY year` without parentheses names one column.
- The partition columns are not stored in the files; a reader takes them from the directory names, with Hive partitioning (`read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`).
- The target must not exist or be an empty directory, and its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`, and `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`, `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and `FILENAME_PATTERN` are refused by name.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written.
- `s.registerParquet(name, glob)` names the tree as one table, as the Python example's `register_parquet` does; the year and month directories become columns again.
- `readdirSync` with `recursive: true` lists the files; the example sorts the names, because a directory listing has no promised order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)

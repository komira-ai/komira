# How do I write a dataset partitioned by a column?

Add `PARTITION_BY (<columns>)` to a `COPY`: it writes one `column=value` directory per distinct value, one file in each, and answers how many rows it wrote.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself, with `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)`, which answers one column, `Count`, with the number of rows it wrote (4).
- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, `column=value`, and one file per directory named `data_0.parquet`. `PARTITION_BY year` without parentheses names one column.
- The partition columns are not stored in the files; a reader takes them from the directory names, with Hive partitioning (`read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`).
- The target must not exist or be an empty directory, and its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`, and `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`, `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and `FILENAME_PATTERN` are refused by name.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written.
- SQL has no statement that lists a directory, so the example reads each file of the tree by its path, which shows where `COPY` put it.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)

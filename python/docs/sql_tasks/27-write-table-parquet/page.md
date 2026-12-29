# How do I write a table to Parquet?

Run `COPY (query) TO 'file.parquet' (FORMAT parquet)`: it writes the query's rows to one Parquet file and answers how many it wrote.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- `COPY` writes the rows of any query, so it also writes a whole table (`COPY (SELECT * FROM read_csv('orders.csv')) TO ...`). Put an `ORDER BY` in the query when the file's row order matters.
- It answers one row, `Count`, the rows written. The write replaces an existing file.
- `COMPRESSION zstd` in the options picks the codec the file is written with, as in DuckDB.
- SQL has no statement that prints a file, so the example reads each file back with `read_parquet`.
- One file per `COPY`. Add `PARTITION_BY (<columns>)` to write a directory of files partitioned by those columns, as DuckDB does.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes: `sum` of an integer column is a `DECIMAL(38, 0)`, which both print as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

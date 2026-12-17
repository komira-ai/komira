# How do I convert a folder of CSV files to Parquet?

Run `COPY (SELECT * FROM read_csv('<file>.csv')) TO '<file>.parquet' (FORMAT parquet)` for each CSV file of the folder: each writes one Parquet file and answers how many rows it wrote.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The CSV files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, HEADER true)` (2, 3 and 1 rows). SQL makes no directory, so the folder is the working folder.
- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them.
- SQL has no loop and no statement that lists a folder, so the example names each file, one `COPY` per file. `COPY ... TO` takes `COMPRESSION` (for example `zstd` or `snappy`) beside `FORMAT parquet`.
- The new Parquet files read as one table through a pattern, `read_parquet('./*.parquet')`; a pattern with no folder part matches no file today.
- `sum(qty)` of an integer column prints as its digits.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)

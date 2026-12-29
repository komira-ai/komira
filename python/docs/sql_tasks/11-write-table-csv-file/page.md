# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)`: it writes the query's rows to the file and answers how many it wrote.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- `COPY (query) TO 'file' (FORMAT csv, HEADER true)` writes the rows of any query: a header row, `,` between cells, an integer NULL as an empty cell, and a string quoted only when it needs it. It answers one row, `Count`, the rows written (3 for `out.csv`). The write replaces an existing file.
- SQL has no statement that prints a file's text, so the example reads each file back with `read_csv`, which gives the cells as columns again: the empty cell of `out.csv` reads back as NULL.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name (`COPY_FORMAT_NOT_INFERRED`). A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false` (bare `HEADER` is true), `DATEFORMAT` and `TIMESTAMPFORMAT`, beside `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL`, `ARRAY` and `PARTITION_BY`. `(FORMAT csv, DELIMITER '|', HEADER false, NULL 'NA')` writes the bytes DuckDB writes for the same options; a value DuckDB refuses, or one this engine does not write (a delimiter of more than one byte), is refused by name.
- `NULLIF(0, 0)` is an integer NULL. A bare `NULL` in a `SELECT` list is refused by name today, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

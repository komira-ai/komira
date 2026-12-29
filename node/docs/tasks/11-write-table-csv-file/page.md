# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)`: it writes the query's rows to the file and answers how many it wrote.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. An empty cell of the file reads as NULL.
- `COPY (query) TO 'file' (FORMAT csv, HEADER true)` runs through `s.sql` like any statement and answers one row, `Count`, the rows written, which `print` shows. The file is then read with `readFileSync`: a header row, `,` between cells, an integer NULL as an empty cell, and a string quoted only when it needs it. The write replaces an existing file.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name (`COPY_FORMAT_NOT_INFERRED`). A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false` (bare `HEADER` is true), `DATEFORMAT` and `TIMESTAMPFORMAT`, beside `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL`, `ARRAY` and `PARTITION_BY`. `(FORMAT csv, DELIMITER '|', HEADER false, NULL 'NA')` writes the bytes DuckDB writes for the same options; a value DuckDB refuses, or one this engine does not write (a delimiter of more than one byte), is refused by name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A `Count` is a 64-bit integer too.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

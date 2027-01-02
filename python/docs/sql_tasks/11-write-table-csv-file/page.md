# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)`: it writes the query's rows to the file and answers how many it wrote.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- `COPY (query) TO 'file' (FORMAT csv, HEADER true)` writes the rows of any query: a header row, `,` between cells, an integer NULL as an empty cell, and a string quoted only when it needs it. It answers one row, `Count`, the rows written (3 for `out.csv`). The write replaces an existing file.
- SQL has no statement that prints a file's text, so the example reads each file back with `read_csv`, which gives the cells as columns again: the empty cell of `out.csv` reads back as NULL.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name (`COPY_FORMAT_NOT_INFERRED`). A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false` (bare `HEADER` is true), `DATEFORMAT` and `TIMESTAMPFORMAT`, beside `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL`, `ARRAY` and `PARTITION_BY`. `(FORMAT csv, DELIMITER '|', HEADER false, NULL 'NA')` writes the bytes DuckDB writes for the same options; a value DuckDB refuses, or one this engine does not write (a delimiter of more than one byte), is refused by name.
- `NULLIF(0, 0)` is an integer NULL. A bare `NULL` in a `SELECT` list is refused by name today, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

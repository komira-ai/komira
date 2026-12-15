# How do I write a table to Parquet?

Run `COPY (query) TO 'file.parquet' (FORMAT parquet)` through `s.sql`: it writes the query's rows to one Parquet file and answers how many it wrote.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `COPY` writes the rows of any query, so it also writes a whole table. Put an `ORDER BY` in the query when the file's row order matters. It answers one row, `Count`, the rows written, which `print` shows. The write replaces an existing file.
- `s.registerParquet(name, path)` names a Parquet file as a table, as the Python example's `register_parquet` does; `read_parquet('<file>')` in the query reads one without a name.
- `COMPRESSION zstd` in the options picks the codec the file is written with, as in DuckDB.
- One file per `COPY`. Add `PARTITION_BY (<columns>)` to write a directory of files partitioned by those columns, as DuckDB does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` of an integer column is a `DECIMAL(38, 0)`, which `String` writes as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

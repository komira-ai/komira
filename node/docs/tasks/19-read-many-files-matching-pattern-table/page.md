# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `FROM read_parquet('./sales_*.parquet')` or `registerParquet("sales", "./sales_*.parquet")` reads every file it matches as one table. For CSV, the example names each file in `read_csv('<file>')` and stacks them with `UNION ALL`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet files are made in the example itself, with `COPY (<query of literal rows>) TO '<file>' (FORMAT parquet)`, which answers one column, `Count`, with the number of rows it wrote (2, 2, 2 and 1). The CSV files are written with `writeFileSync`, because the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `read_parquet('./sales_*.parquet')` reads every file the pattern matches as one table. `notes.parquet` sits beside them and is not read, because its name does not match. The files must have the same columns in the same types.
- The pattern names its folder, `./`, here the working folder: a pattern with no folder part, `sales_*.parquet`, matches no file today and fails with `PARQUET_GLOB_NO_MATCH`.
- `registerParquet("sales", "./sales_*.parquet")` takes the same pattern as one registered table, and so does `s.addSqlBinding("sales", files("./sales_*.parquet"))`, as the Python example binds it with `add_sql_binding` and `komira.files`.
- `UNION ALL` stacks the rows of the CSV files, one `read_csv` per file. Its rows have no promised order, so the query sorts them.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum(amt)` of an integer column prints as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)

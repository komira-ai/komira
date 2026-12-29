# How do I convert a folder of CSV files to Parquet?

Loop over the folder and run `COPY (SELECT * FROM read_csv('<file>')) TO '<file>.parquet' (FORMAT parquet)` through `s.sql` for each CSV file; each `COPY` writes one Parquet file and answers how many rows it wrote.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them. The file is read in the query, where the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Each CSV file becomes its own Parquet file. `read_csv` takes one file path, so the loop names each file. `COPY ... TO` takes `COMPRESSION` (for example `zstd` or `snappy`) beside `FORMAT parquet`.
- The answer of a `COPY` is one row, `Count`; `getChild("Count")?.get(0)` reads it as a `bigint`, which a template string writes without the `n`.
- The loop sorts the names `readdirSync` gives, so the files are converted in a fixed order; a directory listing has no promised order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)

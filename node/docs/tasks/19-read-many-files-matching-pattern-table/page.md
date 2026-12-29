# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `scanParquet("./sales_*.parquet")` or `scanParquet(files("./sales_*.parquet"))` reads every file it matches as one frame. For CSV, the example scans each file with `scanCsv` and stacks the frames with `concat`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are written with `writeFileSync`, and each is written again as a Parquet file with `scanCsv("<file>").sinkParquet("<file>")`, which resolves with the number of rows it wrote (2, 2, 2 and 1); the example prints it under the name `Count`.
- `scanParquet("./sales_*.parquet")` reads every file the pattern matches as one frame. `notes.parquet` sits beside them and is not read, because its name does not match. The files must have the same columns in the same types.
- The pattern names its folder, `./`, here the working folder: a pattern with no folder part, `sales_*.parquet`, matches no file today and fails with `PARQUET_GLOB_NO_MATCH`.
- `scanParquet(files("./sales_*.parquet"))` takes the same pattern as a `files` source, which a store's URL and a credential also go in.
- `concat` stacks the rows of the CSV files, one `scanCsv` per file; the files must have the same column names and types. Its rows have no promised order, so the example sorts them.
- `len()` counts the rows of the frame, and `col("amt").sum()` of an integer column prints as its digits.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame is sorted, so every query that returns more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)

# How do I write a table to Parquet?

Build the frame you want to write and call `sinkParquet("file.parquet")` on it: it writes the frame's rows to one Parquet file and resolves with the number of rows written.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("orders.csv")` reads the CSV file as a frame, where the Python example reads it with `read_csv`. Nothing is read until `sinkParquet` or `collect()` runs the frame.
- `sinkParquet` writes the rows of any frame, so it also writes a whole table. Sort the frame when the file's row order matters: a sorted frame is written in its order. It resolves with a number, the rows written, which the example prints under the heading `Count`. The write replaces an existing file.
- `scanParquet(path)` reads a Parquet file back as a frame, with the column names and types the file was written with.
- `compression` in the options of `sinkParquet` picks the codec the file is written with (`"zstd"` when it is left out, or `"snappy"`, `"gzip"`, `"lz4"` or `"uncompressed"`).
- One file per `sinkParquet`. To write a directory of files by a column's value, run one `sinkParquet` for each value, as the page on [writing a partitioned dataset](../97-write-dataset-partitioned-column/page.md) does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` of an integer column keeps that type.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

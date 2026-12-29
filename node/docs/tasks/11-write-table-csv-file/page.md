# How do I write a table to a CSV file?

Call `sinkCSV('out.csv')` on a lazy frame: it runs the frame, writes its rows to the file and resolves with how many it wrote.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('sales.csv')`; its first line is the header, and an empty cell reads as a null.
- `sinkCSV` resolves with the number of rows written, a plain number, which the example prints under `Count`. The file is then read with `readFileSync`: a header row, `,` between cells, an integer null as an empty cell, and a string quoted only when it needs it. The write replaces an existing file.
- The destination is a local path or a `file:` URL. `compression: "gzip"` or `"zstd"` writes a compressed file. An option at a value komira does not write (another `separator`, no header line, a `nullValue`) is refused by name with `UnsupportedOperation`.
- Any frame can be written, here a filtered and sorted one and a grouped one. `sinkParquet` and `sinkNdJson` write the other two formats the same way.
- A sorted frame is written in its order, so each frame that has more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

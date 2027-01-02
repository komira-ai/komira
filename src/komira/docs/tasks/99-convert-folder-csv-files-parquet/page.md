# How do I convert a folder of CSV files to Parquet?

List the folder with `listdir` and, for each CSV file, `scan_csv(src).sink_parquet(dest)`: one Parquet file per CSV file, with the columns and types read from the CSV.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `listdir` and `makedirs` come from Mojo's `std.os`. `listdir` gives the names in no order, so the example sorts them.
- `sink_parquet` writes into a folder that exists (`mkdir=True` is refused), so the example makes `parquet/` first. It replaces a file that is there.
- Each new file is read back with `scan_parquet` to count its rows: `select(komira.len())` counts in the engine, and `table().value_i64(0, 0)` reads the count as a Mojo `Int`.
- `scan_parquet("parquet")` reads every file of the folder as one table, as the last table shows.
- `scan_csv` reads one file, so a folder of CSV files is read one file at a time; `concat` of the frames reads them as one table.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28, partial)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

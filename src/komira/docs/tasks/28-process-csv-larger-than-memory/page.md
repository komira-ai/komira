# How do I process a CSV that does not fit in memory?

Put the work in the frame, `scan_csv(path).filter(...).group_by(...).agg(...)`, so the engine reads the file and only the answer reaches the program; a big answer goes to a file with `sink_parquet`. Memory use on a file larger than memory was not measured here.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `scan_csv` reads nothing: it starts a plan. The engine reads the file when the frame is collected or sunk, and every run reads it again.
- `collect()` holds its whole answer in the program as a `Result`, so the filter and the aggregate belong in the frame: here 5000 rows become 3.
- `sink_parquet` (or `sink_csv`, `sink_ndjson`) writes the frame's rows to a file instead of returning them, and a later frame reads that file.
- This page shows part of the task: the Mojo package has no chunked read of a file (pandas' `read_csv(chunksize=n)`), and it reads a `Result` whole, not batch by batch as it is made; both wait for the engine to hand out batches as it makes them (komira-ai/komira#2369).
- The example writes a 5000-row file so that it runs in the check; the same code is what you would write for a larger file.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)

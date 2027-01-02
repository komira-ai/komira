# How do I write a table to Parquet?

End the frame with `sink_parquet("out.parquet")`: it runs the frame and writes its rows to one Parquet file.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `sink_parquet(path, compression="zstd")` writes the file with the frame's column names and types. `compression` is `"zstd"` (polars' default), `"snappy"`, `"gzip"`, `"lz4"` or `"uncompressed"`; another codec, `compression_level`, `mkdir=True` and `lazy=True` are refused by name before anything runs.
- The engine writes the file whole or not at all, and replaces a file that is there: the second write of `ana.parquet` leaves only Bo's order.
- The example reads the file back with `scan_parquet` to count its rows and show them.
- Each call writes one file. `partition_by=["year"]` writes a Hive-partitioned directory instead (rank 97).

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- How do I read a Parquet file? (rank 15, no Mojo page yet)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

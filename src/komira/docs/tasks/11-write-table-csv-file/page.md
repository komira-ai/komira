# How do I write a table to a CSV file?

End the frame with `sink_csv("out.csv")`: it runs the frame and writes its rows to the file.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `sink_csv` writes a header line, cells between commas and a NULL as an empty cell, so order 2's missing amount is an empty last cell. The engine writes the file whole or not at all, and replaces a file that is there.
- The rows are written in the frame's order, so a frame that sorts writes its rows sorted.
- `compression="gzip"` or `"zstd"` compresses the file. A keyword that would write another layout (`separator=";"`, `include_header=False`, ...) is refused by name before anything runs. A directory that is not there is refused too.
- `sink_parquet` and `sink_ndjson` write Parquet and JSON Lines the same way.

## Related

- How do I read a CSV file? (rank 1, no Mojo page yet)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)

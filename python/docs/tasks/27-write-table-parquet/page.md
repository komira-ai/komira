# How do I write a table to Parquet?

The pandas-shaped frame writes its rows to one Parquet file with `df.to_parquet(path)`, and the polars-shaped one with `lf.sink_parquet(path)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `df.to_parquet(path, compression="snappy")` runs the frame once and writes its rows to one Parquet file, in the frame's order when it is sorted, and returns `None`; `compression` is snappy (the default), gzip, zstd, lz4 or None. The file is written whole or not at all, and an existing one is replaced. The example reads the file back to count its rows.
- `lf.sink_parquet(path, compression="zstd")` runs the polars-shaped frame once and writes its rows to one Parquet file, and returns `None`; `compression` is zstd (polars' default), snappy, gzip, lz4 or uncompressed, and brotli, `compression_level`, `mkdir=True` and `lazy=True` are refused by name. `write_parquet` is polars' eager `DataFrame`'s, which `komira.pl` does not have: its `AttributeError` names `sink_parquet`.
- Each call writes one file. A directory of files partitioned by columns is [rank 97](../97-write-dataset-partitioned-column/page.md).

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11, works)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97, works)

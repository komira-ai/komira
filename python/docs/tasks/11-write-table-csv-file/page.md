# How do I write a table to a CSV file?

Call `df.to_csv(path)` on the pandas-shaped frame or `lf.sink_csv(path)` on the polars-shaped one, or run a frame and write its Arrow table with `pyarrow.csv.write_csv`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `df.to_csv(path)` on the pandas-shaped frame runs it once, writes a header row, `,` between cells, NULL as an empty cell and a string quoted only when it needs it, and returns `None`. A `.gz` or `.zst` name writes a compressed file (`compression="infer"`); `index` is accepted and changes nothing; `sep=","` and `header=True` are taken.
- `lf.sink_csv(path)` on the polars-shaped frame runs it once, writes the same bytes as `to_csv`, and returns `None`; `lf.sink_parquet(path)` and `lf.sink_ndjson(path)` write Parquet and newline-delimited JSON. `compression` is `"uncompressed"` (the default), `"gzip"` or `"zstd"`, whatever the file's name. `write_csv` is polars' eager `DataFrame`'s, which `komira.pl` does not have: its `AttributeError` names `sink_csv`.
- The frames' writers do not take the CSV options of another delimiter, no header line or a NULL text yet and refuse them by name with `UnsupportedOperation`: `to_csv(sep=";")` or `header=False`, and `sink_csv(separator=";")`, `include_header=False`, `quote_char` or `null_value`.
- pyarrow's `write_csv` quotes the header and every string cell, as the second file shows; `to_csv` and `sink_csv` quote a string only when it needs it.
- A directory of CSV files partitioned by columns is [rank 97](../97-write-dataset-partitioned-column/page.md); writing to `s3://`, `gs://` or `az://` is komira-ai/komira#2337.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97, works)

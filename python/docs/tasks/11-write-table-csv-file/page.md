# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)` through a `komira.Session` (with `DELIMITER`, `QUOTE`, `ESCAPE`, `NULL`, `HEADER false`, `DATEFORMAT` or `TIMESTAMPFORMAT` for another dialect), call `df.to_csv(path)` on the pandas-shaped frame or `lf.sink_csv(path)` on the polars-shaped one, or run a frame and write its Arrow table with `pyarrow.csv.write_csv`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `COPY ... TO` writes the bytes DuckDB's `COPY` writes for the same rows: by default a header row, `,` between cells, NULL as an empty cell, a string quoted only when it needs it; the second file is the same rows with `DELIMITER ';'`, no header line and NULL written `NA`. It answers one row, `Count`, the rows written. The write is all or nothing and replaces an existing file.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name. A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- `df.to_csv(path)` on the pandas-shaped frame runs it once, writes the bytes `COPY ... TO` writes for the same rows, and returns `None`. A `.gz` or `.zst` name writes a compressed file (`compression="infer"`); `index` is accepted and changes nothing; `sep=","` and `header=True` are taken.
- `lf.sink_csv(path)` on the polars-shaped frame runs it once, writes the same bytes, and returns `None`; `lf.sink_parquet(path)` and `lf.sink_ndjson(path)` write Parquet and newline-delimited JSON. `compression` is `"uncompressed"` (the default), `"gzip"` or `"zstd"`, whatever the file's name. `write_csv` is polars' eager `DataFrame`'s, which `komira.pl` does not have: its `AttributeError` names `sink_csv`.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`; `'\t'` is a tab), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false`, `DATEFORMAT` and `TIMESTAMPFORMAT` (strftime formats, as DuckDB writes them in UTC), with `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL` and `PARTITION_BY`, which writes each partition's file with them. The file holds the bytes DuckDB writes for the same options: a cell is quoted when it holds the delimiter, the quote or a line break, or equals the NULL text, so with `NULL 'NA'` the string `NA` is quoted and the empty string is not. A value DuckDB refuses (a delimiter over 4 bytes, a quote of two characters, a quote inside the delimiter or the NULL text) is refused with DuckDB's reason; a delimiter of 2 to 4 bytes, which DuckDB writes only the first byte of, `%n` in a format, a `TIMESTAMP_MS` column under `TIMESTAMPFORMAT`, an option given twice and any other option (`FORCE_QUOTE`) are refused by name. The value of a CSV option is written quoted (`NULL 'NA'`). The frames' writers do not take these options yet and refuse them by name with `UnsupportedOperation`: `to_csv(sep=";")` or `header=False`, and `sink_csv(separator=";")`, `include_header=False`, `quote_char` or `null_value`. `HEADER` written bare, without a value, is `HEADER true`, as in DuckDB.
- pyarrow's `write_csv` quotes the header and every string cell, as the third file shows; `COPY` quotes a string only when it needs it.
- `PARTITION_BY (<columns>)` writes a directory of CSV files partitioned by those columns ([rank 97](../97-write-dataset-partitioned-column/page.md)); writing to `s3://`, `gs://` or `az://` is komira-ai/komira#2337.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97, works)

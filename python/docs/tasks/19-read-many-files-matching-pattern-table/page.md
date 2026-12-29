# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `komira.read_parquet("sales/sales_*.parquet")` or `komira.pl.scan_parquet("sales/sales_*.parquet")`; a folder of `key=value` folders reads with the keys as columns. For CSV, match the files with `pathlib` and stack them with `komira.concat` or `komira.pl.concat`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A pattern's `*` and `?` match within a folder, `**` matches folders below it (`ds/**/*.parquet`), and `{jan,feb,mar}` lists the names it matches. A folder of Hive-style `key=value` directories, named by itself, reads as one frame with the keys as columns.
- `komira.read_parquet` and `komira.pl.scan_parquet` also take a `komira.files` source of a pattern, as the two frames after the brace pattern do: that source is bound on the session under a new name, and takes `hive_partitioning=None` only. The pandas-shaped `komira.read_csv` and the polars-shaped `scan_csv` and `scan_ndjson`, given a `komira.files` source, read its local path as a path, and refuse one of an object store (`BIND_SOURCE_UNSUPPORTED`).
- The matching files are read in sorted order of their paths, and a pattern that matches nothing raises `KomiraError` naming it (`PARQUET_GLOB_NO_MATCH`). `pl.scan_parquet` mirrors polars: `hive_partitioning=None` reads the keys of a folder and not of a pattern, `True` reads them for a pattern as well, `False` never. `komira.read_parquet` mirrors pandas reading a folder (keys as columns) and also takes a pattern, which pandas leaves to `pd.concat` over `glob`; it reads the keys whenever every file has the same ones. Key columns follow the files' columns, ordered by key name; `month=jan` is a string and `year=2026` an int64. The pandas-shaped `komira.read_csv` and the polars-shaped `scan_csv` and `scan_ndjson` still read one file: komira-ai/komira#2385.
- The frames of a `concat` must have the same columns in the same types, and may come from different readers, as the last frame of the example does: `concat` refuses a mismatch rather than fill it in. The rows of a `concat` have no promised order, so sort before printing.
- A list of paths, and a column holding the name of the file each row came from, are not available.
- For Parquet objects of an `s3://`, `gs://` or `az://` location see [rank 31](../31-read-parquet-csv-files-s3/page.md).
- `komira.concat` is newer than the PyPI release 0.1.1623.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18, works)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99, works)

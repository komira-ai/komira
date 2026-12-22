# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `komira.read_parquet("sales/sales_*.parquet")`, `komira.pl.scan_parquet("sales/sales_*.parquet")`, `add_sql_binding("sales", komira.files("sales/sales_*.parquet"))` or `read_parquet('...')` in SQL; a folder of `key=value` folders reads with the keys as columns. For CSV, match the files with `pathlib` and stack them with `UNION ALL`, `komira.concat` or `komira.pl.concat`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A Parquet pattern works in SQL and in `add_sql_binding` with `komira.files`: `*` matches within a folder and `**` matches folders below it (`ds/**/*.parquet`), and `FROM 'sales/*.parquet'` works too. A folder of Hive-style `key=value` directories registered by its name with `register_parquet` reads as one table with the keys as columns. A bare folder in `read_parquet(...)` in SQL is refused and names the glob to use.
- `komira.read_parquet` and `komira.pl.scan_parquet` take the same patterns and folders as `register_parquet`, and a `komira.files` source of a pattern (the two frame lines after the SQL ones): that source is bound on the session under a new name, and takes `hive_partitioning=None` only. The matching files are read in sorted order of their paths, and a pattern that matches nothing raises `BindError` naming it (`PARQUET_GLOB_NO_MATCH`). `pl.scan_parquet` mirrors polars: `hive_partitioning=None` reads the keys of a folder and not of a pattern, `True` reads them for a pattern as well, `False` never. `komira.read_parquet` mirrors pandas reading a folder (keys as columns) and also takes a pattern, which pandas leaves to `pd.concat` over `glob`; it reads the keys whenever every file has the same ones. Key columns follow the files' columns, ordered by key name, and are typed as `register_parquet` types them (`month=jan` is a string, `year=2026` a BIGINT). The pandas-shaped `komira.read_csv` and the polars-shaped `scan_csv` and `scan_ndjson` still read one file: komira-ai/komira#2385; given a `komira.files` source they read its local path as a path, and refuse one of an object store (`BIND_SOURCE_UNSUPPORTED`).
- The files must have the same columns in the same types: `UNION ALL` and `concat` refuse a mismatch rather than fill it in. The rows of a `concat` have no promised order, so sort before printing.
- A list of paths, and a column holding the name of the file each row came from (DuckDB's `filename=true`), are not available: the second is refused by name.
- A pattern over the Parquet objects of an `s3://`, `gs://` or `az://` location is bound with `Session.add_sql_binding` and `komira.files` ([rank 31](../31-read-parquet-csv-files-s3/page.md)); a pattern written in the SQL text is tracked by komira-ai/komira#2337.
- `komira.concat` is newer than the PyPI release 0.1.1623.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18, works)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99, works)

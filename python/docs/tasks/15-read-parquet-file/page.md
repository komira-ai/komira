# How do I read a Parquet file?

Bind the file to a SQL name with `Session.add_sql_binding` and `komira.files` (or name it in SQL with `read_parquet('file')`), or read it as a pandas-shaped frame with `komira.read_parquet`, or as a lazy polars-shaped frame with `komira.pl.scan_parquet`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The file's footer gives the column names and types when you bind or read it, so a missing or unreadable file fails there; the rows are read when a query or frame runs.
- A null in the file reads as NULL (`None` in Python).
- In SQL, `FROM read_parquet('file')` and `FROM 'file.parquet'` both work without binding; `parquet_scan(...)` is not supported.
- `komira.read_parquet` takes a path or a `komira.files` source, and `session`, only: there is no `columns=` argument, so select columns on the frame afterwards (`df[["id", "name"]]`) as the example does.
- `komira.pl.scan_parquet` is lazy; there is no eager `komira.pl.read_parquet`, so call `.collect()`.
- A `komira.files` source goes to `komira.read_parquet` and `komira.pl.scan_parquet` as well (the last two legs of the example): the file is bound on the session under a name of its own (`#frame-source-1`, `#frame-source-2`, ...), and the frame's plan holds that name, the file's path and its schema. `komira.files` takes an object-store location the same way: Parquet objects of `s3://`, Google Cloud Storage and Azure Blob are read through it (rank 31 and rank 93); `https://` is komira-ai/komira#2345, and a URL written in the SQL is komira-ai/komira#2337. A string URL given to a reader is still refused.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)

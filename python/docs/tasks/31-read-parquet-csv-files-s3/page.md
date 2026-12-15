# How do I read Parquet or CSV files from S3?

Bind a SQL name to the objects with `Session.add_sql_binding(name, komira.files("s3://bucket/key-or-glob", credential=komira.AwsKeys(...), region=...))` and query the name with `Session.sql`; Parquet is read, CSV on S3 is not yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.files` takes one object (`s3://sales/2026/east.parquet`) or a glob of objects (`*`, `?`, `[...]`, one `**`; not `{a,b}`), which is listed when the source is bound. `s3a://` is the same scheme. The footers are read when the source is bound, so a missing object or a refused credential raises at `add_sql_binding`, not at the query.
- The credential is a value with a name you choose: `komira.AwsKeys(name, key_id=..., secret=..., session_token=None)`. Binding seals its value on the session under that name, and the engine is given only the name, so no secret is in a log record, an error message or a `repr` (`print(keys)` shows `<set>`). Binding another source with a credential of the same name replaces the value for every table bound under it. Read the values from where you keep secrets, never from the program text.
- `region=` is required for `s3://`: a source without one is refused with `STORAGE_REGION_UNKNOWN`. `endpoint=` reaches a store that is not AWS's own (an emulator, as here, or another S3-compatible store; `http://` is plaintext), and is addressed by path; `url_style="vhost"` or `"path"` chooses, as DuckDB's `URL_STYLE` does.
- The program runs a stand-in for S3 on this machine so that it needs no account; against real S3, leave the stand-in and `endpoint=` out.
- Azure Blob and Google Cloud Storage are read the same way, with `komira.AzureKey` or `komira.AzureSas`, and with `komira.GcpToken`: [How do I read files from Google Cloud Storage or Azure Blob?](../93-read-files-google-cloud-storage-azure/page.md) (rank 93, partial).
- Not read yet, each refused by name: CSV and JSON objects when the source is bound (`BIND_SOURCE_UNSUPPORTED`; `probe_csv_object.py` beside this page tries one and must fail with the line in `probe_csv_object.error.txt`), `https://` locations (`STORAGE_URL_REFUSED`, as the last line of expected_output.txt shows), the process's own AWS identity (`komira.AMBIENT`, the default credential: `CREDENTIALS_NOT_FOUND`), unsigned reads (`komira.ANONYMOUS`) and `komira.AwsProfile` on `s3://`. A URL written in the SQL text (`FROM 's3://...'`, `read_parquet('s3://...')`) and a URL given to `komira.read_parquet`, `read_csv`, `read_json` or `Session.register_parquet` are refused with `STORAGE_URL_REFUSED`; for Parquet the message names the spelling above, `add_sql_binding` with `komira.files`. `probe_read_parquet_url.py` tries the reader and must fail with the line in `probe_read_parquet_url.error.txt`; `probe_sql_url.py` tries the URL in the SQL text under a bound scope (`komira.files("s3://sales/")`), which is refused as a scope (`BIND_SCOPE_NOT_A_TABLE`) in `probe_sql_url.error.txt`. komira-ai/komira#2337 tracks them.
- `Session.add_sql_binding`, `komira.files` and the credential classes are newer than the PyPI release 0.1.1623.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)

# How do I read Parquet or CSV files from S3?

Read the objects with `komira.read_parquet(komira.files("s3://bucket/key-or-glob", credential=komira.AwsKeys(...), region=...))`, or `komira.pl.scan_parquet` of the same source; Parquet is read, CSV on S3 is not yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `komira.files` takes one object (`s3://sales/2026/east.parquet`) or a glob of objects (`*`, `?`, `[...]`, one `**`; not `{a,b}`), which is listed when the frame is read. `s3a://` is the same scheme. The footers are read when the frame is read, so a missing object or a refused credential raises at the reader, not when the frame runs.
- The credential is a value with a name you choose: `komira.AwsKeys(name, key_id=..., secret=..., session_token=None)`. Binding seals its value on the session under that name, and the engine is given only the name, so no secret is in a log record, an error message or a `repr` (`print(keys)` shows `<set>`). Binding another source with a credential of the same name replaces the value for every table bound under it. Read the values from where you keep secrets, never from the program text.
- `region=` is required for `s3://`: a source without one is refused with `STORAGE_REGION_UNKNOWN`. `endpoint=` reaches a store that is not AWS's own (an emulator, as here, or another S3-compatible store; `http://` is plaintext), and is addressed by path; `url_style="vhost"` or `"path"` chooses, as DuckDB's `URL_STYLE` does.
- Each read of `komira.read_parquet` or `komira.pl.scan_parquet` binds the source on the session under a new name, `#frame-source-<n>`, sealing its credential first; the frame's plan holds that name, the object keys and the schema, and no key, credential name, endpoint or bucket, and the objects are read through the session's store when the frame runs. A source the library refuses raises at the reader. `komira.read_csv`, `read_json`, `komira.pl.scan_csv` and `scan_ndjson` refuse an object-store source before any call, with `UnsupportedOperation` (`BIND_SOURCE_UNSUPPORTED`), as the next to last line of expected_output.txt shows: the engine has no object-store reader of CSV or JSON objects yet (`probe_csv_object.py` tries one). An `https://` source given to them is `STORAGE_URL_REFUSED`.
- The program runs a stand-in for S3 on this machine so that it needs no account; against real S3, leave the stand-in and `endpoint=` out.
- Azure Blob and Google Cloud Storage are read the same way, with `komira.AzureKey` or `komira.AzureSas`, and with `komira.GcpToken`: [How do I read files from Google Cloud Storage or Azure Blob?](../93-read-files-google-cloud-storage-azure/page.md) (rank 93, partial).
- Not read yet, each refused by name: CSV and JSON objects given to a frame reader (`BIND_SOURCE_UNSUPPORTED`; `probe_csv_object.py` beside this page tries one and must fail with the line in `probe_csv_object.error.txt`), `https://` locations (`STORAGE_URL_REFUSED`, as the last line of expected_output.txt shows), the process's own AWS identity (`komira.AMBIENT`, the default credential: `CREDENTIALS_NOT_FOUND`), unsigned reads (`komira.ANONYMOUS`) and `komira.AwsProfile` on `s3://`. A bare URL given to `komira.read_parquet`, `read_csv` or `read_json` is refused with `STORAGE_URL_REFUSED`; for Parquet the message names the spelling above, a `komira.files` source of the URL. `probe_read_parquet_url.py` tries the reader and must fail with the line in `probe_read_parquet_url.error.txt`. komira-ai/komira#2337 tracks them.
- `komira.files` and the credential classes are newer than the PyPI release 0.1.1623.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)

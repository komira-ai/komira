# How do I read Parquet or CSV files from S3?

Scan the objects with `scan_parquet(files("s3://bucket/key-or-glob", credential=aws_keys(...), region=...))` and collect the frame; Parquet is read, CSV in S3 is not yet.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library.
- `files` takes one object (`s3://sales/2026/east.parquet`) or a glob of objects (`*`, `?`, `[...]`, one `**`; not `{a,b}`), which is listed when the frame is collected. `s3a://` is the same scheme. `scan_parquet` reads nothing; `collect()` reads the footers, then runs the plan, so a missing object or a refused credential raises at `collect()`.
- The credential is a value with a name you choose: `aws_keys(name, key_id=..., secret=..., session_token=...)`. Collecting seals its value on the frame's own session under that name, and the engine is given only the name, so no secret is in an error message or in what `print(keys)` writes (`<set>`). Read the values from where you keep secrets, never from the program text.
- `region` is required for `s3://`: a source without one is refused with `STORAGE_REGION_UNKNOWN`. `endpoint` reaches a store that is not AWS's own (an emulator, as here, or another S3-compatible store; `http://` is plaintext); `url_style="path"` addresses it by path and `"vhost"` by host, as DuckDB's `URL_STYLE` does.
- Mojo has no HTTP server of its own, so the program cannot start a stand-in for S3 itself, as the Python and TypeScript pages do. komira's check starts one beside it: it serves the folder `sales/` of the folder the program runs in as the bucket `sales`, checks every request's signature against the one key the program holds, and is given to the program as its first argument. Against real S3, leave out `endpoint` and `url_style`.
- Not read yet, each refused by name: CSV and JSON objects (`scan_csv` and `scan_ndjson` of an object-store source, `BIND_SOURCE_UNSUPPORTED`, before any request; `probe_csv_object.mojo` beside this page tries one and must fail with the line in `probe_csv_object.error.txt`), `https://` locations (`STORAGE_URL_REFUSED`, as the last line shows), the process's own AWS identity (`ambient()`, the default credential: `CREDENTIALS_NOT_FOUND`), unsigned reads (`anonymous()`) and `aws_profile` on `s3://`. komira-ai/komira#2337 tracks them.
- Azure Blob and Google Cloud Storage are read the same way, with `azure_key` or `azure_sas`, and with `gcp_token`: [How do I read files from Google Cloud Storage or Azure Blob?](../93-read-files-google-cloud-storage-azure/page.md) (rank 93).

## Related

- How do I read a Parquet file? (rank 15, no Mojo page yet)
- How do I read many files matching a pattern into one table? (rank 19, no Mojo page yet)

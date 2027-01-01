# How do I read files from Google Cloud Storage or Azure Blob?

For Azure Blob, scan the blobs with `scan_parquet(files("az://container/blob-or-glob", credential=azure_key(...), endpoint=...))` (or `azure_sas`) and collect the frame. For Google Cloud Storage, read `files("gs://bucket/object-or-glob", credential=gcp_token(name, token=...))` the same way.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library.
- `az://container/blob` names the container and the blob; `abfs://` and `abfss://` locations are read too. The account is the credential's: `azure_key(name, account=..., key=...)` with the account's Shared Key, or `azure_sas(name, account=..., sas=...)` with a shared access signature. The blob may be a glob (`*`, `?`, `[...]`, one `**`; not `{a,b}`), listed when the frame is collected, and every footer is read then, so a missing blob or a refused credential raises at `collect()`.
- The credential's name is yours to choose. Collecting seals its value on the frame's own session under that name and gives the engine the name only, so no secret is in an error message or in what `print(key)` writes (`<set>`). Read the values from where you keep secrets, never from the program text.
- `endpoint` reaches a service that is not Azure's own, addressed by path as here; `http://` is plaintext. An `az://` source takes no `region`.
- Mojo has no HTTP server of its own, so the program cannot start a stand-in for Azure Blob itself, as the Python and TypeScript pages do. komira's check starts one beside it: it serves the folder `reports/` of the folder the program runs in as the container `reports` of the account of the Azurite emulator, whose account name and key are public, checks every request's Shared Key signature, and is given to the program as its second argument (the first is a stand-in for S3, which this program does not read). Against Azure, leave out `endpoint`.
- `gs://bucket/object` (`gcs://` too) names the bucket and the object, which may be a glob. `gcp_token(name, token=...)` holds an OAuth access token, which is sent over gRPC on TLS to `storage.googleapis.com`, or to the `https://host[:port]` given as `endpoint`; there is no plaintext route, so an `http://` endpoint is refused by name. An unsigned read (`anonymous()`, the last line of the output) is refused by name (`BIND_SOURCE_UNSUPPORTED`). The program reads Azure only: there is no stand-in for Cloud Storage's gRPC service on TLS, so this page is partial.
- Not read yet, each refused by name: CSV and JSON blobs (`scan_csv` and `scan_ndjson` of an object-store source, `BIND_SOURCE_UNSUPPORTED`). The probe of [the S3 page](../31-read-parquet-csv-files-s3/page.md) tries one. komira-ai/komira#2337 tracks them.

## Related

- [How do I read Parquet or CSV files from S3?](../31-read-parquet-csv-files-s3/page.md) (rank 31)
- How do I read a Parquet file? (rank 15, no Mojo page yet)
- How do I read many files matching a pattern into one table? (rank 19, no Mojo page yet)

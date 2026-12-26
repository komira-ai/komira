# How do I read files from Google Cloud Storage or Azure Blob?

For Azure Blob, bind a SQL name to the blobs with `Session.add_sql_binding(name, komira.files("az://container/blob-or-glob", credential=komira.AzureSas(...)))` (or `komira.AzureKey`) and query the name with `Session.sql`. For Google Cloud Storage, bind `komira.files("gs://bucket/object-or-glob", credential=komira.GcpToken(name, token=...))` the same way.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `az://container/blob` names the container and the blob; `abfs://` and `abfss://` locations are read too. The account is the credential's: `komira.AzureSas(name, account=..., sas=...)` with a shared access signature, or `komira.AzureKey(name, account=..., key=...)` with the account's Shared Key. The blob may be a glob (`*`, `?`, `[...]`, one `**`; not `{a,b}`), listed when the source is bound, and every footer is read then, so a missing blob or a refused credential raises at `add_sql_binding`.
- The credential's name is yours to choose. Binding seals its value on the session under that name and gives the engine the name only, so no secret is in a log record, an error message or a `repr` (`print(sas)` shows `<set>`). Read the values from where you keep secrets, never from the program text.
- `endpoint=` reaches a service that is not Azure's own, addressed by path as here; `http://` is plaintext. An `az://` source takes no `region=`.
- `komira.read_parquet` and `komira.pl.scan_parquet` take the same source (the frame lines of the example): each read binds it on the session under a new name, `#frame-source-<n>`, after sealing its credential, and the frame's plan holds that name and no secret or endpoint.
- `example.py` runs a stand-in for Azure Blob on this machine so that it needs no account; against Azure, leave the stand-in and `endpoint=` out.
- `gs://bucket/object` (`gcs://` too) names the bucket and the object, which may be a glob. `komira.GcpToken(name, token=...)` holds an OAuth access token, which is sent over gRPC on TLS to `storage.googleapis.com`, or to the `https://host[:port]` given as `endpoint=`; there is no plaintext route, so an `http://` endpoint is refused by name. A `gs://` source takes no `region=` or `url_style=`. An unsigned read (`komira.ANONYMOUS`, the last line of the output) and `komira.GcpServiceAccount` are refused by name (`BIND_SOURCE_UNSUPPORTED`). The program reads Azure only: this page has no stand-in for Cloud Storage's gRPC service.
- Not read yet, each refused by name: CSV and JSON blobs when the source is bound (`BIND_SOURCE_UNSUPPORTED`), a URL written in the SQL text (`FROM 'az://...'`) and a URL given to the DataFrame readers or `Session.register_parquet` (`STORAGE_URL_REFUSED`, with a message that points at `add_sql_binding`). The probes of [the S3 page](../31-read-parquet-csv-files-s3/page.md) try these forms. komira-ai/komira#2337 tracks them.
- `Session.add_sql_binding`, `komira.files` and the credential classes are newer than the PyPI release 0.1.1623.

## Related

- [How do I read Parquet or CSV files from S3?](../31-read-parquet-csv-files-s3/page.md) (rank 31, partial)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)

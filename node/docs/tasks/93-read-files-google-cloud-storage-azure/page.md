# How do I read files from Google Cloud Storage or Azure Blob?

Scan the blobs with `scanParquet(files("az://container/blob-or-glob", { credential: new AzureSas(...) }))` (or `AzureKey`), and collect the frame; for Google Cloud Storage, give `files("gs://bucket/object-or-glob", { credential: new GcpToken(...) })` the same way.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `az://container/blob` names the container and the blob; `abfs://` and `abfss://` locations are read too. The account is the credential's: `new AzureSas(name, { account, sas })` with a shared access signature, or `new AzureKey(name, { account, key })` with the account's Shared Key. The blob may be a glob (`*`, `?`, `[...]`, one `**`; not `{a,b}`), listed when the frame is collected, so a missing blob or a refused credential rejects `collect()`.
- The credential's name is yours to choose. Collecting seals its value on the session under that name and gives the engine the name only, so no secret is in an error message or in `String(sas)` (the first line of the output shows `sas: <set>`). Read the values from where you keep secrets, never from the program text.
- `endpoint` reaches a service that is not Azure's own, addressed by path as here; `http://` is plaintext. The program runs a stand-in for Azure Blob in the same process so that it needs no account; against Azure, leave the stand-in and `endpoint` out.
- `gs://bucket/object` (`gcs://` too) names the bucket and the object, which may be a glob. `GcpToken` holds an OAuth access token, which is sent over gRPC on TLS to Cloud Storage; there is no plaintext route. An unsigned read (`ANONYMOUS`, the last line of the output) and `GcpServiceAccount` are refused by name.
- The page is partial: the program reads Azure only, and shows no `gs://` read because there is no stand-in for Cloud Storage's gRPC over TLS. komira-ai/komira#2337 tracks the rest.
- `toArrow()` gives an `apache-arrow` `Table`; `String` writes each total as its digits.

## Related

- [How do I read Parquet or CSV files from S3?](../31-read-parquet-csv-files-s3/page.md) (rank 31)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)

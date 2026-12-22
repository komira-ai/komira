# How do I read Parquet or CSV files from S3?

Bind a SQL name to the objects with `s.addSqlBinding(name, files("s3://bucket/key-or-glob", { credential: new AwsKeys(...), region }))` and query the name with `s.sql`; Parquet is read, CSV on S3 is not yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `files` takes one object (`s3://sales/2026/east.parquet`) or a glob of objects (`*`, `?`, `[...]`, one `**`; not `{a,b}`), which is listed when the source is bound. `s3a://` is the same scheme. The footers are read when the source is bound, so a missing object or a refused credential rejects at `addSqlBinding`, not at the query.
- The credential is a value with a name you choose: `new AwsKeys(name, { keyId, secret, sessionToken? })`. Binding seals its value on the session under that name, and the engine is given only the name, so no secret is in an error message, in `String(keys)` or in what `console.log` shows (`<set>`), and `JSON.stringify(keys)` is `{}`. Binding another source with a credential of the same name replaces the value for every table bound under it. Read the values from where you keep secrets, never from the program text.
- `region` is required for `s3://`: a source without one is refused with `STORAGE_REGION_UNKNOWN`. `endpoint` reaches a store that is not AWS's own (an emulator, as here, or another S3-compatible store; `http://` is plaintext), and is addressed by path; `urlStyle: "vhost"` or `"path"` chooses, as DuckDB's `URL_STYLE` does.
- The program runs a stand-in for S3 in the same process, so that it needs no account: the engine reads it from a thread of its own while the stand-in answers on Node's event loop. Against real S3, leave the stand-in and `endpoint` out.
- Azure Blob and Google Cloud Storage are read the same way, with `AzureKey` or `AzureSas`, and with `GcpToken`.
- Not read yet, each refused by name when the source is bound: CSV and JSON objects, `https://` locations (`STORAGE_URL_REFUSED`, as the last line shows), the process's own AWS identity (`AMBIENT`, the default credential: `CREDENTIALS_NOT_FOUND`), unsigned reads (`ANONYMOUS`) and `AwsProfile` on `s3://`. A URL written in the SQL text (`FROM 's3://...'`) does not read object stores yet. komira-ai/komira#2337 tracks them.
- `toArrow()` gives an `apache-arrow` `Table`; `String` writes each total as its digits.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)

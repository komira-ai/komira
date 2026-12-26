- **Frame readers take a `komira.files` source.** `komira.read_parquet(source)` and
  `komira.pl.scan_parquet(source)` read the Parquet files of a `komira.files` source, local or of an
  `s3://`, `az://` or `gs://` location. The reader seals the source's credential on the session, binds the
  source under a new name `#frame-source-<n>` and scans that name, so the frame's plan holds the name, the
  object keys and the schema and no credential, endpoint or bucket. `komira.read_csv`, `read_json`,
  `komira.pl.scan_csv` and `scan_ndjson` read a source of a local path as that path, and refuse an
  object-store source with `UnsupportedOperation` (`BIND_SOURCE_UNSUPPORTED`). They need libkomira
  ABI 1.15.

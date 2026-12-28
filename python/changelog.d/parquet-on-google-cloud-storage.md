- **Parquet on Google Cloud Storage.** `Session.add_sql_binding(name, komira.files("gs://bucket/object-or-glob",
  credential=komira.GcpToken(name, token=...)))` binds Parquet objects of Cloud Storage (`gcs://` too), and
  `sql` reads them, as it reads `s3://` and Azure Blob. The token is an OAuth access token, sent over gRPC on
  TLS to `storage.googleapis.com`, or to an `https://host[:port]` given as `endpoint=`. A `gs://` source takes
  no `region` or `url_style`, and an `http://` endpoint, `ANONYMOUS` and `GcpServiceAccount` are refused by
  name when the source is bound. Needs the library of this release, which adds no ABI call for it.

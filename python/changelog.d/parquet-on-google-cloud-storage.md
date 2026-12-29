- **Parquet on Google Cloud Storage.** `komira.read_parquet(komira.files("gs://bucket/object-or-glob",
  credential=komira.GcpToken(name, token=...)))` reads Parquet objects of Cloud Storage (`gcs://` too), as it
  reads `s3://` and Azure Blob, and so does `komira.pl.scan_parquet`. The token is an OAuth access token, sent
  over gRPC on TLS to `storage.googleapis.com`, or to an `https://host[:port]` given as `endpoint=`. A `gs://`
  source takes no `region` or `url_style`, and an `http://` endpoint, `ANONYMOUS` and `GcpServiceAccount` are
  refused by name when the source is read. Needs the library of this release, which adds no ABI call for it.

- **URLs and text objects on an object store are refused by name.** A URL given to `read_parquet`,
  `read_csv`, `read_json` or `komira.pl.scan_*`, and a `.csv` or `.json` object in `komira.files(...)`,
  now raise at once with `UnsupportedOperation` (`STORAGE_URL_REFUSED` or `BIND_SOURCE_UNSUPPORTED`) and a
  message that says what reads the location: for Parquet objects, `read_parquet` of a `komira.files`
  source; before, the URL was taken as a local path and failed as a missing file, and a CSV object failed
  in the Parquet footer reader.
- **`komira.pl.read_avro` and `read_ipc` name no missing function.** They said to use
  `komira.pl.scan_avro` and `scan_ipc`, which did not exist; `read_avro` now says komira does not read
  Avro files, and `read_ipc` that `komira.pl` frames are lazy and to use `komira.pl.scan_ipc(...)`.

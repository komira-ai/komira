# Readers

`komira.read_parquet(path)`, `komira.read_csv(path, *, sep=",",
header="infer")` (`header=None` for a file with no header line, whose
columns are named `column0`, `column1`, ... as DuckDB names them; pandas
would name them `0`, `1`, ...) and
`komira.read_json(path, *, orient=None, lines=False)`: with `lines=False`
(the default, as in pandas) a file that is one JSON array of records,
`[{...}, {...}]`; with `lines=True` a file of one object per line. The file
of the other kind is refused by name, and only the records orientation is
read (`orient` is None or `"records"`). A record's nested object reads as a
struct column (one level; a nested array, or an object inside the object, is
refused by name); a struct column is selected, sorted by another column and
read with `to_arrow()` as dicts, and `df["s"].struct.field("name")` takes one
of its fields out as a column ([Series](series.md)). Each reads the file's schema now, so a missing file raises at the
reader; paths are taken as `register_parquet` takes them. A URL (`s3://...`,
`https://...`) is not a path: each reader, and `komira.pl.scan_*`, raises
`UnsupportedOperation` (`STORAGE_URL_REFUSED`). For Parquet on `s3://`, `gs://`
or `az://` the message says to bind the objects with `komira.files` and
`Session.add_sql_binding` and query the name; CSV and JSON objects are not read
from an object store yet. `read_parquet`
also takes a glob (`"sales/*.parquet"`, `"ds/**/*.parquet"`), whose matching
files read as one frame in sorted order of their paths, or a folder, whose
`.parquet` files below it do; the `key=value` folders of their paths (any
folder of the path, as `register_parquet` reads them) are columns after the
files' own when every file has the same keys. A glob that
matches nothing raises `BindError` naming it (`PARQUET_GLOB_NO_MATCH`). Each takes
`session=`, the session the frame runs on; without it, the process's
default session, made by the first reader called without one. No table name
is registered. pandas' chunked reading, `read_csv(path, chunksize=n)` or
`iterator=True`, raises `UnsupportedOperation` by name: chunked reading waits
for the engine to hand out batches as it makes them.

Back to [the DataFrame overview](overview.md).

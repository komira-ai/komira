# Readers

`komira.read_parquet(path)`, `komira.read_csv(path, *, sep=",",
header="infer", skiprows=None)` (`header=None` for a file with no header
line, whose columns are named `column0`, `column1`, ... as DuckDB names them;
pandas would name them `0`, `1`, ...) and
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
`Session.add_sql_binding` and query the name; CSV, Arrow IPC and JSON objects
are not read from an object store yet.

`read_csv`'s `skiprows` (newer than 0.1.1623) is the number of lines to skip at
the start of the file, before the header (with `header=None`, before the first
record), and None is 0; a list of row numbers or a function, which pandas reads
as rows to drop, raises `UnsupportedOperation`.

A `komira.files` source takes the place of the path. `read_parquet` and
`komira.pl.scan_parquet` read a source of a local path or of an `s3://`,
`gs://` or `az://` location (the credential is the source's): the reader seals
the credential on the session as the session's value of its name, binds the
source under a new name, `#frame-source-<n>` (n counts the sources the session
bound for frames, from 1), and the frame scans what that name is bound to. For
an object store the plan carries the name, the object keys and the schema, and
no credential, endpoint or bucket (for a local path, the files' paths); the
objects are read through the session's store with the sealed value when
the frame runs, so the last value sealed under a credential's name is the one
every frame and SQL table bound with it reads with. Each read takes a name of
its own, so two reads of one location concat into one frame. `scan_parquet` of
a source takes `hive_partitioning=None` only. The library reads the schema,
and lists a glob, when the reader is called, and a refusal is the library's
named error, as `add_sql_binding`'s (`CredentialsError`, `StorageError`,
`UnsupportedOperation` for an `https://` location, `BindError`). `read_csv`,
`read_json`, `komira.pl.scan_csv` and `scan_ndjson` read a source of a local
path as that path, and refuse one of an object store with `UnsupportedOperation`
(code `BIND_SOURCE_UNSUPPORTED`) before any call of the library: the engine
does not read CSV or JSON objects from an object store yet; one of any other
URL, `https://` among them, with `UnsupportedOperation` (code
`STORAGE_URL_REFUSED`): no https source is built yet. A frame source
needs libkomira ABI 1.15; an older library raises `KomiraError` naming
`komira_bound_source`, before anything is sealed. `read_parquet`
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

`komira.read_feather(path, columns=None)` (newer than 0.1.1623) reads one local Arrow IPC file
(Feather v2: the File format, which starts and ends with `ARROW1`; the
uncompressed, lz4 and zstd bodies pyarrow writes). The columns and their types,
a timestamp's unit and timezone included, come from the file's footer when the
reader is called. `columns=` keeps those columns, in that order, as pandas'
`read_feather` does; a name the file lacks raises `KeyError`. It is refused, at
the reader and with the engine's message naming the file, for a file that is not
an Arrow IPC file (an Arrow IPC stream, which has no footer, a Parquet file, a
truncated file), for a column of a type komira does not read (decimal, list,
struct, map, union, fixed-size, `large_binary`, view types such as `utf8_view`,
null, float16, duration, interval) and for a dictionary column whose values are not strings or
whose indices are 8 or 16 bits wide (a pandas `category` written by
`DataFrame.to_feather` has 8-bit indices when it has few categories; write it
from a dictionary with 32-bit indices); a dictionary of strings reads as the
strings it stands for, and a `large_string` column reads as a string column (a
record batch of more than 2 GiB of its text is refused when the frame runs). polars' `write_ipc` writes strings as `utf8_view` unless
given `compat_level=polars.CompatLevel.oldest()`. The file is read again when the
frame runs, and a column found with another type than at the reader is refused by
name. It needs libkomira ABI 1.13.

`komira.read_orc(path, columns=None)` (newer than 0.1.1623) reads one local ORC file, of any
codec the ORC format has. Its columns and their types come from the file's footer when the reader
is called, through the binding SQL's `read_orc('path')` scans. `columns=` keeps those columns in the
file's order, not the list's, as pandas' `read_orc` does; a name the file lacks raises `KeyError`.
pandas' `dtype_backend` and `filesystem` raise `UnsupportedOperation`. A column is read if it is a
boolean, an integer of 8 to 64 bits, a float32 or float64, a string or a date; a file with another
column (a timestamp, decimal, binary, list, map or struct), a Hive ACID file and a glob raise
`UnsupportedOperation`, and a missing file and a file that is not ORC raise `BindError`, each with the
engine's message naming the file. An ORC object on a store is not read yet (`STORAGE_URL_REFUSED`).
The file is read again when the frame runs. It needs libkomira ABI 1.16.

Back to [the DataFrame overview](overview.md).

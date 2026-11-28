# Readers

`komira.read_parquet(path)`, `komira.read_csv(path, *, sep=",",
header="infer")` (`header=None` for a file with no header line) and
`komira.read_json(path, *, orient=None, lines=False)`: with `lines=False`
(the default, as in pandas) a file that is one JSON array of records,
`[{...}, {...}]`; with `lines=True` a file of one object per line. The file
of the other kind is refused by name, and only the records orientation is
read (`orient` is None or `"records"`). A record's nested object reads as a
struct column (one level; a nested array, or an object inside the object, is
refused by name); a struct column is selected, sorted by another column and
read with `to_arrow()` as dicts, and its fields are read in SQL with `s.field`
or `unnest(s)`. Each reads the file's schema now, so a missing file raises at the
reader; paths are taken as `register_parquet` takes them. Each takes
`session=`, the session the frame runs on; without it, the process's
default session, made by the first reader called without one. No table name
is registered.

Back to [the DataFrame overview](overview.md).

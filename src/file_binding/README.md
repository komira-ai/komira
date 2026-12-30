# file_binding

What binding a local file needs, with no SQL front end behind it. SQL's
`read_csv`, `read_json`, `read_orc` and `read_parquet` (the `sql` package) and
libkomira's CSV, JSON, ORC and Parquet calls (the `so` package) both bind
files through these modules, so the two read a file alike and refuse it with
the same text. `closure_excludes` refuses `sql` anywhere in this package's
closure, so the library's calls bind a file without the SQL front end.

| module | does |
|---|---|
| `read_options` | `FileReadOptions`, the options a file is read with (`all_varchar`, `has_header`, `delimiter`, `skip`, `hive_partitioning`, `allow_moved_paths`, `snapshot_from_id`, `json_format`), and the `HIVE_PARTITIONING_*` and `JSON_FORMAT_*` modes. SQL names the struct `TvfOptions` |
| `matched_files` | `matched_files`: the files a CSV or JSON name reads, the name itself or every file a glob pattern matches, sorted; `merge_csv_schema` and `merge_json_schema`, the one schema several files share |
| `file_sources` | the schemas and lazy sources of CSV, JSON and ORC files: `csv_file_schema`, `csv_files_schema` and `csv_file_sources`; `json_file_bind`, `json_file_schema`, `json_files_bind`, `json_files_schema` and `json_file_sources`; `orc_file_schema` and `orc_file_source` |
| `url_path` | `url_scheme` and `refuse_url_path`: a URL given where a local file path is read is refused with `STORAGE_URL_REFUSED` |
| `parquet_footer_reader` | `ParquetFooterReader`, the Parquet footer reads a binding asks of its caller (`parquet_footers.ParquetFooters` is the engine's), and `path_has_glob` |

## Files and patterns

A CSV or JSON name with no pattern character is that one file, not looked up,
so a missing file keeps the reader's own refusal. A pattern (`*`, `?`,
`[...]`, `{a,b}`, one `**`) is every regular file it matches, sorted
byte-wise; one that matches nothing is refused with the code the caller names.
Each file is inferred over a bounded prefix and the schemas merge in file
order, and there is one source per file, each at the merged schema and
pinned to its file's modification time:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from file_binding.file_sources import csv_file_sources, csv_files_schema
from file_binding.matched_files import CSV_GLOB_NO_MATCH, matched_files
from file_binding.read_options import FileReadOptions

var dir = mkdtemp(prefix="komira_file_binding_readme_")
with open(dir + "/b.csv", "w") as f:
    f.write("id,amt\n2,2.5\n")
with open(dir + "/a.csv", "w") as f:
    f.write("id,amt\n1,7\n")

var files = matched_files(dir + "/*.csv", CSV_GLOB_NO_MATCH)
assert_equal(len(files), 2)
assert_equal(files[0], dir + "/a.csv")  # sorted byte-wise

var opts = FileReadOptions()
var schema = csv_files_schema(files, opts)
assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
assert_true(schema.field_arrow_type(1) == ArrowType.FLOAT64)  # BIGINT and DOUBLE make DOUBLE
assert_equal(len(csv_file_sources(files, schema, opts)), 2)

var none = String()
try:
    _ = matched_files(dir + "/*.json", CSV_GLOB_NO_MATCH)
except e:
    none = String(e)
assert_equal(none, "CSV_GLOB_NO_MATCH: no file matches '" + dir + "/*.json'")
```

## URLs

A string that starts with `<letter>[letters, digits, + . -]*://` is a URL; a
door that reads a local file by path refuses one by name instead of reading
it as a path. The message says what reads the URL, if anything does:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from file_binding.url_path import refuse_url_path, url_scheme

assert_equal(url_scheme("S3://lake/a.csv"), "s3")
assert_equal(url_scheme("data/a://b"), "")  # `://` after a slash: a path

var csv = String()
try:
    refuse_url_path("s3://lake/a.csv", "CSV")
except e:
    csv = String(e)
assert_equal(
    csv,
    "STORAGE_URL_REFUSED: 's3://lake/a.csv' is a URL, and a local file path is"
    " read here; CSV objects are not read from an object store yet",
)
refuse_url_path("data/a.csv", "CSV")  # a local path is not refused
```

## Options

`FileReadOptions()` is what a call with no option written reads with:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from file_binding.read_options import (
    FileReadOptions,
    HIVE_PARTITIONING_AUTO,
    JSON_FORMAT_AUTO,
)

var opts = FileReadOptions()
assert_false(opts.all_varchar)
assert_true(opts.has_header)
assert_equal(opts.delimiter, UInt8(ord(",")))
assert_equal(opts.skip, 0)
assert_equal(opts.hive_partitioning, HIVE_PARTITIONING_AUTO)
assert_equal(opts.json_format, JSON_FORMAT_AUTO)
```

## Tests

The tests run when the package is built; each file's header says what each
of its tests holds.

- `test_matched_files`: plain names, `*`, `?`, `**` and braces, the no-match
  refusal, and every arm of the CSV and JSON schema merges (STRUCT fields
  included) with their refusals word for word.
- `test_file_sources`: CSV inference under each dialect option, compressed
  files, JSON Lines and JSON array files under each `format`, the zero-column
  and format refusals, the bounded JSON prefix, the first character a
  refusal names, the merged schema of several files, and the sources each
  file gets (path, schema, dialect, array shape, modification time).
- `test_orc_file`: the nine column types an ORC file binds at, every refusal
  (a glob, an unreadable file, a Hive ACID file, no column, a name twice, a
  column type the scan does not deliver), and the ORC source of a file.
- `test_url_path`: URL schemes and the three refusal texts, by exact equality.
- `test_parquet_footer_reader`: `path_has_glob`, and the default
  `iceberg_relation` refusal of a reader that reads no Iceberg table.
- `test_read_options`: the defaults of `FileReadOptions` and the values of the
  modes.

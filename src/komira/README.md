# komira

SQL over your files, from Mojo. `komira` runs each query in the komira engine,
which comes as one shared library, `libkomira`, with a C interface: the same
library and the same calls the Python and TypeScript packages use. Building a
program that imports `komira` compiles this package and the few libraries it
reads results with; it compiles no engine code.

Every example below runs as a test when the package is built.

## One query over a Parquet file

`Session()` starts an engine. `files(location)` names Parquet files: one file,
a directory's files, or a glob. `add_sql_binding(name, source)` makes `name` a
table of the session's queries, and `sql(query)` runs one statement and returns
its answer, a `Result`, which prints as a table.

The first statement writes the file the example reads, with SQL's `COPY`:

```mojo module
from komira import Session, files

def main() raises:
    var session = Session()
    _ = session.sql(
        "COPY (SELECT 'Paris' AS city UNION ALL SELECT 'Lyon' UNION ALL SELECT 'Lyon') TO 'trips.parquet'"
    )
    session.add_sql_binding("trips", files("trips.parquet"))
    print(session.sql("SELECT city, count(*) AS trips FROM trips GROUP BY city ORDER BY city"))
```

It prints:

```text
+-------+-------+
| city  | trips |
| str   | i64   |
+-------+-------+
| Lyon  |     2 |
| Paris |     1 |
+-------+-------+
2 rows
```

The printed table shows at most 20 rows, then the row count, with
`(showing 20, ... N more rows)` when there are more. A NULL prints as `NULL`.

## Sessions

`Session(threads=..., memory_limit=...)` sets the engine's number of workers
and its memory budget in bytes. Left out, each is the host's own value; a value
below 1 is refused. A session is used by one caller at a time (its calls take
`mut self`), two sessions share nothing, and dropping a session frees its
engine. Binding a name again replaces it.

```mojo
from komira import Session

var session = Session(threads=2, memory_limit=1 << 30)
var result = session.sql("SELECT 40 + 2 AS answer")
print(result.num_rows(), result.num_columns(), result.column_names()[0])
```

## Sources

`files` makes a relative path absolute against the working directory when it
is called, after a leading `~` is expanded, so a later change of directory does
not move the table. A URL (`s3://`, `gs://`, `az://`, `abfs://`, `abfss://`) is
kept as written; reading one needs a credential, which this package cannot name
yet, so binding one is refused (`CREDENTIALS_NOT_FOUND`). The library refuses
any other scheme when the source is bound. `files` does no I/O: the footers are
read when the source is bound, and the files by each query.

```mojo
from komira import files
from std.testing import assert_equal, assert_true

assert_true(files("trips.parquet").location().endswith("/trips.parquet"))
assert_equal(files("/data/./2026/../trips/*.parquet").location(), "/data/trips/*.parquet")
assert_equal(files("S3://bucket/trips.parquet").location(), "s3://bucket/trips.parquet")
```

A session reads CSV and JSON files through SQL's own functions, with no `files`:
`SELECT * FROM read_csv('trips.csv')`.

## Results

A `Result` holds the answer's rows as an arrow `Table`, lent by `table()`, with
`num_rows()`, `num_columns()` and `column_names()`. `Result(table)` makes one
over a table a program holds. Its text is made when the Result is made. A cell that cannot be printed does not lose the answer: the rows
stay readable through `table()`, and the result prints one line,
`komira: the result could not be printed: <why>`.

```mojo
from komira import Result, Session
from std.testing import assert_equal

var session = Session()
var result: Result = session.sql("SELECT 'Lyon' AS city, CAST(2 AS BIGINT) AS trips")
assert_equal(result.table().value_i64(1, 0), 2)
assert_equal(result.table().value_str(0, 0), "Lyon")
```

## Errors

Every call raises komira_error's `KomiraError`. Its `stage` says where the
query failed: `SETUP` (the library, the engine or an argument), `PARSE`,
`BIND`, `OPTIMIZE`, `PHYSICAL_PLAN` (building the physical plan) or `RUNTIME`.
`code`, `step` and `status` are the library's code, step and C status, and its
text is the library's message.

```mojo
from komira import Session
from komira_error import Stage
from std.testing import assert_equal, assert_true

var session = Session()
var stage = Stage.SETUP
var code = String("")
try:
    _ = session.sql("SELECT * FROM nosuch_table")
except e:
    stage = e.stage
    code = e.step.value()
assert_true(stage == Stage.BIND)
assert_equal(code, "bind")
```

A `try` body that calls a komira function may call only functions that raise
`KomiraError`.

## What it needs

- Mojo 1.1.0, the compiler the library is built with: the program's own Mojo
  runtime is the one the library binds to.
- Linux on x86_64 with an x86-64-v3 CPU (Haswell or newer), refused by name
  (`CPU_UNSUPPORTED`) otherwise, or macOS on Apple silicon.
- `libkomira` on the loader's search path: `libkomira.so` and the
  `libkomira_<owner>_native.so.1` libraries beside it in `lib/` on Linux,
  `libkomira.dylib` on macOS. The library is opened once per session and never
  closed.

## Build files

`BUCK` declares the library `komira`, its welded tests and the stand-in
libraries one of them opens. The tests and these examples run against
`//src/so:libkomira[mojo_host_dist]`, given as `lib_dirs`.

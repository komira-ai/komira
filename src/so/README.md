# so

The C ABI of komira's one shared library, `libkomira` (`libkomira.so` on Linux,
`libkomira.dylib` on macOS arm64). Every language binding links against that
one library and its flat C surface: no Mojo type crosses it. This package holds
the surface's skeleton (the status codes, the version, the context handle and
the last-error call), the session options (the engine's worker count and
memory budget, as arguments of `komira_ctx_new_with_options`) and the source and render calls: registering a Parquet,
CSV or JSON file (JSON Lines or an array of records) as a table, the schema and scan bindings of Parquet, CSV and JSON files, the
source of the Parquet files a glob or a directory names, and a plan
rendered as text; the credential calls, which define a credential on the
session by name and hold its values in the session's secret store; and
`komira_sql_stream`, which runs one SQL statement on the session and hands its
answer over as an Arrow C stream; and the run handle, a cancel token and a
progress counter that `komira_sql_stream_run` runs a statement under and that
another thread cancels and reads while it runs; `komira_plan_stream`,
which runs a serialized logical plan the same way, with no SQL text on the
way, and `komira_plan_stream_run`, which runs it under a run handle; and
`komira_register_arrow_stream`, which drains a host's Arrow C stream into a
table the session holds in memory, which SQL on the session reads by name; and
`komira_add_sql_binding`, which binds a table name to the protobuf bytes of a
`WireBoundSource` (a local Parquet path, or Parquet objects of an `s3://`,
`az://` or `gs://` location read with a credential sealed on the session),
replacing a table of that name; `komira_sql_stream` reads such a table through
the object store. `komira_bind_source` is that call under the name of what it
does, and a plan that `komira_plan_stream` runs reads such a table through a
scan that names it. `komira_bound_source` answers the `WireParquetSource` of
such a table, the scan source a plan names it by, so a frontend builds the plan
from the keys and schema the session read and no credential is in its bytes.
`komira_udf_runtime_set` gives the session the UDF runtime library that the
UDFs of a plan run on.

- `abi/komira.tsv`: the golden of the C ABI; `komira.h` is made from it.
- `status.mojo`: the seven status codes, `KOMIRA_MAX_INPUT_BYTES`, the Hive modes of `komira_parquet_source`, the credential
  kinds, fields and scope, `abi_version`, `buffer_status`, `input_length_status`.
- `session.mojo`: `Session`, the state a context handle stands for: the last
  error, the engine (`sdk_exec`'s `EngineContext`), whose catalog holds the
  registered tables, and the credentials. `try_new_session` is the session
  `komira_ctx_new` hands out, or None when the engine does not start (the
  export returns that as NULL). `session_options` turns the two `int64_t`
  arguments of `komira_ctx_new_with_options` into the engine's options.
- `credentials.mojo`: `SessionCredentials`, the credential calls on values (a
  kind, a name, a field's bytes in; an id out, or a raise with a named error).
- `engine_reactor.mojo`: `engine_reactor`, a reactor of the engine runtime on
  the host's backend: the GCS and Azure clients and the S3 file systems are built with one, and a
  session passes one to its store (the store leaves it untouched).
- `credential_store.mojo`: `SessionSecretStore`, the `SecretStore` the values
  live in, wiped when replaced or dropped.
- `sources.mojo`: what the source, render, SQL and plan calls do on values (a
  path, the bytes of a plan or SQL text in; bytes, text or the answer batches
  of `sql_result` and `plan_result` out, or a raise with the engine's message);
  `sql_result` also runs under a `RunControl` (`sdk_exec.run_control`), whose
  cancel raises the named error `QUERY_CANCELLED`.
- `bindings.mojo`: what `komira_add_sql_binding` does on values (a name, the
  bytes of a `WireBoundSource` and a scope in; a table bound on the session, or
  a raise with the named refusal).
- `store_fs.mojo`: `StoreFs`, the one file system type a statement reads its
  bound buckets through (an S3 bucket, an Azure container or a GCS bucket),
  `StoreScanFs`, the opener of exactly the buckets the session's tables name,
  and `StoreConnectors`, what the stores are dialed and signed with.
- `gcs_access.mojo`: `GcsAccess`, how a GCS bucket is reached (the endpoint's
  host and port and the access token), and the GCS backend a `StoreFs` builds
  on its first read (`LazyGcsBackend`; `kernel_gcs_backend` in production).
- `udf_runtime.mojo`: what `komira_udf_runtime_set` does on values
  (`set_udf_runtime`: a library, a code root, a deadline and the options text
  in; the runtime opened and held by the `Session`, or a raise with the named
  refusal), `bind_udfs`, the admission of a plan's UDF list on it, and
  `udf_failure_reason`, which drops the worker runtime's `[Processor] `
  wrapper from a UDF failure so the door's reason starts with its code.
- `_c_abi.mojo`: the exports. It is the only file here that holds pointers, it
  is not part of the Mojo package (it is the source of the `libkomira`
  target), and its header says who owns and frees each pointer.

## The C surface

The calls, one declaration each, in name order:

```text
int32_t  komira_abi_version(void);
int32_t  komira_add_sql_binding(void *ctx, const char *name,
                                const uint8_t *source, uint64_t source_len,
                                int32_t scope);
int32_t  komira_arrow_binding(void *ctx, const char *path, uint8_t *out_buf,
                              uint64_t out_cap, uint64_t *out_len);
int32_t  komira_bind_source(void *ctx, const char *name,
                            const uint8_t *source, uint64_t source_len,
                            int32_t scope);
int32_t  komira_bound_source(void *ctx, const char *name, uint8_t *out_buf,
                             uint64_t out_cap, uint64_t *out_len);
int32_t  komira_credential_add(void *ctx, int32_t kind, const char *name,
                               int32_t *out_id);
int32_t  komira_credential_seal(void *ctx, int32_t id, int32_t scope);
int32_t  komira_credential_set(void *ctx, int32_t id, int32_t field,
                               const uint8_t *value, uint64_t value_len);
int32_t  komira_csv_binding(void *ctx, const char *path, uint8_t delimiter,
                            int32_t has_header, int32_t all_varchar,
                            uint8_t *out_buf, uint64_t out_cap,
                            uint64_t *out_len);
int32_t  komira_csv_binding_with_skip(void *ctx, const char *path,
                                      uint8_t delimiter, int32_t has_header,
                                      int32_t all_varchar, int64_t skip,
                                      uint8_t *out_buf, uint64_t out_cap,
                                      uint64_t *out_len);
void     komira_ctx_free(void *ctx);
void    *komira_ctx_new(void);
void    *komira_ctx_new_with_options(int64_t worker_count,
                                     int64_t memory_budget_bytes);
int32_t  komira_json_binding(void *ctx, const char *path, uint8_t *out_buf,
                             uint64_t out_cap, uint64_t *out_len);
int32_t  komira_last_error(void *ctx, uint8_t *out_buf, uint64_t out_cap,
                           uint64_t *out_len);
int32_t  komira_last_error_code(void *ctx, uint8_t *out_buf,
                                uint64_t out_cap, uint64_t *out_len);
int32_t  komira_last_error_step(void *ctx);
int32_t  komira_orc_binding(void *ctx, const char *path, uint8_t *out_buf,
                            uint64_t out_cap, uint64_t *out_len);
int32_t  komira_parquet_schema(void *ctx, const char *path, uint8_t *out_buf,
                               uint64_t out_cap, uint64_t *out_len);
int32_t  komira_parquet_source(void *ctx, const char *path,
                               int32_t hive_partitioning, uint8_t *out_buf,
                               uint64_t out_cap, uint64_t *out_len);
int32_t  komira_plan_render(void *ctx, const uint8_t *plan, uint64_t plan_len,
                            uint8_t *out_buf, uint64_t out_cap,
                            uint64_t *out_len);
int32_t  komira_plan_stream(void *ctx, const uint8_t *plan, uint64_t plan_len,
                            struct ArrowArrayStream *out);
int32_t  komira_plan_stream_run(void *ctx, const uint8_t *plan,
                                uint64_t plan_len, void *run,
                                struct ArrowArrayStream *out);
int32_t  komira_register_arrow_stream(void *ctx, const char *name,
                                      struct ArrowArrayStream *stream);
int32_t  komira_register_csv(void *ctx, const char *name, const char *path,
                             uint8_t delimiter, int32_t has_header,
                             int32_t all_varchar);
int32_t  komira_register_json(void *ctx, const char *name,
                              const char *path);
int32_t  komira_register_parquet(void *ctx, const char *name,
                                 const char *path);
int32_t  komira_run_cancel(void *run);
void     komira_run_free(void *run);
void    *komira_run_new(void);
int32_t  komira_run_progress(void *run, uint64_t *out_done,
                             uint64_t *out_total);
int32_t  komira_sql_stream(void *ctx, const char *sql,
                           struct ArrowArrayStream *out);
int32_t  komira_sql_stream_run(void *ctx, const char *sql, void *run,
                               struct ArrowArrayStream *out);
int32_t  komira_udf_runtime_set(void *ctx, const char *library,
                                const char *code_root,
                                int64_t batch_deadline_ms,
                                const uint8_t *options, uint64_t options_len);
```

**Status codes.** Every fallible call returns one: `KOMIRA_OK` (0),
`KOMIRA_ERR_NULL_CTX` (-1, the context is NULL), `KOMIRA_ERR_NULL_ARG` (-2, a
required pointer other than the context is NULL), `KOMIRA_ERR_ENGINE` (-3, the
engine refused; the context's last error says why),
`KOMIRA_ERR_BUFFER_TOO_SMALL` (-4, below), `KOMIRA_ERR_TOO_LARGE` (-5, a byte
input is longer than `KOMIRA_MAX_INPUT_BYTES`, 64 MiB; see `komira_plan_render`)
and `KOMIRA_ERR_CANCELLED` (-6, the run was cancelled through its run handle;
see "Cancel and progress" below).

A caller tells the codes apart by value alone: success is zero, every failure
is negative. A binding treats a negative code it does not know as a failure, so
a code a later minor version adds is not mistaken for success.

```mojo module
from so import (
    KOMIRA_ERR_BUFFER_TOO_SMALL,
    KOMIRA_ERR_CANCELLED,
    KOMIRA_ERR_ENGINE,
    KOMIRA_ERR_NULL_ARG,
    KOMIRA_ERR_NULL_CTX,
    KOMIRA_ERR_TOO_LARGE,
    KOMIRA_MAX_INPUT_BYTES,
    KOMIRA_OK,
    input_length_status,
)
from std.testing import assert_equal, assert_true


def main() raises:
    assert_equal(KOMIRA_OK, Int32(0))
    assert_equal(KOMIRA_ERR_NULL_CTX, Int32(-1))
    assert_equal(KOMIRA_ERR_NULL_ARG, Int32(-2))
    assert_equal(KOMIRA_ERR_ENGINE, Int32(-3))
    assert_equal(KOMIRA_ERR_BUFFER_TOO_SMALL, Int32(-4))
    assert_equal(KOMIRA_ERR_TOO_LARGE, Int32(-5))
    assert_equal(KOMIRA_ERR_CANCELLED, Int32(-6))
    assert_equal(KOMIRA_MAX_INPUT_BYTES, UInt64(64 * 1024 * 1024))
    assert_equal(input_length_status(KOMIRA_MAX_INPUT_BYTES), KOMIRA_OK)
    assert_equal(
        input_length_status(KOMIRA_MAX_INPUT_BYTES + UInt64(1)),
        KOMIRA_ERR_TOO_LARGE,
    )
    assert_true(KOMIRA_ERR_ENGINE < KOMIRA_OK)
```

**Version.** `komira_abi_version()` is `major * 1000 + minor`: 1000 is 1.0.
Adding a symbol raises the minor version; changing or removing one raises the
major version and resets the minor to 0. The minor version stays below 1000.

A test that loads the library holds it to the exact version: a change that raises it also raises
`KOMIRA_ABI` in `src/tests/helpers/komira_so_door/so_door.mojo`.

```mojo module
from so import ABI_MAJOR, ABI_MINOR, abi_version
from std.testing import assert_equal


def main() raises:
    assert_equal(abi_version(), ABI_MAJOR * 1000 + ABI_MINOR)
    assert_equal(abi_version(), Int32(1018))
```

**The handle.** `komira_ctx_new` returns a context the caller owns until it
passes it to `komira_ctx_free`, or NULL when the context's engine does not
start (the host probe or the start of its workers fails); with no context
there is no last error, so the engine's message is not available. A handle is not safe to use from two threads at
once, freeing one twice or using it after the free is undefined (as for
`free(3)`), and `komira_ctx_free(NULL)` does nothing. A context holds a
`Session`: the last error (its text, its step and its code, all empty or `KOMIRA_STEP_NONE` on a fresh one), and an engine
(`sdk_exec`'s `EngineContext`) whose catalog holds the tables registered by
name. The engine's workers (the host's compute thread count) start in
`komira_ctx_new` and stop in `komira_ctx_free`.

**Session options.** `komira_ctx_new_with_options(worker_count,
memory_budget_bytes)` is `komira_ctx_new` with the engine's options as
arguments; nothing is read from the environment. `worker_count` is the number
of compute workers; `memory_budget_bytes` is the bytes the sinks of one query
may reserve in total (the segment pool). 0 for either is the host's own value
(the hardware probe's compute thread count, and 70% of the available memory),
which is what `komira_ctx_new` uses for both. A negative value is refused:
the call returns NULL, as it does when the engine cannot start. A positive
value has no upper bound. The options are fixed for the life of the context.
A query whose aggregation, sort or window state needs more than the budget is
refused at step `execute`: `komira_sql_stream` returns `KOMIRA_ERR_ENGINE`
with a last error of the form `execute: [Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: the
aggregation sink of segment <n> was denied <bytes> bytes of the segment's memory pool (budget
<budget>, granted <bytes>)`, and the context answers the next query.

```mojo module
from sdk_exec.engine_options import EngineOptions
from so import (
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_NONE,
    Session,
    error_code,
    session_options,
    step_number,
    try_new_session,
)
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var session = Session()
    assert_false(session.has_error())
    session.set_error(String("the file does not exist"))
    assert_true(session.has_error())
    assert_equal(session.last_error(), String("the file does not exist"))
    assert_equal(session.last_error_step(), KOMIRA_STEP_NONE)
    session.clear_error()
    assert_equal(session.last_error(), String(""))
    # An engine refusal keeps its step and code beside its text.
    session.set_refusal(String("bind"), String("SQL bind error: unknown table 't'"))
    assert_equal(session.last_error(), String("bind: SQL bind error: unknown table 't'"))
    assert_equal(session.last_error_step(), KOMIRA_STEP_BIND)
    assert_equal(session.last_error_code(), String("SQL_BIND_ERROR"))
    assert_equal(step_number(String("bind")), KOMIRA_STEP_BIND)
    assert_equal(error_code(String("ERR: x")), String(""))
    session.clear_error()
    # The engine started with the host's own worker count and holds no table yet.
    assert_true(session.engine.host_profile.thread_count >= 1)
    assert_false(session.engine.catalog.has("t"))
    # komira_ctx_new's session: None (the NULL handle) when the engine does not
    # start, here because it refuses a worker count of 0; nothing raises.
    assert_false(Bool(try_new_session(EngineOptions(worker_count=0))))
    # komira_ctx_new_with_options(2, 1 << 20): two workers within 1 MiB. A 0 is
    # the host's own value; a negative value is the NULL handle.
    var made = try_new_session(session_options(2, 1 << 20))
    assert_true(Bool(made))
    var small = made.take()
    assert_equal(small.engine.host_profile.thread_count, 2)
    assert_equal(small.engine.host_profile.memory_budget_bytes, 1 << 20)
    assert_false(Bool(session_options(0, 0).worker_count))
    assert_false(Bool(try_new_session(session_options(-1, 0))))
```

**The two-call output protocol.** A call that returns bytes takes
`out_buf`, `out_cap` and `out_len`. It stores the byte count in `*out_len`
first. If `out_cap` is below the count it returns `KOMIRA_ERR_BUFFER_TOO_SMALL`
and writes nothing, so a caller never parses a truncated answer. So a caller
calls once with `out_cap` 0 (and `out_buf` NULL) to learn the length, allocates
that many bytes, and calls again.

```mojo module
from so import KOMIRA_ERR_BUFFER_TOO_SMALL, KOMIRA_OK, buffer_status
from std.testing import assert_equal


def main() raises:
    assert_equal(buffer_status(12, UInt64(0)), KOMIRA_ERR_BUFFER_TOO_SMALL)
    assert_equal(buffer_status(12, UInt64(11)), KOMIRA_ERR_BUFFER_TOO_SMALL)
    assert_equal(buffer_status(12, UInt64(12)), KOMIRA_OK)
    assert_equal(buffer_status(0, UInt64(0)), KOMIRA_OK)
```

**`komira_last_error`.** It copies the session's last error text, which is
UTF-8 and not NUL-terminated, into `out_buf` by that protocol. A fresh session's
text is empty: the call returns `KOMIRA_OK` with `*out_len` 0 and needs no
buffer. A NULL `ctx` is checked first (-1); then a NULL `out_len` (-2); a NULL
`out_buf` is refused (-2) only when there is text to write. A call refused for
a NULL argument on a live context stores its refusal as that context's last
error; a too-small buffer stores nothing, so the text a probe measured is the
text the next call returns.

**`komira_last_error_code` and `komira_last_error_step`.** The text of an
error is also read as a code and a step, so a caller need not parse it.
`komira_last_error_code` copies the code, UTF-8 and not NUL-terminated, by the
same two-call protocol and with the same NULL rules as `komira_last_error` (a
NULL `ctx` is -1, a NULL `out_len` is -2, a NULL `out_buf` is -2 only when there
are bytes to write, a short buffer is -4 with the length stored). The code is
the empty text when the error has none or there is no error; it does not clear
the error. `komira_last_error_step` returns one of `KOMIRA_STEP_NONE` (0),
`KOMIRA_STEP_PARSE` (1), `KOMIRA_STEP_BIND` (2), `KOMIRA_STEP_OPTIMIZE` (3),
`KOMIRA_STEP_LOWER` (4) and `KOMIRA_STEP_EXECUTE` (5); it is `KOMIRA_STEP_NONE`
for a NULL `ctx`, when no error is held and for an error with no step, and it
never fails or clears.

The step of an error: an engine refusal of `komira_sql_stream` has the step
that refused, and so does one of `komira_plan_stream` at `bind` (a write's
destination), `optimize`, `lower` or `execute` (one at `decode` has `KOMIRA_STEP_NONE`, as `decode` is no step
of the SQL pipeline); a `KOMIRA_ERR_ENGINE` of `komira_register_parquet`,
`komira_parquet_schema`, `komira_parquet_source`, `komira_bound_source`, `komira_csv_binding`,
`komira_csv_binding_with_skip`, `komira_json_binding`, `komira_arrow_binding` or a credential call has `KOMIRA_STEP_BIND`; every other error (a NULL argument, a
too-long input, a text that is not UTF-8 for `komira_sql_stream`, a column the
stream cannot carry, `komira_plan_render`) has `KOMIRA_STEP_NONE`. The code is
computed from the reason by `error_code` (`session.mojo`): `SQL syntax error: `
is `SQL_SYNTAX_ERROR`, `SQL bind error: ` is `SQL_BIND_ERROR`, `SQL not
supported: ` is `SQL_NOT_SUPPORTED`; any other reason that starts with an
upper-case word of two or more underscore-joined parts and `: `
(`LOWERING_WINDOW_UNSERVED: ...`) has that word; every other reason has no code.
For a `komira_sql_stream` or `komira_plan_stream` refusal the reason is the
text after `<step>: `, so an envelope whose UDFs the session has no runtime for
has the code `OPTIMIZED_ENV_RUNTIME_MISSING` (step `bind`) and a write to an
`s3://` destination has `STORAGE_URL_REFUSED` (step `bind`).
A `KOMIRA_ERR_ENGINE` of `komira_orc_binding` has `KOMIRA_STEP_BIND` too.

**Sources and render.** Each call below takes the context first and returns a
status code; on `KOMIRA_ERR_ENGINE` the context's last error holds the engine's
message. Every one of them clears the previous last error when it starts, so
after a success the error is empty. A `const char *` is a NUL-terminated UTF-8
string the caller keeps alive for the call; one that is not valid UTF-8 is
refused (-3, with a last error) before it is used.

A `path` of `komira_register_parquet`, `_csv`, `_json`, `komira_parquet_schema`, `komira_parquet_source`,
`komira_csv_binding`, `komira_csv_binding_with_skip`, `komira_json_binding` and `komira_arrow_binding` is a local path. One that starts with `<scheme>://` (the
scheme is a letter, then letters, digits, `+`, `.` or `-`) is refused first with `STORAGE_URL_REFUSED`,
step `bind`, and the last error is the reason alone, without a step prefix. The reason says
`'<url>' is a URL, and a local file path is read here`, then one of three things: for `s3`, `s3a`, `gs`,
`gcs`, `az`, `abfs` or `abfss` and Parquet, to bind the objects to a name with `add_sql_binding` and a
files source of the URL and query the name; for those schemes and CSV, JSON or Avro, that objects of that
format are not read from an object store yet; for any other scheme, that no store of this library reads
`<scheme>://` locations. The same refusal holds for a URL in the SQL text, in `read_parquet`, `read_csv`,
`read_csv_auto`, `read_json`, `read_json_auto`, `read_ndjson`, `read_avro` and `FROM '<url>'` (not
`iceberg_scan`, which keeps `ICEBERG_PATH_UNSUPPORTED`), with the step `bind` and the reason
`bind: <reason>`; Python raises `UnsupportedOperation` for it.
The `path` of `komira_orc_binding`, and the path in SQL's `read_orc`, are local paths the same way:
a URL of those schemes is refused saying that ORC objects are not read from an object store yet.

| call | what it does | refusals |
|---|---|---|
| `komira_register_parquet(ctx, name, path)` | reads the footers of the Parquet files at `path` (one file, a glob or a directory) through the engine's footer reader and binds them into the engine's catalog as the table `name` (found without regard to case) | NULL `name` or `path`: -2. A path that is a URL (`<scheme>://...`, any case of the scheme): -3, `STORAGE_URL_REFUSED`, checked before anything else. A missing, unreadable or nested file, a glob that matches nothing, or files whose schemas differ: -3 |
| `komira_parquet_schema(ctx, path, out_buf, out_cap, out_len)` | the file's Arrow schema as `komira.plan.v1` `WireSchema` bytes, for a plan author to splice into a Parquet scan | NULL `path` or `out_len`: -2. A URL: -3, `STORAGE_URL_REFUSED`. A file that cannot be read: -3 |
| `komira_parquet_source(ctx, path, hive_partitioning, out_buf, out_cap, out_len)` | the Parquet files at `path`, resolved as `komira_register_parquet` resolves them (one file, a glob's matches sorted byte-wise, or the `.parquet` files under a directory), as `komira.plan.v1` `WireParquetSource` bytes: the files, their schema and the Hive partition columns of their `key=value` folders, which a scan reads after the files' columns, with each file's values. `hive_partitioning` is `KOMIRA_HIVE_AUTO` (0: the columns when every file has the same keys, else none), `KOMIRA_HIVE_ON` (1: the columns; files whose keys differ are refused) or `KOMIRA_HIVE_OFF` (2: none) | NULL `path` or `out_len`: -2. A URL (`STORAGE_URL_REFUSED`, before the Hive mode is read), a file that cannot be read, a glob that matches nothing (`PARQUET_GLOB_NO_MATCH`, naming it), files whose schemas differ (`PARQUET_FILES_SCHEMA_MISMATCH`), the Hive refusals of `komira_register_parquet` and another mode (`HIVE_PARTITIONING_UNKNOWN`): -3 |
| `komira_bound_source(ctx, name, out_buf, out_cap, out_len)` | the `komira.plan.v1` `WireParquetSource` bytes of the table `name` (found without regard to case) that `komira_bind_source` or `komira_add_sql_binding` bound. A table bound to an object store answers its object keys, schema and partition columns, `fs_is_local` false and `bound_source` set to the name as asked, which is what a scan of the table carries (`komira_plan_stream` reads it through the session's store and sealed credential); the bytes hold no store address, bucket, endpoint or credential name or value. A table bound to local files answers the local source: their paths, `fs_is_local` true and no `bound_source` | NULL `name` or `out_len`: -2. A name nothing bound: -3, `BIND_NAME_UNBOUND: no source is bound to '<name>'; bound names: <sorted names>; bind the name first` (`; no name is bound;` when the session binds no object-store table). A table that is not a Parquet source (`komira_register_csv`, `komira_register_json`, `komira_register_arrow_stream`): -3, `BIND_SOURCE_UNSUPPORTED: bound_source name=<name>: the table is not a Parquet source, and only a Parquet source is answered as a WireParquetSource` |
| `komira_csv_binding(ctx, path, delimiter, has_header, all_varchar, out_buf, out_cap, out_len)` | the whole `WireScanBinding` of a CSV file, schema inferred from a bounded prefix of an uncompressed file (a compressed file is read whole). `has_header` and `all_varchar` are `int32_t`; any non-zero value is true | as `komira_parquet_schema` (a URL: `STORAGE_URL_REFUSED`) |
| `komira_json_binding(ctx, path, out_buf, out_cap, out_len)` | the same for a JSON file, JSON Lines or one array of records (then the binding's `format` param is `"array"`); the schema comes from the leading records | as `komira_parquet_schema` |
| `komira_arrow_binding(ctx, path, out_buf, out_cap, out_len)` | the same for an Arrow IPC file (the File format, `ARROW1` at both ends, as `pyarrow.feather` and `polars.write_ipc` write it); the schema is the footer's, at exact types (unit, width, timezone), and the binding's codec spelling is the body codec of the first record batch (uncompressed, `lz4_frame` or `zstd`; uncompressed for a file of no record batch). Only the head, the footer and that batch's metadata are read | as `komira_parquet_schema` (a URL: `STORAGE_URL_REFUSED`); a file that is not an Arrow IPC File (an Arrow IPC stream, a Parquet file, a truncated file) is -3, `arrow ipc: '<path>' is not an Arrow IPC file (it does not start and end with ARROW1); an Arrow IPC stream is not read`, a missing file `arrow ipc: '<path>' cannot be opened: <reason>`, and a column a scan does not read (decimal, nested, view, union, duration, interval, null, float16, a dictionary of anything but utf8 or with 8- or 16-bit indices) `arrow ipc: '<path>' has column '<name>' of type <type>, which komira does not read` |
| `komira_orc_binding(ctx, path, out_buf, out_cap, out_len)` | the same for an ORC file: the binding of the source SQL's `read_orc('path')` scans (`file_binding.file_sources.orc_file_source`), its schema the footer's (the file's columns in file order, each nullable), of any codec (none, zlib, snappy, lzo, lz4, zstd). Only the tail is read: no stripe, no row | as `komira_parquet_schema` (a URL: `STORAGE_URL_REFUSED`); every refusal names the path: a missing, empty or non-ORC file is -3, `SQL bind error: read_orc('<path>') cannot read the file's footer: <reason>` (code `SQL_BIND_ERROR`), and a glob, a Hive ACID file, a file of no column or of two columns alike up to case, and a column of a type the scan does not read (anything but BOOLEAN, TINYINT, SMALLINT, INTEGER, BIGINT, FLOAT, DOUBLE, VARCHAR and DATE) are -3, `SQL not supported: read_orc('<path>') ...` (code `SQL_NOT_SUPPORTED`) |
| `komira_register_csv(ctx, name, path, delimiter, has_header, all_varchar)` | infers the schema of the CSV file at `path` now (a bounded prefix of an uncompressed file; a compressed file is read whole) and binds the file into the engine's catalog as the table `name` (found without regard to case). The table is the scan `read_csv` builds for the same file and dialect: `delimiter` and `has_header` are what the file is read with, `all_varchar` makes every column a string; `has_header` and `all_varchar` are `int32_t`, any non-zero value is true. Every later query reads the file at the schema inferred here. With `has_header` 0 every line is a row and the columns are named `column0`, `column1`, ... as DuckDB names them (padded to the digits of the last index: `column00` .. `column10` for eleven columns) | NULL `name` or `path`: -2. A URL: -3, `STORAGE_URL_REFUSED`, before the name is checked. A file that cannot be read or has no column: -3. An empty name: -3, `TABLE_NAME_EMPTY: a table name must not be empty`. A name the session already holds, of any kind and in any case: -3, `TABLE_ALREADY_REGISTERED: the session already has a table named '<name>'`. Nothing is registered on a refusal |
| `komira_register_json(ctx, name, path)` | the same for a JSON file (JSON Lines or an array of records), or every file the glob pattern `path` matches, each file JSON Lines or an array on its own; the table is the scan `read_json` builds, its schema from the leading records of each file, the keys of all of them (and a STRUCT key's fields) united | as `komira_register_csv`; a pattern that matches no file: -3, `JSON_GLOB_NO_MATCH`; a key or `key.field` two files type apart: -3, `JSON_FILES_SCHEMA_MISMATCH` |
| `komira_csv_binding_with_skip(ctx, path, delimiter, has_header, all_varchar, skip, out_buf, out_cap, out_len)` (1.17) | `komira_csv_binding` for a file whose first `skip` lines are not data: they are skipped before the header (or before the first record with `has_header` 0), as SQL's `read_csv(..., skip = n)` does, and a non-zero `skip` is a param of the binding and part of its identity. `skip` is an `int64_t`; 0 answers the bytes of `komira_csv_binding` | as `komira_csv_binding`. A negative `skip`: -3, `CSV_SKIP_NEGATIVE: skip=<n> is negative; skip is the number of lines to skip at the start of the file and must be 0 or more`, step `bind`. A `skip` that leaves no line of the file: -3, `CSV_SKIP_PAST_END: skip=<n> skips every line of the file, which has <m> lines; no header or record is left to read` |
| `komira_plan_render(ctx, plan, plan_len, out_buf, out_cap, out_len)` | decodes the serialized plan `plan[0..plan_len]` (a `WirePlanEnvelope`) and writes its text as authored, before any optimizer rule; the plan is not run | NULL `plan` or `out_len`: -2. `plan_len` above 64 MiB (`KOMIRA_MAX_INPUT_BYTES`): -5, checked before the plan is read or anything is allocated; exactly 64 MiB is accepted. Bytes that are not an admissible plan: -3 |

The calls with an `out_buf` follow the two-call protocol above. The
binding, schema and source bytes are what a plan author splices into a scan leaf: the
fingerprint, kind id and snapshot fields come from the engine and are not
computed by the caller. A NULL `ctx` is -1 for all of them.

`komira_register_csv` and `komira_register_json` refuse a taken name.
`komira_register_parquet` replaces the table of a taken name (any kind, any
case), as `komira_add_sql_binding` and `komira_register_arrow_stream` do; a
registration it refuses leaves that table as it was. `register_csv` and
`register_json` are the calls on values. The example registers both and binds
a query over each, as `sql_result` binds it, without running it; the queries
are run through libkomira by the C driver's `text_source_cases`
(`src/so/tests/c/abi_driver.c`): a `|`-delimited file with a
header read by its column names, a CSV file filtered on a string column, a JSON
Lines file filtered and counted, and `TABLE_ALREADY_REGISTERED` for a name
taken in another case.

```mojo module
from std.tempfile import mkdtemp
from so import Session, register_csv, register_json
from sql.sql_frontend import plan_from_sql
from std.testing import assert_equal, assert_true


def main() raises:
    var dir = mkdtemp()
    var csv = dir + "/readme_people.csv"
    with open(csv, "w") as f:
        f.write("id|name\n1|ann\n2|bob\n")
    var jsonl = dir + "/readme_events.jsonl"
    with open(jsonl, "w") as f:
        f.write('{"id":1,"v":"x"}\n{"id":2,"v":"y"}\n')

    var session = Session()
    register_csv(session, "people", csv, UInt8(ord("|")), True, False)
    register_json(session, "events", jsonl)
    var people = plan_from_sql(
        "select id from people where name = 'bob'", session.engine.catalog, session.engine.footers
    )
    assert_equal(people.output_schema.field_name(0), String("id"))
    var counted = plan_from_sql(
        "select count(*) as n from events where v = 'y'", session.engine.catalog, session.engine.footers
    )
    assert_equal(counted.output_schema.field_name(0), String("n"))
    var refused = String()
    try:
        register_json(session, "People", jsonl)
    except e:
        refused = String(e)
    assert_true(refused.startswith("TABLE_ALREADY_REGISTERED: "))
```

`parquet_source_bytes` is `komira_parquet_source` on values: the session, the
path (one file, a glob or a directory) and a `KOMIRA_HIVE_*` mode in, the
`WireParquetSource` bytes out, or a raise with the engine's named error.

```mojo module
from std.os import makedirs
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_proto.plan import WireParquetSource
from proto_codec import decode_proto
from so import KOMIRA_HIVE_AUTO, KOMIRA_HIVE_OFF, Session, parquet_source_bytes
from std.testing import assert_equal, assert_true


def main() raises:
    var root = mkdtemp() + "/readme_by_year"
    for year in ["2026", "2027"]:
        makedirs(root + "/year=" + year, exist_ok=True)
        var ids = PrimitiveArray[DType.int64].allocate(1)
        ids.set(0, Scalar[DType.int64](1))
        var columns = SchemaBuilder()
        columns.add_field(Field("id", ArrowType.INT64, False))
        var rows = RecordBatchBuilder()
        rows.add_column(Column.from_primitive[DType.int64](ids^))
        var bytes = write_record_batch_to_parquet_bytes(rows.build(columns.build()))
        with open(root + "/year=" + year + "/part.parquet", "w") as f:
            f.write_bytes(Span(bytes))

    var session = Session()
    var keyed = decode_proto[WireParquetSource](parquet_source_bytes(session, root, KOMIRA_HIVE_AUTO))
    assert_equal(len(keyed.paths), 2)
    assert_equal(keyed.partition_cols[0].name, "year")
    assert_equal(keyed.partition_values[0].values[0], "2026")
    var plain = decode_proto[WireParquetSource](parquet_source_bytes(session, root + "/*/*.parquet", KOMIRA_HIVE_OFF))
    assert_equal(len(plain.partition_cols), 0)
    var no_match = String()
    try:
        _ = parquet_source_bytes(session, root + "/*.csv", KOMIRA_HIVE_AUTO)
    except e:
        no_match = String(e)
    assert_true(no_match.startswith("PARQUET_GLOB_NO_MATCH: "))
```

**Running SQL.** `komira_sql_stream(ctx, sql, out)` runs the one SQL statement
`sql` on the session's engine, over the tables registered on it, and fills the
caller's `struct ArrowArrayStream` (the Arrow C Stream Interface; `komira.h`
defines the struct as the specification does) with the answer. A query answers
its rows; `COPY (<query>) TO '<file>'` writes a local Parquet, CSV or JSON file
and answers one row, the BIGINT `Count` of rows written; an answer of no rows is
its schema and one chunk of no rows. The answer is computed before the call
returns.

- `*out` is written only on `KOMIRA_OK`; on every other status it is left as
  the caller wrote it, so a caller can zero it and has nothing to release.
- After `KOMIRA_OK` the caller owns the stream and calls its `release` once.
  The stream needs neither the session nor the handle: `komira_ctx_free` may
  come first. Chunks taken from it stay readable after the stream's `release`,
  each with its own `release`. The callbacks are code of `libkomira`, which
  stays loaded while any stream from it is live.
- Refusals: NULL `ctx` is -1; a NULL `sql` or `out` is -2; a text whose NUL is
  not among its first `KOMIRA_MAX_INPUT_BYTES + 1` bytes is -5 before anything
  past them is read (a text of exactly 64 MiB is run); a text that is not UTF-8,
  and every engine refusal, is -3. The last error of an engine refusal is
  `<step>: <reason>`, the step that refused (`parse`, `bind`, `optimize`,
  `lower` or `execute`) and its own message; for `parse` the message is
  followed by ` at line <L>, column <C>` (both from 1; the column counts
  characters), where the text stopped parsing, as in
  `parse: SQL syntax error: expected keyword 'by' at line 1, column 42`; a result column the stream cannot
  carry is refused by name before `*out` is written. The context answers the
  next call after any refusal. The refusal's step and code are read with
`komira_last_error_step` and `komira_last_error_code`.

`sql_result` is the call on values: SQL text in, the answer's batches and
schema out (an `sdk_exec` `ArrowResult`, every batch checked to cross the
stream), or a raise with the `<step>: <reason>` text (with its position for `parse`).
The example binds a statement as `sql_result` does before its plan runs, and
records a bind refusal on the session as `sql_result` records it, without
running anything. Statements are run through libkomira by the C driver's
`sql_stream_cases` (`src/so/tests/c/abi_driver.c`): `SELECT 1
AS n` answers one row, `count(*) AS n` a column named `n`, and `SELECT * FROM
nosuch` the last error `bind: SQL bind error: unknown table 'nosuch'` at
`KOMIRA_STEP_BIND`.

```mojo module
from so import KOMIRA_STEP_BIND, Session
from sql.sql_frontend import plan_from_sql
from std.testing import assert_equal, assert_true


def main() raises:
    var session = Session()
    var plan = plan_from_sql("select 1 as n", session.engine.catalog, session.engine.footers)
    assert_equal(plan.output_schema.field_name(0), String("n"))
    var reason = String()
    try:
        _ = plan_from_sql("select * from nosuch", session.engine.catalog, session.engine.footers)
    except e:
        reason = String(e)
    # `sql_result` raises the refusal it records: `<step>: <reason>`.
    session.set_refusal(String("bind"), reason)
    assert_true(session.last_error().startswith("bind: SQL bind error: "))
    assert_equal(session.last_error_step(), KOMIRA_STEP_BIND)
```

**Running a plan.** `komira_plan_stream(ctx, plan, plan_len, out)` decodes
`plan[0..plan_len]`, an authored `komira.plan.v1.WirePlanEnvelope` (the bytes
`komira_plan_render` renders and the SDKs' plan builders write), optimizes it,
lowers it and runs it on the session's engine, and fills `*out` as
`komira_sql_stream` does. No SQL text is made and the SQL front end does not
run: a frame built by an SDK reaches the engine as a plan. A scan leaf carries
its own source (its paths and the schema `komira_parquet_schema` answers), so
the plan needs no table registered on the session.

- A Parquet scan of a source bound on the session (`komira_bind_source`) names
  the binding (`WireParquetSource.bound_source`, field 12) and carries the
  object keys and the schema; the store, the bucket, the endpoint and the
  credential stay with the binding. The plan is decoded against the session's
  bindings (`so.plan_bound_sources`, the name found without regard to case) and
  read through the session's stores with the value sealed under the
  credential's name when the plan runs, as `komira_sql_stream` reads the
  table. The plan bytes hold no credential value, credential name, endpoint or
  bucket. A name the session does not bind is refused at `decode`:
  `BIND_NAME_UNBOUND: no source is bound to '<name>'; bound names: <the
  session's, sorted>; bind the name first` (`no name is bound` when there is
  none).

- `*out`, its ownership and its lifetime are as for `komira_sql_stream`.
- An envelope that carries a write target (`WirePlanEnvelope.write_target`,
  format version 5) is written, not answered: the plan's rows go to the local
  Parquet, CSV or newline-delimited JSON file the target names, as `COPY ... TO`
  writes them (the same bytes, replacing an existing file), and `*out` is the
  one-row stream `COPY` answers, one `NOT NULL` int64 column `Count` holding
  the rows written. The destination is checked at `bind`, before the plan runs
  or any file is touched, so a refused write leaves the destination as it was.
- An envelope that carries a database target (`WirePlanEnvelope.database_target`,
  format version 8) is written to a table of a SQLite file, in one transaction:
  the plan's rows go to the table in the mode the target names (create,
  replace, append or delete rows), and `*out` is the same one-row `Count`
  stream. The checks that need no row (the location, the column types, an
  existing table the rows do not fit) run before the file is touched. A write
  that is refused at `execute` (`DATABASE_CONSTRAINT_VIOLATED`,
  `DATABASE_CAST_FAILED`, `DATABASE_TABLE_EXISTS`, `DATABASE_BUSY`, ...) or
  cancelled rolls back and leaves the file as it was, or absent when the write
  created it. The engine's whole answer is in memory before the first row is
  written, as for a file write.
  A target of kind Postgres (host, port, database, schema, table, the TLS mode
  `verify-full` or `require`, and `access.credential`, the name of a `Password`
  credential sealed on the session) is written the same way over one
  connection: `BEGIN`, the table created or checked, the rows sent as a binary
  `COPY`, `COMMIT`. The plan holds the credential's name, never the user or the
  password. A refused write (`DATABASE_CONSTRAINT_VIOLATED`,
  `DATABASE_CAST_FAILED`, `DATABASE_COLUMN_MISMATCH`, `DATABASE_TABLE_EXISTS`,
  `DATABASE_PRIVILEGE_DENIED`, ...) or a cancelled one is rolled back; a
  connection lost after `COMMIT` was sent is `DATABASE_COMMIT_UNKNOWN`, and the
  write is not retried.
- Refusals: NULL `ctx` is -1; a NULL `plan` or `out` is -2; a `plan_len` above
  `KOMIRA_MAX_INPUT_BYTES` is -5 before any byte of `plan` is read (exactly
  64 MiB is read, and the decoder then refuses what is above its own 16 MiB
  bound); every other refusal is -3, with the last error `<step>: <reason>`:
  `decode` for bytes that are not a plan this build runs (SQL text among them,
  a version it does not speak, and a scan naming a source the session does
  not bind, `BIND_NAME_UNBOUND`), then `bind` (the envelope's UDFs admitted on
  the session's UDF runtime, see `komira_udf_runtime_set`:
  `OPTIMIZED_ENV_RUNTIME_MISSING` when the session has none,
  `OPTIMIZED_ENV_CODE_MISSING` for a code object the code root lacks, and the
  other admission refusals of `udf_host`; a credential a bound table names
  that cannot be read, as for `komira_sql_stream`; a write's destination
  refused before the plan runs: a path with `://`, `STORAGE_URL_REFUSED`; CSV
  or JSON with `lz4`, `COPY_COMPRESSION_UNSUPPORTED`), then `optimize`, `lower` or
  `execute` (a destination directory that does not exist,
  `STORAGE_NOT_FOUND`; a column type the writer does not write,
  `COPY_TYPE_UNSUPPORTED`). The context answers the next call after any
  refusal. The refusal's step and code are read with `komira_last_error_step`
  and `komira_last_error_code`.

`plan_result` is the call on values: the plan's bytes in, an `ArrowResult` out,
or a raise with the `<step>: <reason>` text, which it records on the session
as the last error with its step and code. The route from the optimizer down
is `sdk_exec.engine_plan.run_plan_with` over the session's stores
(`so.store_opener`), the one `run_sql_with` takes after it binds; an envelope
with a write target takes `sdk_exec.engine_plan.run_plan_write`, the route
`run_sql` takes for `COPY ... TO`; an envelope with a database target takes
`sdk_exec.engine_plan_sink.run_plan_into_sink` into a
`db_source_sqlite.SqliteTableSink`. `plan_result_with` is the same call over
connectors of the caller's (the tests' fake stores).
Bytes that are not a plan are refused when they are decoded, before anything
runs. The example decodes them with `plan_render_text`, which decodes as
`plan_result` does and runs nothing, and records the refusal as `plan_result`
records it. `plan_result` itself is run through libkomira on such bytes by
`test_refusals_name_their_step`
(`komira_so_door`'s `test_plan_result`, `src/tests/helpers/komira_so_door/tests/test_plan_result.mojo`)
and the C driver's `plan_stream_cases` (`src/so/tests/c/plan_cases.h`):
the last error starts `decode: `, at `KOMIRA_STEP_NONE`.

```mojo module
from so import KOMIRA_STEP_NONE, STEP_DECODE, Session, plan_render_text
from std.testing import assert_equal, assert_true


def main() raises:
    var session = Session()
    var not_a_plan = List[UInt8]()
    not_a_plan.append(UInt8(0xFF))
    not_a_plan.append(UInt8(0x00))
    var reason = String()
    try:
        _ = plan_render_text(not_a_plan^)
    except e:
        reason = String(e)
    assert_true(reason.byte_length() > 0)
    # `plan_result` raises the refusal it records: `decode: <reason>`, a step
    # with no `KOMIRA_STEP_*` number.
    session.set_refusal(String(STEP_DECODE), reason)
    assert_true(session.last_error().startswith(String(STEP_DECODE) + ": "))
    assert_equal(session.last_error_step(), KOMIRA_STEP_NONE)
```

**Cancel and progress.** A run handle is a cancel token and a progress
counter. `komira_run_new()` returns one (never NULL), not cancelled and at 0 of
0 segments; the caller owns it until `komira_run_free(run)` (NULL does
nothing), which comes only once no call given it is running.
`komira_sql_stream_run(ctx, sql, run, out)` is `komira_sql_stream` under it:
the run polls the handle's token before each segment of its plan and at each
morsel boundary inside one, and counts its segments into the handle's
progress. Unlike a context, a run handle is used from two threads at once:
while `komira_sql_stream_run` runs on one thread, any other thread may call

- `komira_run_cancel(run)`: cancels the run in flight and every later run given
  the handle (a cancel is one-way); a second cancel does nothing. `KOMIRA_OK`,
  or -2 for a NULL `run`.
- `komira_run_progress(run, &done, &total)`: the segments finished and the
  segments counted by the runs given the handle. Both only grow, `done` is at
  most `total`, and a run that finishes leaves them equal. A run counts its
  plan's segments once the plan is checked, so a statement still being parsed,
  bound, optimized or lowered reads as before it started. -2 for a NULL `run`,
  `done` or `total`, with nothing written.

Neither touches a context or a last error. A run handle given to several calls
one after another sums their counts. Progress is read by the caller, never
called back.

A run the cancel stopped returns `KOMIRA_ERR_CANCELLED` (-6) with `*out` as the
caller wrote it and the last error `QUERY_CANCELLED: execute: <reason>` (today
`QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the caller
cancelled the run`). A cancel is observed only while the plan runs: a statement
refused before that keeps its own refusal (a bind error is -3 `bind: ...`
under a cancelled handle too), and a cancel that comes after the run's last
check leaves the answer standing (`KOMIRA_OK`). The context answers the next
call after a cancel. `komira_sql_stream_run` refuses a NULL `run` with -2 (the
last error `komira_sql_stream_run: sql, run or out is NULL`); its other
refusals are those of `komira_sql_stream`. A `COPY` whose run was cancelled
writes no file; its write, after the run, is not polled.

`komira_plan_stream_run(ctx, plan, plan_len, run, out)` (ABI 1.12) is
`komira_plan_stream` under a run handle, as `komira_sql_stream_run` is
`komira_sql_stream` under one: the same polls, the same progress, -6 with the
same `QUERY_CANCELLED: execute: <reason>` last error (step `execute`, code
`QUERY_CANCELLED`) and `*out` untouched. A plan refused before it runs keeps
its own refusal under a cancelled handle (`decode`, `bind`, `optimize`,
`lower`), and counts nothing. It refuses a NULL `run` with -2 (the last error
`komira_plan_stream_run: plan, run or out is NULL`); a `plan_len` above the
bound is -5 (`komira_plan_stream_run: plan_len is above 67108864 bytes`), and
its other refusals are those of `komira_plan_stream`. An envelope with a write
target whose run was cancelled writes no file. A run nobody cancels answers
what `komira_plan_stream` answers.

On values a run handle is a `RunControl` (`sdk_exec.run_control`):
`sql_result(session, sql, control)` runs under it, and `is_cancelled_error`
tells its cancelled error from every other. The example makes a control and
cancels it through a share, as another thread does, without running a
statement. Statements are run under a handle through libkomira by the C
driver's `run_cases` (`src/so/tests/c/abi_driver.c`): the
progress of a run nobody cancels, then -6 and the last error
`QUERY_CANCELLED: execute: ...` once it is cancelled.

```mojo module
from sdk_exec.run_control import RunControl
from so import is_cancelled_error
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var control = RunControl()
    assert_equal(control.snapshot().done, 0)
    assert_equal(control.snapshot().total, 0)
    var share = control.share()
    share.cancel()
    assert_true(control.is_cancelled())
    assert_true(is_cancelled_error("QUERY_CANCELLED: execute: the caller cancelled the run"))
    assert_false(is_cancelled_error("bind: SQL bind error: unknown table 'nosuch'"))
```

`plan_result` takes a control the same way (a plan's scan reads a file: a
plan over no table holds its rows in memory, which the wire refuses). The
example builds the bytes `plan_result(session, bytes, control)` runs and
decodes them with `plan_render_text`, without running them; they are run under
a control through libkomira by
`test_run_plan_control` (`src/tests/conformance/komira_engine_linked_conformance/tests/test_run_plan_control.mojo`)
(`test_a_plan_under_a_fresh_control_counts_every_segment`,
`test_a_cancelled_control_refuses_the_plan_at_execute`: refused at
`KOMIRA_STEP_EXECUTE`):

```mojo module
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_wire import plan_to_bytes
from sdk_exec.run_control import RunControl
from so import KOMIRA_STEP_EXECUTE, Session, plan_render_text, register_parquet, step_number
from sql.sql_frontend import plan_from_sql
from std.testing import assert_equal, assert_true


def main() raises:
    var path = mkdtemp() + "/readme_plan_run.parquet"
    var ids = PrimitiveArray[DType.int64].allocate(1)
    ids.set(0, Scalar[DType.int64](1))
    var columns = SchemaBuilder()
    columns.add_field(Field("n", ArrowType.INT64, False))
    var rows = RecordBatchBuilder()
    rows.add_column(Column.from_primitive[DType.int64](ids^))
    with open(path, "w") as f:
        f.write_bytes(Span(write_record_batch_to_parquet_bytes(rows.build(columns.build()))))

    var session = Session()
    register_parquet(session, "one", path)
    var bytes = plan_to_bytes(
        plan_from_sql("select n from one", session.engine.catalog, session.engine.footers)
    )
    assert_true("Scan(" in plan_render_text(bytes^))
    var control = RunControl()
    control.cancel()
    assert_true(control.is_cancelled())
    # A cancelled run is refused at `execute`, the step its last error names.
    assert_equal(step_number(String("execute")), KOMIRA_STEP_EXECUTE)
```

**Credentials.** A credential is defined in three calls and then belongs to
the session under its name. `komira_credential_add(ctx, kind, name, &id)` opens
a definition; `komira_credential_set(ctx, id, field, value, value_len)` sets one
field of it; `komira_credential_seal(ctx, id, KOMIRA_BIND_SESSION)` checks it
has every field its kind needs and makes it the session's value of `name`,
replacing any earlier one. A secret never travels in a `const char *` or in an
argument list a process shows: a value is bytes with a length, copied into the
session's `SecretStore` before `komira_credential_set` returns (the caller may
wipe its buffer at once), never written back and never put in an error. Values
are wiped when they are replaced and when the context is freed.

| kind (`KOMIRA_CRED_*`) | fields it needs (`KOMIRA_FIELD_*`) | fields it may set |
|---|---|---|
| `AWS_KEYS` 1 | `KEY_ID` 1, `SECRET` 2 | `SESSION_TOKEN` 3 |
| `AWS_PROFILE` 2 | `PROFILE` 4 | |
| `GCP_SERVICE_ACCOUNT` 3 | `FILE` 5 | |
| `GCP_TOKEN` 4 | `TOKEN` 6 | |
| `AZURE_KEY` 5 | `ACCOUNT` 7, `KEY` 8 | |
| `AZURE_SAS` 6 | `ACCOUNT` 7, `SAS` 9 | |
| `BEARER` 7 | `TOKEN` 6 | |
| `OAUTH2_CLIENT` 8 | `CLIENT_ID` 10, `CLIENT_SECRET` 11 | `SCOPE` 12, `TOKEN_URL` 13 |
| `PASSWORD` 9 | `USER` 14, `PASSWORD` 15 | |

A name is 1 to 128 bytes of letters, digits, `_`, `.` and `-`; `ambient` and
`anonymous` (in any case) are built in and are not defined. A wrong definition
is -3 with a named last error, `CREDENTIALS_INVALID: <operation>: <reason>`,
which names the credential and the setting and never a value; a name that is
refused is not quoted. A refused `set` or `seal` discards the definition. NULL
`ctx` is -1; a NULL `name` or `out_id`, or a NULL `value` with a non-zero
length, is -2; a `value_len` above `KOMIRA_MAX_INPUT_BYTES` is -5 before the
value is read. `*out_id` is written only on `KOMIRA_OK`. Sealing a byte-equal
value again keeps the name's generation; any other value takes the next one.
The only scope today is the session; a per-call scope comes with the call that
runs a query.

```mojo module
from so import (
    KOMIRA_BIND_SESSION,
    KOMIRA_CRED_AWS_KEYS,
    KOMIRA_FIELD_KEY_ID,
    KOMIRA_FIELD_SECRET,
    SessionCredentials,
)
from std.testing import assert_equal, assert_true


def main() raises:
    var creds = SessionCredentials()
    var id = creds.add(KOMIRA_CRED_AWS_KEYS, "raw-etl")
    creds.set(id, KOMIRA_FIELD_KEY_ID, "AKIDEXAMPLE".as_bytes())
    try:
        creds.seal(id, KOMIRA_BIND_SESSION)
    except e:
        assert_equal(
            String(e),
            "CREDENTIALS_INVALID: seal credential=raw-etl: AwsKeys needs secret=",
        )
    assert_true(not creds.is_sealed("raw-etl"))

    id = creds.add(KOMIRA_CRED_AWS_KEYS, "raw-etl")
    creds.set(id, KOMIRA_FIELD_KEY_ID, "AKIDEXAMPLE".as_bytes())
    creds.set(id, KOMIRA_FIELD_SECRET, "example-secret".as_bytes())
    creds.seal(id, KOMIRA_BIND_SESSION)
    assert_true(creds.is_sealed("raw-etl"))
    assert_equal(creds.kind_of("raw-etl"), KOMIRA_CRED_AWS_KEYS)
```

A consumer reads a sealed value only through a reveal: the session's
`secret_bindings()` and `secret_store()` are what
`SecretCapability(node_id_of(name, field)).open_connection_for` (in `sdk_exec`)
takes (with the reactor of the caller's runtime, which the session's store
leaves untouched), and the value reaches the consumer as a zeroizing
`SecretValue` for the length of that one call.

**An Arrow stream as a table.** `komira_register_arrow_stream(ctx, name,
stream)` takes a stream the host produced (a pyarrow table or reader, a pandas
frame through pyarrow, any producer of the Arrow C Stream Interface), reads
its schema and every chunk, copies each buffer into a table the session holds,
and registers that table as `name`, found without regard to case. Every query
on the session then reads the copy: the host may free or change what it
exported as soon as the call returns. A stream of no chunk is a table of no
row with the stream's schema.

The library takes the stream. It calls the stream's own `release` exactly
once before it returns, whatever the status, unless `stream` is NULL or
already released (its `release` NULL); the host frees only the struct it
allocated. A name or context refused before the stream is read releases it
without calling `get_schema`.

A second registration of a name replaces the table of that name, of any kind,
as DuckDB's `register` replaces a view of that name; the file registrations
(`komira_register_csv`, `komira_register_json`) still refuse a name the
session holds, this table's too. Refusals are -1 for a NULL `ctx`, -2 for a
NULL `name` or `stream` (the last error `komira_register_arrow_stream: name or
stream is NULL`), and -3 with a last error for an empty name
(`TABLE_NAME_EMPTY: a table name must not be empty`), a released stream
(`from_arrow_c_stream: stream is already released`), a callback of the stream
that fails (`from_arrow_c_stream: get_schema failed (rc=<n>): <the stream's
last error>`, and the same for `get_next`), a column type the import does not
read (`UnsupportedArrowCABIType: ...`, the Null type among them), and a column
of a nested type (list, struct, map) or a union
(`TABLE_TYPE_UNSUPPORTED: column '<c>' has type <t>; only flat columns are
registered`). Nothing is registered or replaced on a refusal.

On values, the call is `register_arrow` over the table the drain built. The
example registers a table and binds a query over it, the name found without
regard to case, without running it; queries over a registered stream are run
through libkomira by the C driver's `arrow_stream_cases`
(`src/so/tests/c/abi_driver.c`): `ROWS` for `rows`, a filter,
and `count(*)`.

```mojo module
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.table import Table
from so import Session, register_arrow
from sql.sql_frontend import plan_from_sql
from std.testing import assert_equal


def main() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rows = RecordBatchBuilder.with_capacity(1)
    rows.add_column(
        Column.from_primitive(
            PrimitiveArray[DType.int64].from_list([Int64(1), Int64(2), Int64(3)])
        )
    )
    var session = Session()
    register_arrow(session, String("t"), Table.from_batch(rows.build(sb.build())))
    var plan = plan_from_sql(
        String("select count(*) as n from T where k > 1"), session.engine.catalog, session.engine.footers
    )
    assert_equal(plan.output_schema.field_name(0), String("n"))
```

**The binding of an Arrow IPC file.** `arrow_binding_bytes(path)` is what
`komira_arrow_binding` answers: the `WireScanBinding` of one Arrow IPC File
(Feather v2), its schema the footer's at exact types and its codec spelling
the body codec of the first record batch. A file that is not one, an Arrow IPC
stream among them, is refused by name with the path.

```mojo module
from so import arrow_binding_bytes
from std.testing import assert_true


def main() raises:
    var message = String("")
    try:
        _ = arrow_binding_bytes(String("/no/such/file.arrow"))
    except e:
        message = String(e)
    assert_true(message.startswith("arrow ipc: '/no/such/file.arrow' cannot be opened: "))
```

**The binding of an ORC file.** `orc_binding_bytes(path)` is what
`komira_orc_binding` answers: the `WireScanBinding` of the source SQL's
`read_orc('path')` scans, its schema the footer's. A file whose footer cannot
be read is refused naming the path, as SQL refuses it.

```mojo module
from so import orc_binding_bytes
from std.testing import assert_true


def main() raises:
    var message = String("")
    try:
        _ = orc_binding_bytes(String("/no/such/file.orc"))
    except e:
        message = String(e)
    assert_true(message.startswith("SQL bind error: read_orc('/no/such/file.orc') cannot read the file's footer: "))
```

**A source as a table.** `komira_add_sql_binding(ctx, name, source,
source_len, scope)` binds `name` (found without regard to case) to the
protobuf bytes `source[0..source_len]` of a `komira.plan.v1.WireBoundSource`
(`src/plan_proto/bound_source.proto`); `scope` is
`KOMIRA_BIND_SESSION` (1), the only scope there is. The source names its kind
as the `files` case, a Parquet location: a path with no scheme, which binds as
`komira_register_parquet` does (the footer is read at the call, so a missing
or unreadable file is -3 with the reader's message), or an object-store
location: `s3://bucket/key` (`s3a://` too) read with an `AwsKeys` credential
and the source's `region` (and `endpoint`, `addressing`), or
`az://container/blob` (`abfs://`, `abfss://`, and the forms `azure_blob`'s
`parse_azure_url` reads) read with an `AzureKey` or `AzureSas` credential,
whose `ACCOUNT` names the account, or `anonymous` when the location names the
account, or `gs://bucket/object` (`gcs://` too) read with a `GcpToken`
credential, whose `TOKEN` is each call's bearer token, over gRPC on TLS at
Google's endpoint or the source's `endpoint` (`https://host[:port]`; a gs://
source takes no region and no addressing). The key may be a glob (`*`, `?`, `[...]`, `{a,b}`, one `**`), listed
now. The footers are read now, through the store, so a refused key or a
missing object is -3 with the store's message. Path-style addressing is the
default on an endpoint of the source's own, virtual-hosted on the
provider's; plaintext only for an `http://` endpoint of S3 or Azure (a
`gs://` source is read on TLS only). `komira_sql_stream`
reads the table through the same store, with the value sealed under the
credential's name when the statement starts (`so.store_fs`: one file system per
bound bucket); a credential that no longer fits refuses the statement at step
`bind` (for a `gs://` table, a name sealed again as any kind but `GcpToken`
is `CREDENTIAL_KIND_MISMATCH`, so a `BearerToken` is never sent to Cloud
Storage). The bytes
carry no secret: the source's access names a credential sealed on the
session beforehand (`komira_credential_add`, `_set`, `_seal`), and the library
reveals its value inside itself when it reads. The bytes are copied before
they are decoded, so `source` and `name` are the caller's again when the call
returns; a `source_len` of 0 with a non-NULL `source` is a source that names
no kind. A second binding of a name replaces the table of that name, of any
kind, as `komira_register_arrow_stream` and `komira_register_parquet` do;
`komira_register_csv` and `komira_register_json` still refuse a taken name.

Refusals are -1 for a NULL `ctx`, -2 for a NULL `name` or `source` (the last
error `komira_add_sql_binding: name or source is NULL`), -5 for a
`source_len` above `KOMIRA_MAX_INPUT_BYTES` (the last error
`komira_add_sql_binding: source_len is above 67108864 bytes`; no byte of
`source` is read), and -3 with a last error at step `bind`, checked in this
order, for a name that is not UTF-8 (`a string argument is not valid UTF-8`),
a `scope` other than 1
(`BIND_SCOPE_UNSUPPORTED: add_sql_binding scope=<scope>: only KOMIRA_BIND_SESSION (1) binds a source`), an empty
name (`TABLE_NAME_EMPTY: a table name must not be empty`), bytes that are not a
`WireBoundSource`
(`BIND_SOURCE_MALFORMED: add_sql_binding name=<name>: the source is not a komira.plan.v1.WireBoundSource`),
bytes that decode but name no kind, an empty buffer among them
(`BIND_SOURCE_MALFORMED: add_sql_binding name=<name>: the source names no kind`),
and a local file the reader refuses. Then the source's own refusals, each
`<CODE>: add_sql_binding name=<name>: <reason>`: `STORAGE_URL_REFUSED` (user
information in a location or endpoint, a query or fragment, an endpoint that is
not `http://` or `https://`, a `gs://` endpoint that is not
`https://host[:port]` with a DNS name or IPv4 address as the host, a port
from 1 to 65535 and no path, and every scheme
but those above), `BIND_SOURCE_UNSUPPORTED` (a signing service, Hive
partitioning on an object store, an endpoint, region or addressing on a local
path, a region on Azure, a region or addressing on GCS, `anonymous` or an
`AwsProfile` on S3, `anonymous` or a `GcpServiceAccount` on GCS, and an object whose last path segment
(after one `.gz`, `.zst` or `.lz4` is dropped) ends `.csv`, `.json`, `.jsonl` or `.ndjson`, checked before
the credential: `'<location>' names CSV objects, and a files source reads Parquet objects only; CSV and
JSON objects are not read from an object store yet`),
`CREDENTIALS_NOT_FOUND` (an
object-store source naming no credential, or `ambient`, which the library does
not resolve), `CREDENTIAL_KIND_MISMATCH` (a credential of another store, or
one on a local path), `STORAGE_REGION_UNKNOWN` (an S3 source with no region),
`BIND_SCOPE_NOT_A_TABLE` (a location ending in `/`), and
`BIND_STORE_CONFLICT` (a bucket another table of the session reads with
another credential name or other settings: a statement reads each bucket one
way); `CREDENTIAL_UNBOUND` is `SessionCredentials`'s, for a name with no
sealed value. No message holds a credential's value. Nothing is bound or
replaced on a refusal.

On values, the call is `add_sql_binding` over the source's bytes (`so.bindings`).

`komira_bind_source(ctx, name, source, source_len, scope)` is the same call
with the same statuses and refusals; the last error of a NULL argument or a
length above the bound names `komira_bind_source` instead.

`komira_bound_source(ctx, name, out_buf, out_cap, out_len)` answers, in the
two-call protocol, the `WireParquetSource` bytes of the table bound under `name`
(`bound_source_bytes` in `so.sources`); the table above lists its refusals.

A `gs://` source's endpoint is read by `GcsAccess.at` (`so.gcs_access`): an
empty one is Google's own, and `gcs_endpoint_refusal` names why another is
not read, never echoing it:

```mojo module
from so import GcsAccess, gcs_endpoint_refusal
from std.testing import assert_equal


def main() raises:
    var google = GcsAccess.at(String(""), String("ya29.a-token"))
    assert_equal(google.host, "storage.googleapis.com")
    assert_equal(google.port, UInt16(443))
    var emulator = GcsAccess.at(
        String("https://gcs.emulator.test:4443"), String("ya29.a-token")
    )
    assert_equal(emulator.host, "gcs.emulator.test")
    assert_equal(emulator.port, UInt16(4443))
    assert_equal(gcs_endpoint_refusal(String("https://gcs.emulator.test:4443")), "")
    assert_equal(
        gcs_endpoint_refusal(String("http://gcs.emulator.test:4443")),
        "a gs:// endpoint must start with https://: Cloud Storage is read over"
        " gRPC on TLS, with no plaintext route",
    )
```
**A UDF runtime.** `komira_udf_runtime_set(ctx, library, code_root,
batch_deadline_ms, options, options_len)` (ABI 1.18) gives the session the UDF
runtime library `library` (a path; komira's Python runtime is
`libkomira_udf_python.so`), opens it now and keeps it for the session's later
runs, replacing the one it held. `code_root` is the directory of the code
objects a plan's UDFs name, one file per hex sha256 digest. `batch_deadline_ms`
bounds each batch of a UDF call (0 is the engine's default, 600000); a
negative value is refused. `options` is `options_len` bytes of UTF-8 text,
one `key=value` option of the runtime per line, passed on unread; empty lines
are skipped, and `options` may be NULL when `options_len` is 0. The bytes are
copied before they are read. A run already holding the old runtime keeps it
until it ends.

`komira_plan_stream` then runs an envelope that carries UDFs: it admits each
UDF on the runtime at step `bind`, before any row is read, and calls them in
workers the runtime forks, a batch at a time. A UDF failure in a batch is a -3
at step `execute` whose reason starts with its code (`UDF_RAISED`, ...; the
table is in `udf_host`).

Refusals are -1 for a NULL `ctx`, -2 for a NULL `library` or `code_root`, or
NULL `options` with a non-zero `options_len` (the last error
`komira_udf_runtime_set: library, code_root or options is NULL`), -5 for an
`options_len` above `KOMIRA_MAX_INPUT_BYTES` (the last error
`komira_udf_runtime_set: options_len is above 67108864 bytes`; no byte of
`options` is read), and -3 at step `bind` for an empty library or code root or a
negative deadline (`UDF_RUNTIME_CONFIG_INVALID`), options that are not UTF-8,
and what opening the runtime refuses (`UDF_RUNTIME_OPEN_FAILED`,
`UDF_RUNTIME_MISSING_SYMBOL`, `UDF_RUNTIME_ABI_MISMATCH`,
`UDF_RUNTIME_OPTION_INVALID`, `UDF_RUNTIME_INIT_REFUSED`). The session keeps
the runtime it held on a refusal. On values, the call is `set_udf_runtime` and
the plan door's admission is `bind_udfs` (`so.udf_runtime`).

## Building and testing

```sh
./buck2 build komira//src/so:so       # the package and its tests
./buck2 build komira//src/so:libkomira       # the shared library, behind its gate
```

The library is published only if the gate passes: the exports check, then
the drivers of `tests/gate/`, which open it with `RTLD_NOW` and call it as a
foreign host would. Seven cover the skeleton: the version, create and free
(distinct handles, separate sessions), no symbol beyond the exports, a fresh
session's empty error, the two-call protocol (zero capacity, one byte short,
exact, larger), a NULL context, and a NULL `out_len`. One driver per new call
writes its input file under `$TEST_TMPDIR` and checks a good input, NULL
context (-1), a NULL input (-2 with a last error), a bad file or plan (-3 with
the message as the last error) and, for a call with an output, the two-call
protocol; a good call after a refusal leaves no error. The drivers that check
more, one per line in name order:

- `gate_add_sql_binding`, through `komira_bind_source` and then
  `komira_add_sql_binding`, binds a local Parquet file it writes through a
  `WireBoundSource` it encodes by hand (0, and again under the same name), and
  checks the NULL cases (-1, -2 with the named last error), a `source_len` of
  64 MiB plus one (-5 with its last error), and each -3 word for word with step
  `bind` and its code: a scope other than 1, an empty name, a name that is not
  UTF-8, a one-byte source, a zero-length source, a missing file and a
  `gs://` location that names no credential (`CREDENTIALS_NOT_FOUND`: the
  library reads `gs://`); a good call after a refusal leaves no error.
- `gate_arrow_binding` writes an Arrow IPC file (the File format, one row of
  an int64 and a utf8 column) and checks its binding bytes through the
  two-call protocol (zero capacity and one byte short are -4 with the length,
  exact and larger give the same bytes), the NULL cases (-1, -2 with a last
  error), and a missing file, a text file and an Arrow IPC stream (-3 naming
  the path, the last two at step `bind`); a good call after a refusal leaves no
  error.
- `gate_credentials` defines a credential through the three calls and checks
  each named refusal word for word, the NULL and length cases, and that
  `*out_id` is untouched on a refusal.
- `gate_csv_binding_with_skip` checks that `komira_csv_binding_with_skip` at
  skip 0 answers the bytes of `komira_csv_binding` and at skip 1 other bytes
  that name the `skip` param, and the NULL cases, a negative skip (-3 with
  `CSV_SKIP_NEGATIVE` word for word, step `bind`) and a skip past the last line
  (-3 with `CSV_SKIP_PAST_END` word for word), neither writing a length.
- `gate_error_code_step` checks that `komira_last_error_code` and
  `komira_last_error_step` exist and, on a fresh session, give an empty code
  and step 0, and that a NULL context is -1 and step 0.
- `gate_orc_binding` writes an ORC file pyarrow wrote (zstd, four columns,
  1200 rows) and checks its binding bytes (naming the ORC kind, the path and
  each column) through the two-call protocol, the NULL cases (-1, -2 with a
  last error), and a missing file and a text file (-3, the text file's last
  error the footer message naming the path, at step `bind`); a good call after
  a refusal leaves no error.
- `gate_parquet_source` checks a glob over two files (both paths, the one that
  sorts first first) and a directory of `k=1/` and `k=2/` folders (more bytes
  with `KOMIRA_HIVE_AUTO` than with `KOMIRA_HIVE_OFF`) through the two-call
  protocol, the NULL cases, and a glob that matches nothing and an unknown mode
  (-3, naming `PARQUET_GLOB_NO_MATCH` and the pattern, and
  `HIVE_PARTITIONING_UNKNOWN`).
- `gate_register_arrow_stream` checks the refusals met before any chunk is
  read: a released stream (five NULL words) and an empty name or one that is
  not UTF-8 are -3 word for word, the NULL cases -1 and -2, and each leaves
  the name free; the streams the library drains are the C driver's.
- `gate_register_csv` and `gate_register_json` register a file they write (the
  CSV driver once for each dialect argument), and check a taken name (in any
  case, and taken by the other call) and an empty one word for word, the NULL
  cases, a missing and an empty file and a path that is not UTF-8, and that a
  refused name stays free.
- `gate_udf_runtime_set` holds the C surface of `komira_udf_runtime_set`: a
  NULL context is -1, a NULL library or code root (or NULL options with a
  length) -2, an `options_len` of 64 MiB plus one -5 with the options unread,
  and a library that is not there, a negative deadline and options that are
  not UTF-8 are -3 at step `bind`, each with its named last error. That a set
  runtime runs a plan's UDFs is the welded test `test_plan_result_udfs`.

`exports_exact` makes the names above the whole dynamic symbol table.
The C owners in the library's closure (async, async_api, compression, crypto,
fs, http_core, libc, metrics, objectstore, parquet_codec, scan_source) have
their C archives linked statically into `libkomira.so` and `libkomira.dylib`,
so each is one file; the version script keeps the owners' symbols out of the
ABI. The check `libkomira_single_file_test` holds `[mojo_host_dist]` to one
file whose `DT_NEEDED` entries are glibc or the Mojo runtime.
db_sqlite's C (SQLite, `//third_party/sqlite:sqlite3`, every symbol renamed
`komira_sqlite3_*`) is not an owner: no package ships
`komira_db_sqlite_native`, and db_sqlite sets `native_static`, so its
archive is linked into libkomira the same way.
The plan driver also refuses a `plan_len` of 64 MiB plus one and of
`UINT64_MAX` (-5, nothing written), and accepts exactly 64 MiB as a length;
`gate_parquet_schema` passes a path that is not valid UTF-8 and requires -3.

Like every Mojo library, `libkomira` has `DT_NEEDED libKGENCompilerRTShared.so`
and finds the Mojo runtime in `lib/` beside it
(see "C-ABI shared libraries" in `tools/build/mojo/README.md`).

## What the library links and weighs

The table is the output of `komira//tools/build/package/libkomira:libkomira_elf_report`
(linux-x86_64). One build action runs `so_report`
(`tools/build/native/so_report.zig`, tested in `so_report_test.zig`) on the built
`libkomira.so` and on the Mojo runtime libraries of
the platform row's `runtime_libs`, and writes the table below; nothing is
read by hand. It is a record of the library as it is now that `so` depends on
`sdk_exec` (a session holds an engine), not a gate: the gates above and `libkomira_install` hold the
exports, that no owner library is mapped, a version of at least 1000 and that every library is
mapped from the prefix. Each `RUNPATH` or `RPATH` entry is one backticked
item; an entry holding colons is one string the loader splits itself. The `RPATH` values of
the Mojo runtime libraries are the vendor's own.

| file | role | size (bytes) | SONAME | RUNPATH | RPATH | highest GLIBC | highest GLIBCXX | highest CXXABI |
|---|---|---|---|---|---|---|---|---|
| `libkomira.so` | target | 31977808 | `libkomira.so` | `$ORIGIN/lib:$ORIGIN` | none | `GLIBC_2.34` | none | none |
| `libAsyncRTRuntimeGlobals.so` | runtime | 685176 | `libAsyncRTRuntimeGlobals.so` | none | `$ORIGIN:$ORIGIN/../lib:$ORIGIN/../_solib_k8/_USupport:$ORIGIN/libAsyncRTRuntimeGlobals.so.runfiles/_main/_solib_k8/_USupport` | `GLIBC_2.35` | `GLIBCXX_3.4.29` | `CXXABI_1.3.9` |
| `libKGENCompilerRTShared.so` | runtime | 1267976 | `libKGENCompilerRTShared.so` | none | `$ORIGIN:$ORIGIN/../lib:$ORIGIN/../_solib_k8/_USupport:$ORIGIN/libKGENCompilerRTShared.so.runfiles/_main/_solib_k8/_USupport:$ORIGIN/../_solib_k8/_UAsyncRT:$ORIGIN/libKGENCompilerRTShared.so.runfiles/_main/_solib_k8/_UAsyncRT` | `GLIBC_2.34` | `GLIBCXX_3.4.30` | `CXXABI_1.3.11` |
| `libMSupportGlobals.so` | runtime | 49296 | `libMSupportGlobals.so` | none | `$ORIGIN:$ORIGIN/../lib` | `GLIBC_2.34` | `GLIBCXX_3.4.14` | `CXXABI_1.3.11` |
| `libgcc_s.so.1` | runtime | 902392 | `libgcc_s.so.1` | none | `$ORIGIN/.` | `GLIBC_2.14` | none | none |
| `libstdc++.so.6` | runtime | 21186008 | `libstdc++.so.6` | none | `$ORIGIN/.` | `GLIBC_2.17` | none | none |

| file | DT_NEEDED, in order |
|---|---|
| `libkomira.so` | `libKGENCompilerRTShared.so`, `libm.so.6`, `libpthread.so.0`, `libc.so.6`, `ld-linux-x86-64.so.2` |
| `libAsyncRTRuntimeGlobals.so` | `libm.so.6`, `libstdc++.so.6`, `libMSupportGlobals.so`, `libgcc_s.so.1`, `libc.so.6`, `ld-linux-x86-64.so.2` |
| `libKGENCompilerRTShared.so` | `libm.so.6`, `libstdc++.so.6`, `libMSupportGlobals.so`, `libAsyncRTRuntimeGlobals.so`, `libgcc_s.so.1`, `libc.so.6`, `ld-linux-x86-64.so.2` |
| `libMSupportGlobals.so` | `libm.so.6`, `libstdc++.so.6`, `libgcc_s.so.1`, `libc.so.6` |
| `libgcc_s.so.1` | `libc.so.6`, `ld-linux-x86-64.so.2` |
| `libstdc++.so.6` | `libm.so.6`, `libdl.so.2`, `libc.so.6`, `ld-linux-x86-64.so.2`, `libgcc_s.so.1` |

| library | role | reached from the target | target's undefined symbols it defines |
|---|---|---|---|
| `libAsyncRTRuntimeGlobals.so` | runtime | needed (through another library) | 0 |
| `libKGENCompilerRTShared.so` | runtime | needed (direct) | 6 |
| `libMSupportGlobals.so` | runtime | needed (through another library) | 0 |
| `libgcc_s.so.1` | runtime | needed (through another library) | 0 |
| `libstdc++.so.6` | runtime | needed (through another library) | 0 |

Owners needed: 0 of 0 (0 bytes); declared only: 0.

Wheel tag: `manylinux_2_34` (highest GLIBC of the target and the owners: `GLIBC_2.34`).

Reading it:

- **Owners.** The C of every owner is linked into `libkomira.so`; no owner is a
  `DT_NEEDED` entry or a separate file of the library. The owners' own
  `native_shared_library` targets still exist and ship in their own conda packages.
- **glibc floor.** The highest `GLIBC_` version of libkomira is
  2.34, so `manylinux_2_34` is honest for the files the package
  carries. No `GLIBCXX_` or `CXXABI_` version is needed by them. The Python wheel also
  carries the Mojo runtime libraries (through `[dist]`); `libAsyncRTRuntimeGlobals.so`
  needs `GLIBC_2.35`, one above that floor, `libKGENCompilerRTShared.so` and
  `libLLVMSupport.so` need `GLIBCXX_3.4.30`, and `libLLVMSupport.so` needs
  `CXXABI_1.3.13`, so the wheel is tagged `manylinux_2_35` and a host
  needs at least glibc 2.35 (see `docs/design/mojo_runtime_pypi_vs_conda.md`).
- **Mojo runtime.** libkomira is `DT_NEEDED` on `libKGENCompilerRTShared.so` only; that
  library in turn needs `libMSupportGlobals.so` and `libAsyncRTRuntimeGlobals.so`, the
  other two of the three, and those need `libstdc++.so.6` and `libgcc_s.so.1`. Each
  carries its own `RPATH` that includes `$ORIGIN`, so the three are found beside one
  another; libkomira finds them through its `RUNPATH` entry `$ORIGIN/lib`. The `[dist]`
  directory of this target holds them in `lib/`, and the Python
  wheel copies it whole; the C++ libraries are not in it, the host provides them.

The `libkomira_install` check loads libkomira from an empty prefix with `RTLD_NOW`
and the probe calls `komira_abi_version`; every library the loader mapped came from the
prefix's `lib/`, and no owner library is mapped: `libKGENCompilerRTShared.so`, and the runtime's
own dependencies of it (`libAsyncRTRuntimeGlobals.so`, `libMSupportGlobals.so`,
`libgcc_s.so.1`, `libstdc++.so.6`).

### The CPU-level variants

`:libkomira_x86_64_v2` and `:libkomira_x86_64_v3` are the same library linked once per
level of the linux-x86_64 row's `isa_variants` (`tools/build/platforms/table.bzl`;
`docs/design/isa_variants.md`), and
`komira//tools/build/package/libkomira:libkomira_elf_report_x86_64_v2` and
`:libkomira_elf_report_x86_64_v3` write the table above for each. They differ from it
only in the `libkomira.so` row; the runtime rows are the same files:

| variant | size of `libkomira.so` (bytes) | RUNPATH | highest GLIBC |
|---|---|---|---|
| `x86-64-v2` (the floor) | 32077328 | `$ORIGIN/lib:$ORIGIN` | `GLIBC_2.34` |
| `x86-64-v3` | 31967568 | `$ORIGIN/lib:$ORIGIN:$ORIGIN/../../lib` | `GLIBC_2.34` |

x86-64-v3 is built with the toolchain and CPU of `:libkomira` (the row's `target_cpu`);
the extra `$ORIGIN/../../lib` finds the one `lib/` of the variants directory from
`variants/x86-64-v3/`. A second level adds one more `libkomira.so` to a native directory, about
30.5 MiB (derived from the table: 31967568 bytes is 30.49 MiB); the runtime is shared.

## The header and the golden

`abi/komira.tsv` is the golden of the ABI: the version (1.18), one row per export
with its return type, argument types and the version that added it, and one row
per status code, limit and credential kind, field and scope (`constant`). `komira_abi_golden` checks it on every
build against the `@export abi("C")` functions of `_c_abi.mojo` (names, return and
argument types) and against `status.mojo` (the constants and their values), and
writes `komira.h` from it:

```sh
./buck2 build komira//src/so:komira_abi      # komira.h, only if the golden is exact
```

An export added to `_c_abi.mojo` without a row, a row without an export, a changed
type and a changed or added constant all fail that target, naming the finding. The
header spells the opaque context `komira_handle`, strings `const char *`, the
plan bytes `const uint8_t *` and the stream `struct ArrowArrayStream *`;
`_c_abi.mojo` declares `Handle`, `CStr`, `ConstBytes` and `ArrowStream` for them.
Because a row takes `ArrowStream`, the header also defines `ArrowSchema`,
`ArrowArray` and `ArrowArrayStream` as the Arrow C Data and C Stream interfaces
do, inside the specification's own `ARROW_C_DATA_INTERFACE` and
`ARROW_C_STREAM_INTERFACE` guards, so it can be included beside Arrow's own
headers. The golden does not check that its version was raised when
a row changed: that compares with the previous release.

`tests/c/abi_driver.c` is a C program that includes `komira.h` and nothing of
ours. It opens `./libkomira.so`, binds each function of the header to a pointer
declared with the header's own prototype, and checks the version in the header
against `komira_abi_version()`, the status codes, the input bound
(`KOMIRA_MAX_INPUT_BYTES` plus one is -5), and the last-error round trip (NULL
context, NULL `out_len`, an engine refusal, a buffer one byte short, an exact
buffer), the last error's step and code (`komira_last_error_step`,
`komira_last_error_code`) after a parse error, a bind refusal, an execute
refusal, a refusal with no code, a missing Parquet file (step bind, no code), a
text that is not UTF-8 (step none) and a success, with the two-call protocol and
the NULL rules of the code call; it passes `komira_arrow_binding` a missing file and
`two_columns.parquet` (each -3 at step bind, the second with the not-an-Arrow-IPC-file message
word for word), a NULL path (-2) and a NULL context (-1), and `komira_orc_binding` the same (each -3 at
step bind with code `SQL_BIND_ERROR`, the second with the footer message naming the path); and it defines a credential with the
header's constants, where one sealed without its secret is -3 with the named error. It runs SQL through
`komira_sql_stream` and reads each answer through the header's structs as an
Arrow consumer does (the schema, every chunk, the stream released before its
chunks are read): `count(*)` over `tests/fixtures/two_columns.parquet`, staged
beside it (0, a BIGINT never NULL); that file's two columns with no row; a
three-row Parquet file it writes with `COPY` from a CSV file under
`$TEST_TMPDIR` (`Count` 3), registers and filters; a NULL `ctx`, `sql` or
`out`, a parse error, an unknown table and a text that is not UTF-8, each
leaving `*out` byte for byte as written and followed by a good query on the
same context; a text of exactly `KOMIRA_MAX_INPUT_BYTES` bytes that runs and
one of a byte more that is -5; and a stream read whole after its context was
freed. Then it creates contexts with `komira_ctx_new_with_options`: under a
budget of one byte (with one worker, and with the host's count) a `sum` over
the three-row file is -3 with the sink's denial naming `budget 1` at step
`execute`, `*out` untouched and the context still answering; the same `sum`
answers with 0 and 0 and with one worker; and a negative worker count or
budget (-1, `INT64_MIN`) is NULL. It also registers files it writes under `$TEST_TMPDIR` with
`komira_register_csv` (a file with a header, a `|` file and one with
`all_varchar`) and `komira_register_json`, and holds each query by name to the
rows it wrote; a file registered with no header answers under the names
`column0`, `column1`; a taken name, an empty one, a missing file and the
NULL cases are refused with their named last error, and the tables first
registered keep answering. `komira_csv_binding_with_skip` answers the binding
of a file with a note line above its header at skip 1 through the two-call
protocol, and refuses a negative skip and one past the last line at step
`bind` with no length written. Under a run handle: NULL `run`, `done` and `total` are -2 with nothing
written; a fresh handle reads 0 of 0; a run nobody cancels answers and reads
done equal to total, and a second run given the handle doubles both; a handle
cancelled before the call (twice) refuses the run with -6, `*out` untouched
and the `QUERY_CANCELLED` last error word for word, counting its segments and
finishing none; a bind error under it stays -3; the context answers after. A
second thread then runs a query while this one reads its progress until the
run returns: every reading has done at most total and none is below the one
before, and the reading after the run is done equal to total. Last, this
thread cancels a run in flight on a second thread: the answer (the cancel came
after the run's last check) or -6 with `*out` untouched and a
`QUERY_CANCELLED` last error, and the context answers after either; no check
depends on how long the run takes.
It binds tables with `komira_bind_source` and with `komira_add_sql_binding`,
every case through each (the cases are in `tests/c/binding_cases.h`, which it
includes), each source a `WireBoundSource`
it encodes by hand: the no-row fixture's `count(*)` is 0, binding the same name
to the three-row file replaces it (3, and its rows by name), and binding the
fixture again answers 0; a NULL `ctx` is -1, a NULL `name` or `source` -2, a
length of 64 MiB plus one or `UINT64_MAX` -5, and each -3 (scope 2, an empty
name, a one-byte source, a zero-length source, a missing file, a name that is
not UTF-8) has its named last error, step and code and leaves the earlier table
answering; a good call after them leaves no error.
It reads a bound table back with `komira_bound_source`: a local binding answers
its file's path in bytes that carry no `bound_source`, the two-call protocol
gives -4 and the length at zero capacity and one byte short, a name nothing
bound and a registered CSV table are -3 with their named errors, step `bind`
and codes, and the NULL cases are -1 and -2.
It runs plans through `komira_plan_stream` (the cases are in `tests/c/plan_cases.h`,
which it includes), each a `WirePlanEnvelope` it encodes by hand (a scan of a Parquet file, the schema bytes
`komira_parquet_schema` answers spliced in), on a second context with no table
registered: the three-row file's scan answers what `SELECT k FROM three`
answers on the first (names, formats, flags, rows and values), and so does the
no-row fixture's against `SELECT i64, s FROM two`; SQL text as plan bytes,
garbage, an envelope of version 3 and exactly 64 MiB of garbage are -3 at
`decode`, a scan of a missing file is -3 at `lower` naming the file, a NULL
`plan` or `out` is -2, and a `plan_len` of 64 MiB plus one and `UINT64_MAX` are
-5 with a 3-byte buffer unread, each leaving `*out` as written and followed by
a good plan on the same context; a NULL `ctx` is -1; and a plan's stream is read
whole after its context was freed. It runs that plan through
`komira_plan_stream_run` too (the cases are in `tests/c/plan_run_cases.h`), the
run-handle cases above through the plan door: NULL `ctx` -1, NULL `plan`, `run`
or `out` -2 with the named last error and a `plan_len` over the bound -5, each
counting nothing; a run nobody cancels answers what `komira_plan_stream`
answers (the three-row file and the no-row fixture) with done equal to total,
and a second run doubles both; a handle cancelled before the call is -6 with the
`QUERY_CANCELLED` last error word for word, step `execute` and `*out`
untouched; under it, bytes that are not a plan stay -3 at `decode` and a
missing file -3 at `lower`, counting nothing; a second thread's run in flight
is read with rising readings; a cancel while it is in flight gives the answer
or -6, and the context answers after either. And it is a producer of Arrow C streams, in
C, whose callbacks count the library's releases: a stream of two chunks
registered with `komira_register_arrow_stream` answers a sort, filters, an
aggregate and a join with a registered CSV file after the producer overwrote
and freed its buffers, with the stream, its schema and each chunk released
once; a stream of no chunk keeps its schema; a second registration replaces
a table (a CSV one too) and `komira_register_csv` refuses a name it holds; a
failing `get_schema`, a failing `get_next` after one chunk and a Null-type
column are refused word for word with the stream released once and the table
under the name kept; an empty or NULL name and a NULL context release the
stream without reading it. It is built by zig cc and run against the
published library:

```sh
./buck2 build komira//src/so:c_abi_check     # exit 0 of the driver, or red
```

The header is not part of the library's conda package yet; that waits on the
packaging change that lists it.

## What an abort does to the host

A raise inside the library is a value: every export catches it and returns a
status (`KOMIRA_ERR_ENGINE` with the message as the last error), and no raise
crosses the boundary. An `abort()`, a failed `debug_assert`, a fault, stack
exhaustion or an out-of-memory kill is not a value. Mojo has no unwinding, so
nothing in the library can turn one into a status: it ends the host process
(the Python interpreter, the Node process) at once. The library installs no
signal handler and never `longjmp`s: a handler that jumped back into the export
would leave other engine threads holding locks over half-written state, skip
Mojo destructors, and replace the host's own handler (Python's `faulthandler`,
Node's).

What the library does instead is refuse, before running, every input known to
reach one, so that it comes back as a status:

- A statement nested more than 100 levels deep (parentheses, prefix operators,
  function calls, `CASE`, subqueries, derived tables; `src/sql/README.md` lists
  what counts as a level) is `parse: SQL syntax error: the statement nests
  deeper than 100 levels at line <L>, column <C>`, where the text stopped
  parsing. The parser recursed once per level on the
  caller's stack, so a deep enough text exhausted it.
- `lpad`, `rpad` and `repeat` whose value for one row would be over 64 MiB
  (`STRING_FN_N_REPEAT_MAX_BYTES`) are refused by name before anything is
  allocated.
- libz, which the codec packages open by soname at first use in an
  initializer that cannot raise, is opened first by a probe that can, at the
  start of every call that can reach a codec (the Parquet, CSV
  and JSON register and describe calls, `komira_sql_stream`,
  `komira_sql_stream_run`, `komira_plan_stream` and `komira_plan_stream_run`;
  `komira_register_arrow_stream` reads no file and is not probed). A missing library is `compression: cannot load
  <soname>: <the loader's error>`, not an abort in the middle of a query.
  zstd and lz4 are not opened at all: their C libraries are linked into
  libkomira (`//third_party/zstd`, `//third_party/lz4`, every symbol renamed
  `komira_zstd_*` and `komira_lz4_*`), so a host without libzstd or liblz4,
  such as macOS, reads and writes zstd and lz4 Parquet.

`tests/c/abort_driver.c` sends each of these inputs from a C host, on its main
thread, and requires the status and the reason as the last error, `*out`
untouched, and a good query on the same context afterwards. Each form nested to
exactly the limit still runs, except nested scalar subqueries, which the
optimizer refuses by name:

```sh
./buck2 build komira//src/so:abort_check     # exit 0 of the driver, or red
```

What is left ends the host process, and the bindings say so. The library is
built at the compiler's default assert level (`safe`): the `debug_assert`s
declared `assert_mode="safe"` are kept and abort when they fail. The rest of the
abort sites in the library's closure and the inputs still known to end the
process are listed, each with why, in §8 of
[docs/design/libkomira_run_abi.md](https://github.com/komira-ai/komira/blob/main/docs/design/libkomira_run_abi.md).

## Not done

No release-over-release version check and no packaged header yet; the session
holds an engine, and `komira_sql_stream` runs SQL on it (cancelled and
watched through a run handle with `komira_sql_stream_run`) and
`komira_plan_stream` a plan (and `komira_plan_stream_run` under a run handle), and writes it to a file when its envelope carries a
write target; an envelope with UDFs runs when the session holds a UDF runtime
(`komira_udf_runtime_set`), for the scalar and `map_batches_column` UDFs in a
projection, and is refused by name when it holds none; no session
options beyond the worker count and the memory budget (no spill directory); the one language binding is the Node addon ([`node/`](https://github.com/komira-ai/komira/blob/main/node/README.md)).
The calls that run a query, ported from the earlier SDK, their result as an Arrow
C stream, and the abort-prone paths the library does not refuse yet are described in
[docs/design/libkomira_run_abi.md](https://github.com/komira-ai/komira/blob/main/docs/design/libkomira_run_abi.md).

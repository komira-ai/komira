# sdk_exec

The engine-execution layer of the SDK: twelve modules, ten leaves that need
nothing from the rest of the package except each other, and the plan gates
(`plan_validation_gate`, `parquet_glob_options`), which build on `sdk`;
and the engine context with its SQL door and its plan door (`engine_*` below).
The context runs a SQL query, or a logical plan built without SQL, from text to
record batches:

- over Parquet files;
- over CSV files named by `read_csv` (plain or `.gz`, `.zst`, `.lz4`);
- over local Iceberg tables (`iceberg_scan`, or a table registered from a
  catalog).

Around the context:

- `arrow_result` readies those batches for the Arrow C stream.
- `COPY ... TO` writes a query's result to a local Parquet, CSV or
  newline-delimited JSON file, or with `PARTITION_BY` to a Hive-partitioned
  directory of Parquet or CSV files, and `run_plan_write` writes the result of
  a plan built without SQL to one file or, when its `WriteTarget` carries
  partition columns, to such a directory, the same way.

Views, other writes, the plan cache and the plan gates' call sites are not wired
into the context yet.

| module | does |
|---|---|
| `sink_variant_tags` | the 16 `SINK_VARIANT_FILE_*` arm-lookup tags (`UInt8`), with no imports, so a module that needs only the integers does not pull in the write stack |
| `plan_compile_cache` | the two-layer plan-compile cache (`PlanCompileCache`): Layer 1 keyed by the plan's structural hash, Layer 2 keyed by `compose_full_cache_key` (structural hash, log2-bucketed cardinality fingerprint from `compute_stats_hash`, and a per-sink-kind salt that excludes the output path); capped at `RESOLVED_CACHE_CAP` entries with LRU eviction that skips pinned entries and raises when every entry is pinned |
| `plan_validation_routes` | the ledger of terminal execution routes and what the plan validation gate does about each (`COVERED`, `WIRED_UNPROVEN`, `UNCOVERED`, test harness); `route_index_for_entry` looks an entry token up and `ledger_self_check` refuses a contradictory ledger |
| `plan_validation_gate` | the dev-flag gate over `validate_plan`: `plan_validation_outcome` returns what the gate did for a plan at a ledger entry (`VALIDATED`, `NOT_VALIDATED` naming the first plan tag the validator does not model, or `FAILED` with the validator's finding) and raises on an entry the ledger does not name; `validate_plan_at_entry` prints one line and raises only on `FAILED`; `assert_plan_integrity`; `plan_tag_name`; `plan_validation_enabled(armed)` takes the caller's switch, default off, and reads no environment variable |
| `parquet_glob_options` | `to_glob_options`: `ParquetReadOptions` to the discovery layer's `GlobDiscoveryOptions` (the empty-match policy) |
| `scan_binding_gate_wiring` | runs the scan-binding epoch gate at a route against the caller's resolver (`check_scan_bindings_at_entry`, or `..._unbound` for a caller with no registry) and raises on an entry token the ledger does not name |
| `post_rewrite_gate` | `plan_values_are_admissible` and `check_values_after_rewrite`: a rewrite may not introduce a literal the plan wire value check refuses, judged as a difference between the plan the optimizer was handed and the plan it produced |
| `paginated_result` | `PaginatedResult` (the value a caller holds) and `PaginatedState` (the context-side pre-chunked result, cursor and cache pin) for a result that is materialized eagerly and handed out in pages, and the cap on open results |
| `view_handle` | `ViewHandle`: a registered view's name plus a generation, with no context back-reference, so a re-registered name invalidates old handles |
| `materialized_view_handle` | `MaterializedViewHandle`: the same shape for a view whose result is stored |
| `secret_capability` | `SecretCapability`: the handle a plan holds for a secret-bearing node, carrying only the node id (never the value, never the secret ref); `open_connection_for` lifts the plan's `SecretBindings` into a `SecretRegistry` over the supplied store and reveals that node's secret to a `CredentialConsumer` inside the call, on the caller's reactor (it starts no runtime), so the value never escapes |
| `session_stats` | `SessionStats`: a plain snapshot of the worker counts |

### The engine context and `run_sql`

Import each module by name. The context is a small state struct; what it can
do is a free function in a module of its own.

| module | does |
|---|---|
| `engine_options` | `EngineOptions`: `worker_count` and `memory_budget_bytes`, each `Optional` (absent means the host profile's own value), and `spill_directory` (`Optional`; absent means no spill). Values the caller fills from its flags; no environment variable is read |
| `engine_context` | `EngineContext(options)`: probes the host once, applies the options over the profile, starts the worker runtime. Holds the catalog, the registered tables, `footers` (a `ParquetFooters`), `host_profile`, `runtime`, `spill_directory` and `statements_parsed` (how many SQL statements `run_sql` has started to parse on it). A count or budget below 1, and an empty spill directory, are refused with `ENGINE_OPTIONS_INVALID`. `begin_query` drops the footer cache |
| `engine_catalog` | `register_parquet(ctx, name, path)`: the table's schema is its file's footer |
| `engine_iceberg` | `register_iceberg_table(ctx, name, catalog, namespace, table, allow_moved_paths)`: builds the `BlockingRuntime` of the call (so it raises `NestedRuntimeError` on a thread that drives a runtime) and asks an `iceberg_catalog.IcebergCatalog`, on that runtime's reactor, where the table's current `metadata.json` is (a bare local path or a `file:///` URI; any other scheme is `ICEBERG_PATH_UNSUPPORTED`), reads the table's columns and current snapshot from it and registers it as `name` (not in `ctx.tables`, which lists Parquet tables) |
| `engine_lower` | `lowering_inputs` (the facts of each scan, from `ctx.footers`, in the cutter's scan order; a registered table's scan is checked against its registered schema; a scan of an S3 or GCS bucket or an Azure container has no facts, since `ctx.footers` reads the local file system only; an Iceberg scan is planned by `iceberg_scan.scan_planner.plan_iceberg_scan`, which reads its manifests, prunes by the pushed filter and matches the delete files) and `lower_for_context` |
| `engine_execute` | `run_lowered_plan_with(ctx, lowered, opener)`: first, before anything of the run is set up, `physical_plan.result_root.check_result_root` refuses a result segment that is not in the plan or is not its only root (`PHYSICAL_PLAN_RESULT_NOT_ROOT`), and `run_plan`'s `check_plan` then refuses a segment whose sink triple the executor does not serve (`PHYSICAL_PLAN_SINK_UNSERVED`), so a plan built by hand with either fault runs no segment; then a `RealBuilder` over a per-run metadata cache (keyed per file system) and expression pool, reading a Parquet scan of a bucket through the file system the `ScanFsOpener` opens on it (`objectstore_s3.S3ScanFs` for S3, `objectstore_gcs.GcsScanFs` for GCS, `azure_blob.AzureScanFs` for Azure; one opener, so one remote store kind, per run), the segment pool sized from the memory budget, the context's spill directory (when it has one) on the builder, each in-memory source of the plan (`params.batches`) as one resident batch in plan order, the aggregation, sort, top-n, window and partition top-n sink data (`params.agg`, `params.sort`, `params.topn`, `params.window`, `params.partition_topn`) in plan order, `run_plan` on `ctx.runtime` with the host profile's thread count; returns the result segment's batch. `run_lowered_plan(ctx, lowered)` is that with `LocalOnlyScanFs`, which refuses a scan of a bucket with `SCAN_FS_UNSERVED`. `run_lowered_plan_with(ctx, lowered, opener, control)` runs under a `RunControl`: `run_plan` polls a clone of its token and counts the plan's segments into its progress; without one the run's token is its own and nothing cancels it |
| `engine_write` | `write_copy_result(batch, dest, fmt, codec, dialect)`: the result batch as a file at the local path `dest` in the format `fmt` (a CSV file in the `csv.csv_write_dialect.CsvWriteDialect` `dialect`, DuckDB's defaults when it is left out), through `fs.atomic_write.write_file_atomic` (all or nothing), returning the rows written; `write_parquet_result(batch, dest, codec)` and `write_text_result(batch, dest, fmt, codec, dialect)` (CSV or JSON), which it calls; `check_copy_columns(batch, dest, fmt, dialect)`, the refusals of a result's columns before anything is written; `count_result(rows)`, the one-row BIGINT `Count` batch a COPY answers; `check_copy_target(dest, fmt, codec)`, the refusals of a URL and of lz4 for CSV or JSON |
| `engine_write_partitioned` | `write_partitioned_result(batch, dest, fmt, codec, partition_by, dialect)`: a `COPY ... (PARTITION_BY (...))` result as DuckDB writes it, one `<column>=<value>` directory level per partition column and one `data_0.<ext>` file per distinct combination (`partition_file_name`), written with `engine_write`'s `write_copy_result` (a CSV file in `dialect`), returning the rows written; `check_partitioned_target(dest, partition_by)`, the refusals of a target that is a file or a directory holding anything (`COPY_TARGET_EXISTS`) and of a missing parent directory (`STORAGE_NOT_FOUND`); `partition_value_segment(value)`, a value's escaped directory text |
| `engine_write_text` | `encode_csv(batch, dialect)` and `encode_ndjson(batch)`: the bytes DuckDB's COPY writes for a result as CSV (in `dialect`, DuckDB's defaults when it is left out) and as newline-delimited JSON; `formatted_timestamp(type)`, the timestamp types TIMESTAMPFORMAT applies to; `compress_text(bytes, codec)`, the whole file as gzip or zstd; `text_writable(type)`; and the cell texts they are made of, `csv_double_text`, `json_double_text`, `date_text`, `decimal_text` |
| `engine_plan` | `run_plan(ctx, plan) -> SqlOutcome`: a logical plan that is already built (decoded from a `WirePlanEnvelope` by `plan_wire.plan_from_bytes`, or built in Mojo) optimized, lowered and run, with no SQL front end: the module imports none of `sql`'s tokenizer, parser, binder or front end, and a scan leaf carries its own source, so no table need be registered. `run_plan_batch(ctx, plan, opener, step)` is those three steps, which `run_sql` runs after it binds, so both doors share one route from the optimizer down. `run_plan_write(ctx, plan, target)` (and `run_plan_write(ctx, plan, target, opener)`) is the plan door's `COPY <plan> TO <target>`: it refuses the destination as `COPY ... TO` does, at step `bind` and before the plan runs or a file is touched (`STORAGE_URL_REFUSED` for a path with `://`, `COPY_COMPRESSION_UNSUPPORTED` for CSV or JSON with lz4), runs the plan's three steps, writes the result with `engine_write`'s `write_copy_result` and answers `count_result(rows)`, the one-row BIGINT `Count`; the bytes of the file are the ones `run_sql` writes for the same rows. A target with `partition_by` is also checked by `check_partitioned_target` at `bind` and written by `write_partitioned_result`, the tree `COPY ... (PARTITION_BY (...))` writes. `optimize_for_run(plan)` is `optimize` (refusing a plan that needs a scalar subquery executed first, `OPTIMIZE_UNRESOLVED_SCALAR`) and then `plan_cse_eliminate`, which holds each subtree the plan repeats once (a CTE read twice, two equal UNION ALL branches) so lowering cuts it once and every reference reads it (`lowering.cut_shared`). Nothing raises: `SqlOutcome.refusal` holds the step (`optimize`, `lower`, `execute`) and that step's own message. `run_plan_with(ctx, plan, opener)` runs with the opener a scan of a bucket is read through. `run_plan_with(ctx, plan, opener, control)` and `run_plan_write(ctx, plan, target, opener, control)` run under a `RunControl`, as `run_sql`'s form does: a cancel stops the plan's run at its next check, refused at step `execute`; optimize, lower, a write's destination check and its write are not polled. `run_plan`, `run_plan_with`, `run_plan_write`, `run_plan_batch` and `run_lowered_plan_with` each have an overload that takes `udfs: ArcPointer[UdfBinding]` (`udf_host.runtime`), the plan's UDFs admitted on a runtime, alone or after a `control`: lowering gets the `UdfRef` list through `lower_for_context(plan, ctx, udfs)` and the run gives the binding to the builder, so an `OP_UDF_APPLY` calls them; the overloads without it lower a plan with no UDF list, and a plan that calls one is refused at `lower`. `SqlOutcome`, `SqlRefusal` and those step names (`bind` among them) are defined here |
| `engine_plan_sink` | `run_plan_into_sink(ctx, plan, sink, opener, control, rows_per_batch) -> SqlOutcome`: the plan door's write into a `scan_source.sink.Sink` that is not a file (the SQLite table sink, `db_source_sqlite.SqliteTableSink`). It runs the plan as `run_plan_write` does (`run_plan_batch`), then `init_sink` with the answer's schema, `accept_batch` once per slice of at most `rows_per_batch` rows in order, and `finish`, and answers `count_result(rows)`, the one-row BIGINT `Count`. The engine is not streamed: the whole answer is one batch before the first slice, as for a file write. A cancel on `control` is looked for before each slice and refuses at step `execute` with `pipeline_exec`'s cancelled error carrying the control's reason, as a cancel inside the plan's run does; one that comes after the last slice leaves the write standing. The sink is owned by the call and dropped before it returns, so a refused or cancelled write of an all-or-nothing sink is rolled back first. A sink's own refusal is step `execute` with its message unchanged. Nothing raises |
| `engine_sql` | `run_sql(ctx, text) -> SqlOutcome`: tokenize and parse, `bind_statement`, then `engine_plan`'s steps (`optimize_for_run`, lower, run), and for a `COPY ... TO` write the file and answer `Count`. Each call adds one to `ctx.statements_parsed` as it starts to parse, so a caller can tell that a run went through the SQL front end. Nothing raises: `SqlOutcome.refusal` holds the step (`parse`, `bind`, `optimize`, `lower`, `execute`), that step's own message, and for `parse` the `SqlPosition` (line and column, from 1) where the text stopped parsing (`SqlRefusal.position`, `None` for every other step and for `run_plan`); `engine_plan`'s `SqlOutcome`, `SqlRefusal`, `OPTIMIZE_UNRESOLVED_SCALAR` and step names are named here too. `run_sql_with(ctx, text, opener)` runs with the opener a scan of a bucket is read through. `run_sql(ctx, text, control)` and `run_sql_with(ctx, text, opener, control)` run under a `RunControl`: a cancel stops the plan's run at its next check and is refused at step `execute` with `pipeline_exec`'s cancelled error; parse, bind, optimize, lower and a COPY's write are not polled |
| `run_control` | `RunControl`: a cancel token and a segment progress counter (`pipeline_exec.run_progress.RunProgress`) behind a shared handle (`share()`). `cancel()` is one-way and may come from several threads at once: the first call claims the token through an atomic cell and cancels it with `RUN_CANCEL_REASON` (`the caller cancelled the run`), every later one does nothing. `snapshot()` reads the progress (`done` at most `total`); `token()` and `progress()` are what a run is handed |
| `arrow_result` | `arrow_result(outcome) -> ArrowResult`: the batches of a `SqlOutcome` and their schema, each batch's selection mask applied, checked to cross the Arrow C Stream Interface whole (`arrow_ipc.c_data_stream_check`). Raises with the step and message of a refusal, for an outcome with no batch, and naming a column the export cannot carry |

**Iceberg tables.** `SELECT ... FROM iceberg_scan('<path>' [, allow_moved_paths
= true] [, snapshot_from_id = <n>])` reads an Iceberg table on the local file
system; `<path>` is a `*.metadata.json` file or a table directory whose
`metadata/version-hint.text` names the version (`ICEBERG_TABLE_VERSION_UNKNOWN`
when there is none). `register_iceberg_table` does the same for a table a
catalog resolves, after which SQL says `SELECT ... FROM <name>`. The snapshot is
fixed when the relation is bound (the current one, or `snapshot_from_id`;
`ICEBERG_SNAPSHOT_NOT_FOUND` for an id the table lacks). The manifests are read
when the plan is lowered, and a scan refuses by name what the reader lacks
(format version 3, a delete form such as a deletion vector, an ORC data file, a
type with no Arrow mapping, a path off the local file system). Every other
option of DuckDB's `iceberg_scan` is refused at `parse` by name.

A table with no snapshot yet, registered from its metadata file; a directory
with no `metadata/version-hint.text` is refused at `bind`:

```mojo module
from std.testing import assert_equal, assert_true
from std.tempfile import mkdtemp
from iceberg_catalog import StorageBasedCatalog
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_iceberg import register_iceberg_table
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_sql import run_sql


comptime METADATA: String = (
    '{"format-version": 2, "table-uuid": "7d3c2f6e-0000-4000-8000-000000000002",'
    ' "location": "file:///warehouse/db/orders", "last-sequence-number": 0,'
    ' "last-updated-ms": 1790000000000, "last-column-id": 1, "current-schema-id": 0,'
    ' "schemas": [{"type": "struct", "schema-id": 0, "fields": ['
    '{"id": 1, "name": "id", "required": true, "type": "long"}]}],'
    ' "default-spec-id": 0, "partition-specs": [{"spec-id": 0, "fields": []}],'
    ' "last-partition-id": 999, "default-sort-order-id": 0,'
    ' "sort-orders": [{"order-id": 0, "fields": []}], "properties": {},'
    ' "current-snapshot-id": -1, "snapshots": [], "snapshot-log": [], "metadata-log": []}'
)


def main() raises:
    var dir = mkdtemp(prefix="komira_iceberg_readme_")
    with open(dir + "/v1.metadata.json", "w") as f:
        f.write(METADATA)
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var catalog = StorageBasedCatalog()
    catalog.register("db", "orders", dir + "/v1.metadata.json")
    register_iceberg_table(ctx, "orders", catalog, "db", "orders")
    var outcome = run_sql(ctx, "SELECT id FROM orders WHERE id < 10")
    assert_true(outcome.ok())
    assert_equal(outcome.batches[0].schema.field_name(0), "id")
    assert_equal(outcome.batches[0].num_rows(), 0)

    var unhinted = run_sql(ctx, "SELECT * FROM iceberg_scan('" + dir + "')")
    assert_equal(unhinted.refusal.value().step, "bind")
    assert_true(unhinted.refusal.value().reason.startswith("ICEBERG_TABLE_VERSION_UNKNOWN: "))
```

**COPY ... TO a local Parquet, CSV or JSON file.** `COPY <table> TO '<path>'`
and `COPY (<query>) TO '<path>' (FORMAT <format>, COMPRESSION <codec>)` run
the query like any other and write its result. The statement answers what
DuckDB answers: one row, one BIGINT NOT NULL column `Count`, the rows written.

- The format comes from `FORMAT` (`parquet`, `csv`, `json`), or from the
  extension as DuckDB infers it (`sql.sql_copy_format`); a name with no
  format's extension is `COPY_FORMAT_NOT_INFERRED` at `parse`.
- Parquet `COMPRESSION` is snappy (the default), uncompressed, zstd (level
  3), gzip (level 6), or lz4 or lz4_raw (both LZ4_RAW in the footer). CSV and
  JSON are compressed whole: gzip (level 6) or zstd (level 3) from
  `COMPRESSION` or a `.gz` or `.zst` destination, uncompressed otherwise;
  lz4, which DuckDB does not write for them either, is
  `COPY_COMPRESSION_UNSUPPORTED` at `bind`.
- The write is all or nothing: a temporary `.<name>.<random>.tmp` in the
  destination's directory, synced and renamed over the destination, then the
  directory synced. A failure removes the temporary file and leaves the
  destination as it was, so `COPY (SELECT * FROM 'a.parquet') TO 'a.parquet'`
  is safe. An existing file is replaced, as DuckDB replaces it.
- The path is taken as written; a relative path resolves against the working
  directory. A missing directory is `STORAGE_NOT_FOUND` and is not created;
  any other failure (no space, a directory at the path, ...) is `STORAGE_IO`
  naming the step and the errno; both at `execute`. A destination URL
  (`s3://...`) is `STORAGE_URL_REFUSED` at `bind`.
- A Parquet file holds:
  - the result's column names in order;
  - a nullable column OPTIONAL and a NOT NULL one REQUIRED;
  - one row group per 122,880 rows;
  - DATE annotated DATE;
  - DECIMAL as FIXED_LEN_BYTE_ARRAY(16) with its precision and scale;
  - strings UTF8;
  - TINYINT, SMALLINT and the unsigned integers as INT32 (UBIGINT INT64) with
    the ConvertedType INT_8, INT_16, UINT_8, UINT_16, UINT_32 or UINT_64, as
    DuckDB writes them (an unsigned chunk carries no min or max, since its
    signed order is not the values' order);
  - a timestamp as INT64 with the LogicalType TIMESTAMP of its unit (MICROS,
    MILLIS, NANOS; TIMESTAMP_S is written as microseconds, as DuckDB writes
    it, and a seconds value whose microseconds do not fit in an INT64 is
    refused) and the ConvertedType TIMESTAMP_MICROS or TIMESTAMP_MILLIS where
    one exists;
  - no rows, only the schema, for an empty result.
- A timestamp is written isAdjustedToUTC (DuckDB reads it as TIMESTAMPTZ) only
  when its field carries a time zone, as one read from such a file does;
  komira's own timestamps carry none (a `TIMESTAMPTZ '...'` literal binds to
  zone-less UTC microseconds), so they are written zone-less.
- A column of a type the Parquet writer cannot annotate (TIME, INTERVAL,
  DURATION, DATE64, BLOB, nested) is `COPY_TYPE_UNSUPPORTED` at `execute`,
  before any file is touched.
- A CSV or JSON file holds the bytes DuckDB's COPY writes for the same rows
  (`engine_write_text`'s header has each rule).
  - CSV (with no CSV option): a header row, `,` between cells, `\n` after
    each line, NULL as an empty cell, a string quoted only when it is empty
    or holds `,`, `"` or a line break, DATE as `YYYY-MM-DD`, a timestamp as `YYYY-MM-DD HH:MM:SS`
    with the fraction of a second, trailing zeros removed, when it is not
    zero (`2015-09-04 12:30:45.12`), `+00` after a zoned one, and
    `infinity` / `-infinity` for INT64's extremes, DECIMAL exact, DOUBLE in
    its shortest digits.
  - JSON: one object per row in column order, NULL as `null`, DATE and
    timestamps as strings of the CSV text, DECIMAL as a number.
  - An empty result is the header row alone (CSV) or an empty file (JSON).
- A time, interval, duration, DATE64, BLOB or nested column in a CSV or JSON
  file is `COPY_TYPE_UNSUPPORTED`, and two columns of one name (which DuckDB renames)
  `COPY_DUPLICATE_COLUMN`, both at `execute` before any file is touched.
- A CSV file takes DuckDB's CSV options: DELIMITER (DELIM, SEP), QUOTE,
  ESCAPE, NULL (NULLSTR), HEADER false, DATEFORMAT (DATE_FORMAT) and
  TIMESTAMPFORMAT (TIMESTAMP_FORMAT), written as DuckDB writes them
  (`csv.csv_write_dialect`, `csv.csv_temporal_format`): a cell is quoted
  when it equals the NULL text or holds the delimiter, the quote or a line
  break, numbers and dates included. A value DuckDB refuses is
  `CSV_DIALECT_INVALID` with DuckDB's reason, and a delimiter of 2 to 4
  bytes or an empty one `CSV_DIALECT_UNSUPPORTED`, both at `parse`; a
  format is parsed when a column uses it, so a bad one, or `%n`, is refused
  at `execute` before any file is touched, as is TIMESTAMPFORMAT over a
  TIMESTAMP_MS or a zoned TIMESTAMP_S or _NS column
  (`COPY_TYPE_UNSUPPORTED`). Any other option, an option given twice and a
  CSV option on Parquet or JSON are refused by name at `parse`.
- `CREATE TABLE ... AS` writes into a catalog table, and no catalog is bound:
  it is refused with `STATEMENT_NOT_A_QUERY` at `bind`, naming the COPY that
  writes a file.

**COPY ... TO a Hive-partitioned directory.** `COPY (<query>) TO '<dir>'
(FORMAT parquet, PARTITION_BY (year, month))` writes the tree the pinned
DuckDB writes for the same statement (`engine_write_partitioned`):

```text
<dir>/year=2027/month=1/data_0.parquet
<dir>/year=2027/month=2/data_0.parquet
<dir>/year=2028/month=1/data_0.parquet
```

- One directory level per listed column, in the list's order; `PARTITION_BY
  year` names one column. Each file holds the rows of its combination in the
  result's order and every column but the partition columns. `FORMAT csv`
  writes `data_0.csv` (`.csv.gz`, `.csv.zst` when compressed) in the COPY's
  CSV options (DELIMITER, NULL, HEADER false, ...); `FORMAT json`
  is refused at `parse`, as DuckDB refuses it.
- A directory is `<column>=<value>`, both URL-escaped as DuckDB escapes them
  (every byte but ASCII letters, digits and `- _ . ~` as `%XX`); the value is
  its VARCHAR text, NULL is `__HIVE_DEFAULT_PARTITION__` and the empty string
  an empty value. A partition column is an integer, BOOLEAN, VARCHAR, DATE or
  DECIMAL; any other type is `COPY_TYPE_UNSUPPORTED` at `execute`, before
  anything is made.
- A listed column the result does not have, or a list covering every column,
  is a bind error; a name listed twice, an empty list and the option given
  twice are refused at `parse`. `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`,
  `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and
  `FILENAME_PATTERN` are refused by name at `parse`.
- The target must not exist (its parent must) or must be an empty directory: a
  file or a directory holding anything is `COPY_TARGET_EXISTS`, a missing
  parent `STORAGE_NOT_FOUND`, both at `bind` before the query runs. An empty
  result leaves the target an empty directory.
- The result is held in memory and grouped there, as a COPY to one file holds
  it. Each file is written all or nothing, but the tree is not one unit: a
  failure part way leaves the files written before it.
- A plan writes the same tree through `run_plan_write` when its
  `WriteTarget` carries `partition_by` (`WireWriteTarget.partition_by` on the
  wire): the target is checked at `bind` as above, and the columns by the
  plan wire's decoder, which refuses a name the plan's output does not have
  (`PLAN_WIRE_PARTITION_COLUMN_MISSING`).

A COPY is a statement `run_sql` binds before its plan runs: the binding
holds the destination, the format and the codec, and the destination is
checked then, so a refused COPY runs nothing. The example binds three and
checks them as `run_sql` does, without running their plans. The writes are
run through libkomira by `test_run_sql_copy_parquet` (`src/sql_shell/tests/test_run_sql_copy_parquet.mojo`)
(`test_a_copy_replaces_the_file_it_reads`: the `Count` answer and the rows
read back) and `test_run_sql_copy_text` (`src/sql_shell/tests/test_run_sql_copy_text.mojo`)
(`test_a_table_as_csv_and_json`: a cell holding a comma is quoted;
`test_a_query_with_no_from_as_csv`: `n,s\n1,"a,b"\n`, and
`at\n2015-09-04 12:30:45.12\n` for `TIMESTAMP '2015-09-04 12:30:45.120'`):

```mojo module
from std.testing import assert_equal, assert_true
from std.tempfile import mkdtemp
from arrow.write_target import WCOMP_SNAPPY, WCOMP_UNCOMPRESSED, WFMT_CSV, WFMT_PARQUET
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_write import check_copy_target, count_result
from sql.sql_ast import STMT_COPY
from sql.sql_binder import bind_statement
from sql.sql_parse_text import parse_sql_text
from sql.sql_position import SqlPosition


def main() raises:
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var dir = mkdtemp(prefix="komira_copy_readme_")
    var at = SqlPosition(0, 0)
    var pq = bind_statement(
        parse_sql_text("COPY (SELECT 1 AS n UNION ALL SELECT 2) TO '" + dir + "/n.parquet'", at),
        ctx.catalog,
        ctx.footers,
    )
    assert_equal(pq.kind, STMT_COPY)
    assert_equal(pq.dest_path, dir + "/n.parquet")
    assert_equal(pq.fmt, WFMT_PARQUET)
    assert_equal(pq.codec, WCOMP_SNAPPY)
    check_copy_target(pq.dest_path, pq.fmt, pq.codec)
    var csv = bind_statement(
        parse_sql_text("COPY (SELECT 1 AS n, 'a,b' AS s) TO '" + dir + "/n.csv'", at),
        ctx.catalog,
        ctx.footers,
    )
    assert_equal(csv.fmt, WFMT_CSV)
    assert_equal(csv.codec, WCOMP_UNCOMPRESSED)
    assert_equal(csv.take_plan().output_schema.field_name(1), "s")
    # A destination URL binds, and is refused before anything runs.
    var url = bind_statement(
        parse_sql_text("COPY (SELECT 1 AS n) TO 's3://bucket/n.parquet'", at), ctx.catalog, ctx.footers
    )
    var refused = String()
    try:
        check_copy_target(url.dest_path, url.fmt, url.codec)
    except e:
        refused = String(e)
    assert_true(refused.startswith("STORAGE_URL_REFUSED: "))
    # What a COPY answers: one row, the BIGINT `Count` of the rows written.
    var answer = count_result(2)
    assert_equal(answer.schema.field_name(0), "Count")
    assert_equal(Int(answer.column_at(0).as_primitive[DType.int64]().get(0)), 2)
```

A plan built without SQL text writes the same file through `run_plan_write`,
here a CSV file, or a Parquet file through the overload that takes the scan
opener; a destination URL is refused at `bind` and nothing runs; a target with
partition columns writes a directory per value. The example builds the plan
and the targets `run_plan_write` takes and makes the checks it makes at `bind`
(a URL, a partitioned target that already holds a file) without running the
plan. The writes are run through libkomira by
`test_run_plan_write` (`src/tests/conformance/komira_engine_linked_conformance/tests/test_run_plan_write.mojo`)
(`test_csv_and_json_bytes`, `test_a_write_replaces_the_file_already_there`,
`test_refusals_at_bind_touch_no_file`) and
`test_run_plan_write_partitioned` (`src/tests/conformance/komira_engine_linked_conformance/tests/test_run_plan_write_partitioned.mojo`)
(`test_a_plan_writes_the_year_and_month_tree`):

```mojo module
from std.testing import assert_equal, assert_true
from std.tempfile import mkdtemp
from arrow.write_target import WCOMP_SNAPPY, WCOMP_UNCOMPRESSED, WFMT_CSV, WFMT_PARQUET, WriteTarget
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_write import check_copy_target
from sdk_exec.engine_write_partitioned import check_partitioned_target
from sql.sql_frontend import plan_from_sql


def main() raises:
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var dir = mkdtemp(prefix="komira_plan_write_readme_")
    var plan = plan_from_sql("SELECT 1 AS n, 'a' AS k UNION ALL SELECT 2, 'b'", ctx.catalog, ctx.footers)
    assert_equal(plan.output_schema.field_name(1), "k")
    var csv = WriteTarget(dir + "/n.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)
    var by_k = WriteTarget(dir + "/by_k", WFMT_PARQUET, WCOMP_SNAPPY, [String("k")])
    # The checks `run_plan_write(ctx, plan^, csv)` makes before the plan runs:
    check_copy_target(csv.path, csv.fmt, csv.codec)
    check_copy_target(by_k.path, by_k.fmt, by_k.codec)
    check_partitioned_target(by_k.path, by_k.partition_by)
    var url = WriteTarget("s3://bucket/n.parquet", WFMT_PARQUET, WCOMP_SNAPPY)
    var refused = String()
    try:
        check_copy_target(url.path, url.fmt, url.codec)
    except e:
        refused = String(e)
    assert_true(refused.startswith("STORAGE_URL_REFUSED: "))
    # A partitioned target must be missing or an empty directory.
    with open(dir + "/n.csv", "w") as f:
        f.write("n\n1\n2\n")
    var taken = String()
    try:
        check_partitioned_target(dir, by_k.partition_by)
    except e:
        taken = String(e)
    assert_true(taken.startswith("COPY_TARGET_EXISTS: "))
```

Under a `RunControl` a plan is cancelled and counted as `run_sql`'s form is
(`run_plan_write` takes one after its opener the same way):
`run_plan_with(ctx, plan, opener, control)` polls the control's token and
counts the plan's segments into its progress. The example makes a control and
a plan and cancels the control through a share, without running the plan. The
runs are made through libkomira by
`test_run_plan_control` (`src/tests/conformance/komira_engine_linked_conformance/tests/test_run_plan_control.mojo`)
(`test_a_plan_under_a_fresh_control_counts_every_segment`,
`test_a_cancelled_control_refuses_the_plan_at_execute`,
`test_a_refused_destination_is_not_hidden_by_a_cancel`):

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.run_control import RunControl
from sql.sql_frontend import plan_from_sql


def main() raises:
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var plan = plan_from_sql("SELECT 1 AS n", ctx.catalog, ctx.footers)
    assert_equal(plan.output_schema.field_name(0), "n")
    var control = RunControl()
    assert_false(control.is_cancelled())
    assert_equal(control.snapshot().total, 0)
    assert_equal(control.snapshot().done, 0)
    # A share is the same control: a cancel through it reaches the original, and
    # a second cancel does nothing.
    var share = control.share()
    share.cancel()
    share.cancel()
    assert_true(control.is_cancelled())
    assert_true(control.token().is_cancelled())
```

The encoders on their own:

```mojo module
from std.testing import assert_equal
from sdk_exec.engine_write_text import csv_double_text, date_text, json_double_text


def main() raises:
    assert_equal(csv_double_text[DType.float64](1e16), "1e+16")
    assert_equal(json_double_text(1e16), "10000000000000000.0")
    assert_equal(date_text(-719163), "0001-12-31 (BC)")
```

Encoding a batch, and compressing the file:

```mojo module
from std.testing import assert_equal
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.write_target import WCOMP_GZIP
from sdk_exec.engine_write_text import compress_text, encode_csv, encode_ndjson, text_writable


def main() raises:
    var k = PrimitiveArray[DType.int64].allocate(2)
    k.set(0, 1)
    k.set(1, 2)
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](k^))
    var batch = rb.build(sb.build())
    assert_equal(String(unsafe_from_utf8=Span(encode_csv(batch))), "k\n1\n2\n")
    assert_equal(String(unsafe_from_utf8=Span(encode_ndjson(batch))), "{\"k\":1}\n{\"k\":2}\n")
    var gz = compress_text(encode_csv(batch), WCOMP_GZIP)
    assert_equal(Int(gz[0]), 0x1F)
    assert_equal(text_writable(ArrowType.TIMESTAMP_US), True)
    assert_equal(text_writable(ArrowType.TIME64_US), False)
```

The same batch in another CSV dialect (`DELIMITER ';', HEADER false, NULL '2'`:
a cell equal to the NULL text is quoted):

```mojo module
from std.testing import assert_equal
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from csv.csv_write_dialect import make_csv_write_dialect
from sdk_exec.engine_write_text import encode_csv


def main() raises:
    var k = PrimitiveArray[DType.int64].allocate(2)
    k.set(0, 1)
    k.set(1, 2)
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](k^))
    var batch = rb.build(sb.build())
    var dialect = make_csv_write_dialect(
        Optional[String](";"), Optional[String](), Optional[String](),
        Optional[String]("2"), False, Optional[String](), Optional[String](),
    )
    assert_equal(String(unsafe_from_utf8=Span(encode_csv(batch, dialect))), "1\n\"2\"\n")
```

**The footer cache is pinned to a query.** `parquet_footers.FooterCache`
has no cap, so the context does not keep it: `run_sql` starts by replacing it
with an empty one (`begin_query`). Within a call the binder and lowering read
one version of each file's footer (`ParquetFooters` and `lowering_facts` share
the cache and refuse a file whose identity changed since it was read). The next
call reads each file it names again, so a file replaced between queries is read
as the new file, and is refused at step `lower` (naming the table) when its
schema no longer matches the registered table. That a file replaced by identity
(size, time, inode) is refused cannot be reached from `run_sql`, because the
cache is fresh for every call; the package's own tests cover it.

What this does not close: the scan opens the file afresh. `run_lowered_plan`
builds a new `parquet.ParquetMetadataCache` for the run, so the scan
reads the footer a second time, and a file replaced between lowering and the
scan is read with the old plan's schema and min/max (komira#2024 adds the
check at scan time). A same-schema replacement with new min/max is correct
across queries only because no plan is cached between them; wiring
`plan_compile_cache` into `run_sql` would reopen that hole. The price of the
pin is the footer reads: one by the footer cache per file per query, and one
more by the scan.

**Served: one table, several files.** `register_parquet` takes a file, a
glob or a directory (every `.parquet` file under it); the files are listed at
registration and every query re-reads each footer. `read_parquet('<glob>')` in
SQL expands a glob the same way. Hive `key=value` directories become columns
after the data columns (DATE, TIMESTAMP, BIGINT or VARCHAR by DuckDB's rule),
and a filter on one prunes files. Rows come back in no promised order across
files. Refused by name: no file matches (`PARQUET_GLOB_NO_MATCH`), a directory
given to SQL `read_parquet` (`PARQUET_PATH_IS_DIRECTORY`), files whose schemas
differ (`PARQUET_FILES_SCHEMA_MISMATCH`), and the Hive shapes the footer
package lists (`HIVE_PARTITION_*`). `read_csv('<glob>')` and `read_json('<glob>')`
take the same glob: the files are listed and inferred at bind, their schemas
merged, and the scan is the UNION ALL of one scan per file in sorted order
(`CSV_GLOB_NO_MATCH`, `JSON_GLOB_NO_MATCH`, `CSV_FILES_SCHEMA_MISMATCH`,
`JSON_FILES_SCHEMA_MISMATCH`; `file_binding.matched_files`).

**Refused here, by name.** The COPY refusals above, `CREATE TABLE ... AS`
(`STATEMENT_NOT_A_QUERY`, step `bind`); the door also refuses with `OPTIMIZE_UNRESOLVED_SCALAR` a plan whose optimization
asks for a scalar to be executed first (a scalar subquery whose body is not provably one row, see Subqueries below); a sink denied its memory by the
budget (unless it spills, see Spill below; the reason begins with the code `MEMORY_BUDGET_EXCEEDED`, `pipeline_exec.segment_pool`), a sum outside its declared type and a pool not whole after a run (step
`execute`); and whatever lowering, the binder or the parser refuses (INNER, LEFT, RIGHT, FULL, SEMI, ANTI and CROSS joins are served, a scalar
subquery being a CROSS join against its one-row aggregate; a join with a
residual predicate, a SEMI or ANTI join that builds its left side and a join
on keys the probe does not compare are `LOWERING_JOIN_UNSERVED` at `lower`;
a window function of a kind, type or frame the window sink does not serve is
`LOWERING_WINDOW_UNSERVED` at `lower`; an as-of join node, which no SQL builds
yet, is served by `run_plan`, and one whose keys, ASOF columns or tolerance
the as-of sink does not serve is `LOWERING_ASOF_UNSERVED` at `lower`).
Lowering given fewer scan facts than
the plan has scans refuses by name (`LOWERING_INPUTS_SCAN_COUNT`);
`lowering_inputs` descends only these nodes, one per line in name order, and
gives a facts entry per scan it reaches; the cutter refuses any other node by
name before it asks for the scans below it:

- aggregate;
- as-of join: its left child, then its right;
- distinct;
- filter;
- join: its left child, then its right, for every join, so a join the cutter
  refuses has its scans' facts read first;
- limit;
- partition top-n (PARTITION_TOPN);
- project;
- scan;
- sort;
- union: its branches in order;
- window (PARTITION_BY).

`worker_count` and
`memory_budget_bytes` have a lower bound of 1 and no upper bound. A
call is cancelled through the `RunControl` it is given (`run_sql(ctx, text,
control)`, `run_plan_with(ctx, plan, opener, control)`), from any thread; a
call given none has a token nothing cancels.
After a refusal the context is unchanged and runs the next query.

**Subqueries.** An uncorrelated scalar subquery is served in a WHERE (under
AND, OR and IS NULL too), in a SELECT list (under CASE and coalesce too), in a
HAVING, in the SELECT list of a grouped query, beside an aggregate and inside
another scalar's body, when its body is provably one row: a global aggregate,
or a LIMIT 0 or LIMIT 1 body of a column type the pipeline's `max` carries
(integers, DATE, DECIMAL, floats). The optimizer makes it a CROSS join against
that row (a LIMIT body through a global `max`, so a body with no row is NULL,
as in DuckDB) and keeps its comparison a filter. Any other body (several rows
possible) is refused at `optimize` with `OPTIMIZE_UNRESOLVED_SCALAR`; DuckDB
raises for such a body when it has several rows and answers it when it has
one. `x IN (SELECT ...)` is a SEMI join and `x NOT IN (SELECT ...)` the
NULL-aware ANTI join, as a WHERE conjunct, over a one-table body or (bound
whole) a body with DISTINCT, GROUP BY / HAVING, a join, an expression or an
aggregate. Refused by name: IN, NOT IN or EXISTS in a HAVING or a grouped
SELECT list (`bind`), a left side that is not a column (`parse`), and keys
the hash join does not compare, DATE and DECIMAL among them
(`LOWERING_JOIN_UNSERVED` at `lower`).

A correlated scalar subquery (its WHERE names an outer column, TPC-H Q2, Q17
and Q20; Q2 as a whole is refused at `execute` for its ORDER BY on a DECIMAL
key, which the sort sink does not order) is served in a WHERE, anywhere in the predicate, and in the SELECT
list of an ungrouped query: the optimizer makes it a LEFT join of the outer
rows with its body grouped by the correlation keys, so an outer row with no
matching row (or a NULL key) reads the aggregates of no row, a count 0 and
every other aggregate NULL, as in DuckDB. `[NOT] EXISTS` as a WHERE conjunct
is a SEMI or ANTI join on its equality correlations (Q4, Q22). Refused by
name: a correlated scalar the binder does not build (`bind`, see
`src/sql/README.md`), and an EXISTS correlated by anything but equalities,
which needs a join residual (Q21's `l2.l_suppkey <> l1.l_suppkey`,
`LOWERING_JOIN_UNSERVED ... (a residual predicate)` at `lower`).

**The answer as an Arrow C stream.** A C entry point that fills a caller's
`struct ArrowArrayStream` calls `arrow_result` first, so every way the export
can fail is a raise before the caller's struct is touched, never an EIO from
the consumer's `get_schema` or `get_next`. It then hands
`result.take_batches()` and `result.take_schema()` to
`arrow_ipc.c_data_stream.build_record_batch_stream` with the caller's
pointer, in the module that owns that entry point. An `ArrowResult` owns its
batches and holds nothing of the `EngineContext`, which may be dropped
before the stream is read.

```mojo module
from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from sdk_exec.arrow_result import arrow_result
from sdk_exec.engine_sql import SqlOutcome
from std.testing import assert_equal


def main() raises:
    var fields = SchemaBuilder()
    fields.add_field(Field("n", ArrowType.INT32, nullable=False))
    var builder = RecordBatchBuilder.with_capacity(1)
    builder.add_column(
        Column.from_primitive[DType.int32](
            PrimitiveArray[DType.int32].from_list([Int32(1)])
        )
    )
    var answer = SqlOutcome()
    answer.batches.append(builder.build(fields.build()))

    var result = arrow_result(answer^)
    var batches = result.take_batches()
    assert_equal(len(batches), 1)
    assert_equal(batches[0].num_rows(), 1)
    assert_equal(result.take_schema().field_name(0), "n")

    # A refusal is a raise, with its step and message.
    var refusal = String()
    try:
        _ = arrow_result(SqlOutcome(String("bind"), String("no column nope")))
    except e:
        refusal = String(e)
    assert_equal(refusal, "run_sql refused at step bind: no column nope")
```

## Tests

The tests are every `tests/test_*.mojo` file of the package. They run when the
package is built (the `sdk_exec` target), and each file's header says what it
covers. A new test is a new file there, with no list to extend. A test belongs
here when it needs the engine in its own binary; a test that runs plans and
reads their answers runs them through the published libkomira instead (the next
section says which is which). The tests that drive the engine from SQL text
(`test_run_sql_*`, the `COPY` read-back against DuckDB and `copy_runner`) are
the SQL library's, in `src/sql_shell`.

### Which tests need the engine

A test that links `sdk_exec` compiles the engine again. A test that needs only
its answers can run plan bytes through the published libkomira instead
(`komira_so_door` and `komira_sql_door`; the
`komira_engine_linked_conformance`
package holds them), and compiles none of it. The tables below say of each test
file that links the engine which it is: `moves`, `moves in part` (the cases that
stay, or the ones that move, are named) or `stays`, with the reason.

A test stays when it calls an internal function, needs what the C ABI does not
expose (the lowered plan, a spill directory, timers, cache counts, scan-kind or
Iceberg registration, an object store of the test's own, the file system's
fault injection), checks a property of its own binary, or runs a plan whose
bytes `plan_wire` refuses: a scan of memory. A linked test sends plan bytes, never SQL text, so
beside the calls named here it makes only the context, version and error calls.
A case that expects a parse or bind refusal gets it from the SQL library.

The verdict of a file that has not moved comes from reading it, not from running
it through libkomira: a move can still meet a plan that `plan_wire` refuses.

Cases are `def test_` lines and assertions are `assert_*(` calls in the file, as
this counts them: `grep -c '^def test_' <file>` and
`grep -oE '\bassert_[a-z_]+\(' <file> | wc -l`.

The tests of this package:

| Test file | Calls | ABI calls a linked version needs | Cases / assertions | Verdict |
| --- | --- | --- | --- | --- |
| `test_arrow_result` | `arrow_result`, `SqlOutcome` | none fits | 9 / 10 | stays: `arrow_result` is internal, called on hand-built batches with masks and offsets |
| `test_copy_partitioned_write` | `write_partitioned_result`, `check_partitioned_target`, `partition_value_segment`, `partition_file_name` | none fits | 7 / 37 | stays: internal functions on hand-built batches |
| `test_copy_text_encoding` | the encoders and writers of `engine_write` and `engine_write_text` | none fits | 14 / 64 | stays: internal functions on hand-built batches |
| `test_engine_database` | `engine_database_reactor` | none fits | 2 / 2 | stays: internal function, called on a runtime worker thread of the test's own |
| `test_plan_cache_full_sink_hash` | `compose_full_cache_key` | none fits | 5 / 5 | stays: internal function |
| `test_plan_validation_gate_direct` | `plan_validation_outcome`, `validate_plan_at_entry` | none fits | 7 / 27 | stays: internal functions on hand-built plans |
| `test_plan_validation_routes_ledger` | `plan_validation_routes`, `ledger_self_check`, `scan_binding_gate_wiring` | none fits | 18 / 34 | stays: internal ledger |
| `test_register_iceberg_on_a_runtime_thread` | `register_iceberg_table` on a thread marked as driving a runtime | none fits | 1 / 3 | stays: Iceberg registration, and the mark of the calling thread |
| `test_resolved_cache_lru_eviction_stress` | `PlanCompileCache` | none fits | 2 / 8 | stays: internal cache |
| `test_resolved_cache_pin_count` | `PlanCompileCache` | none fits | 3 / 10 | stays: internal cache |
| `test_run_control` | `run_plan_with`, `RunControl` | `komira_plan_stream_run`, `komira_run_*` | 6 / 28 | moves in part (its queries have no FROM and need one). Stay: `test_a_fresh_control_is_not_cancelled_and_counts_nothing`, `test_a_cancel_is_one_way_and_shared`, `test_a_cancel_through_a_share_reaches_the_original` (`RunControl` itself), their plans bound against an empty catalog and run with `run_plan_with`; the bind refusal under a control and `test_run_sql_with_is_cancelled_the_same_way` are in `src/sql_shell/sql_run/tests/test_sql_run_control.mojo` |
| `test_run_lowered_plan_checks` | `run_lowered_plan_with`, `RunControl` | none fits | 7 / 17 | stays: each plan is a `LoweredPlan` built by hand, which the C ABI does not take |
| `test_run_plan` | `run_plan`, `run_plan_write`, `run_sql`, `optimize_for_run`, `lower_for_context`, `register_iceberg_table` | none fits | 11 / 64 | stays: this file holds what the moved files left (see below), each plan bound against a catalog of the file's own; the cases of komira_sql_conformance's `codec_refused.tsv`, whose plans libkomira cannot decode, and the tests beside `run_sql` moved to `src/sql_shell/sql_run/tests/test_sql_run_beside_run_plan.mojo` |
| `test_run_plan_context` | `run_plan`, `EngineOptions`, the footer cache, `phase_timers` | `komira_plan_stream` | 10 / 61 | moves in part. Move: `test_a_tiny_memory_budget_is_refused_at_execute`, `test_contexts_can_be_created_and_dropped_repeatedly`, `test_the_same_budget_without_a_spill_directory_is_refused_at_execute`. The rest stay: timers, footer cache counts, `EngineOptions` checks, spill directory |
| `test_run_plan_into_sink` | `run_plan_into_sink`, a `Sink` of its own | none fits | 8 / 17 | stays: internal function; the ABI takes no sink |
| `test_run_plan_remote` | `run_plan_with`, the S3, GCS and Azure openers | none fits | 9 / 19 | stays: fake object stores |
| `test_run_plan_scan_kind` | `EngineContext.register_scan_kind` | none fits | 4 / 22 | stays: scan-kind registration |
| `test_run_sql_avro` | `run_sql` | `komira_plan_stream` | 8 / 25 | moves: a refusal of the Avro decoder is asked with `SqlDoor.refusal` |
| `test_run_sql_codec_refused` | `run_sql`, `register_parquet`, `run_lowered_plan` | none fits | 14 / 45 | stays: the cases left by `make_date`, `no_from`, `set_ops` and `subquery`, whose plans `plan_wire` refuses (a scan of memory, a NULL literal in arithmetic, a plan nested too deep), and the cases with no FROM, which `plan_wire` now carries (`sql_shell`'s `test_shell` runs FROM-less SELECTs through libkomira) |
| `test_run_sql_copy_failures` | `run_sql`, `register_parquet` | none fits | 4 / 30 | stays: the cases left by `copy_parquet` and `copy_text`, a TIME column only in memory and a full disk (`komira_fs_test_inject_write_failure`) |
| `test_run_sql_dayname` | `run_sql` | `komira_plan_stream` | 3 / 11 | moves: its SELECTs have no FROM and need one (`generate_series(1, 1)`) |
| `test_secret_capability_reveal` | `SecretCapability.open_connection_for` | none fits | 6 / 19 | stays: internal function, with a consumer and a store of its own |

The plan tests that run through libkomira now, in
`komira_engine_linked_conformance`; the counts are of the file there, and the
calls are those of the engine it made here. `test_run_plan` is in both packages:
there it holds the answers, here the comparison with `run_sql`, the statement
counter and the cases the others left.

| Test file | Calls | ABI calls a linked version needs | Cases / assertions | Verdict |
| --- | --- | --- | --- | --- |
| `test_run_plan` | `run_plan` | `komira_plan_stream` | 4 / 7 | moved; what is named above stays here |
| `test_run_plan_asof` | `run_plan` | `komira_plan_stream` | 10 / 12 | moved |
| `test_run_plan_control` | `run_plan_with`, `run_plan_write`, `RunControl` | `komira_plan_stream`, `komira_plan_stream_run`, `komira_run_*` | 7 / 26 | moved |
| `test_run_plan_duration` | `run_plan` | `komira_plan_stream` | 4 / 5 | moved |
| `test_run_plan_operators` | `run_plan`, `optimize_for_run`, `lower_for_context` | `komira_plan_stream` | 19 / 13 | moved; the lowered-plan checks stay in `test_run_plan` |
| `test_run_plan_sources` | `run_plan`, `run_plan_with`, `register_iceberg_table` | `komira_plan_stream` | 16 / 57 | moved; Iceberg registration, a replaced file refused from the registered table, in-memory scans, FROM-less queries and `make_date` of a NULL literal stay in `test_run_plan` |
| `test_run_plan_write` | `run_plan_write` | `komira_plan_stream` | 9 / 42 | moved; the in-memory TIME table and the full disk (`komira_fs_test_inject_write_failure`) stay in `test_run_plan` |
| `test_run_plan_write_partitioned` | `run_plan_write`, `run_sql` | `komira_plan_stream` | 6 / 25 | moved; the comparison with SQL COPY stays in `test_run_plan` |

The SQL tests, in `src/sql_shell/tests`. A file not moved is a test of
`//src/sql_shell:run_sql_tests` and calls `EngineContext` and `EngineOptions`
too. A moved file is a test of `//src/sql_shell:sql_linked_tests`: it binds its
SQL in its own process and runs the plan through libkomira
(`komira_sql_door`); its calls are those of the engine it made there, and its
counts are of the moved file, which holds every case and assertion it held. A
file moved in part holds the cases that moved, and the cases it left are in one
of three files of `run_sql_tests`, which its row names; those files hold each
case whole, with the helpers it calls:

| Test file | Calls | ABI calls a linked version needs | Cases / assertions | Verdict |
| --- | --- | --- | --- | --- |
| `test_run_sql_copy_csv_options` | `run_sql`, `register_parquet` | none fits | 10 / 26 | stays: a plan's write target carries no CSV options (delimiter, quote, NULL text, header, date formats) |
| `test_run_sql_copy_parquet` | `run_sql`, `register_parquet` | `komira_plan_stream` | 10 / 47 | moved in part: its COPY statements are bound here and run as plans with their write target, and its in-memory tables are written as Parquet first, so a TIMESTAMP_S column is read as microseconds and its own unit is not reached. `test_refused_copies_touch_no_file` (a TIME column exists only in memory) and `test_a_failed_parquet_write_leaves_the_old_file` (full disk injected) stay, in `test_run_sql_copy_failures` |
| `test_run_sql_copy_partitioned` | `run_sql` | `komira_plan_stream` | 5 / 30 | moved: its COPY statements are bound here and run as plans with their write target, and its query with no FROM reads `generate_series(1, 1)` |
| `test_run_sql_copy_text` | `run_sql`, `register_parquet` | `komira_plan_stream` | 6 / 33 | moved in part, as `copy_parquet`. `test_refused_text_copies_touch_no_file` (TIME column) and `test_a_failed_text_write_leaves_the_old_file` (full disk) stay, in `test_run_sql_copy_failures` |
| `test_run_sql_correlated` | `run_sql`, `register_parquet` | `komira_plan_stream` | 8 / 16 | moved |
| `test_run_sql_csv` | `run_sql` | `komira_plan_stream` | 12 / 23 | moved |
| `test_run_sql_cte` | `run_sql` | `komira_plan_stream` | 3 / 5 | moved in part. For the segments of the lowered plan, `test_a_cte_read_twice_is_aggregated_once`, `test_a_repeat_that_holds_a_repeat_is_cut_once` and `test_a_filtered_scan_read_twice_is_scanned_twice_over_one_input` stay, in `test_run_sql_engine_internals` |
| `test_run_sql_date_shift` | `run_sql` | `komira_plan_stream` | 6 / 9 | moved |
| `test_run_sql_distinct` | `run_sql`, `register_parquet` | `komira_plan_stream` | 10 / 56 | moved |
| `test_run_sql_engine_internals` | `run_sql`, `register_parquet`, `register_iceberg_table`, `optimize_for_run`, `lower_for_context`, `run_lowered_plan`, `EngineOptions.spill_directory` | none fits | 13 / 66 | stays: the cases left by `cte`, `iceberg`, `multifile`, `partition_topn` and `spill`, which need what the C ABI does not expose (the lowered plan, Iceberg registration, an internal constant, a table registered on the engine, a spill directory) |
| `test_run_sql_expr_beside_agg` | `run_sql` | `komira_plan_stream` | 3 / 4 | moved |
| `test_run_sql_float_sum_workers` | `run_sql`, `register_parquet` | `komira_plan_stream` | 4 / 16 | moved |
| `test_run_sql_gcs_azure` | `run_sql_with`, the GCS and Azure openers | none fits | 8 / 34 | stays: fake object stores |
| `test_run_sql_generate_series` | `run_sql` | `komira_plan_stream` | 7 / 12 | moved |
| `test_run_sql_group_keys` | `run_sql`, `register_parquet` | `komira_plan_stream` | 8 / 49 | moved |
| `test_run_sql_group_keys_mixed` | `run_sql` | `komira_plan_stream` | 5 / 4 | moved |
| `test_run_sql_grouped_float_workers` | `run_sql`, `register_parquet` | `komira_plan_stream` | 5 / 20 | moved |
| `test_run_sql_iceberg` | `run_sql`, `register_parquet` | `komira_plan_stream` | 7 / 33 | moved in part. `test_a_table_registered_through_a_storage_based_catalog_is_queried_by_name`, `test_registration_options_and_refusals` (Iceberg registration) and `test_the_cutters_kind_name_is_the_bindings` (internal constant) stay, in `test_run_sql_engine_internals` |
| `test_run_sql_int_sum` | `run_sql`, `register_parquet` | `komira_plan_stream` | 11 / 58 | moved |
| `test_run_sql_join_kinds` | `run_sql` | `komira_plan_stream` | 10 / 12 | moved |
| `test_run_sql_joins` | `run_sql`, `register_parquet` | `komira_plan_stream` | 6 / 27 | moved |
| `test_run_sql_make_date` | `run_sql`, `register_parquet` | `komira_plan_stream` | 10 / 31 | moved in part. Stay, in `test_run_sql_codec_refused`, the plans refused on decode: `test_a_null_argument_gives_null_and_never_raises` and the case `make_date_null_argument` (a NULL literal in arithmetic, `PLAN_WIRE_INCOMPARABLE_LITERAL`), `test_column_arguments_out_of_range_fail_at_execute` and the case `last_day_of_make_date` (`last_day` over `make_date` nests past the decoder's limit, `PLAN_WIRE_TOO_DEEP`) |
| `test_run_sql_multifile` | `run_sql`, `register_parquet` | `komira_plan_stream` | 10 / 42 | moved in part. `test_a_file_replaced_between_queries_is_read_again`, whose refusal at `lower` comes from the engine's registered table, stays, in `test_run_sql_engine_internals` |
| `test_run_sql_no_from` | `run_sql`, `register_parquet` | `komira_plan_stream` | 2 / 9 | moved in part: `test_union_all_of_literals_still_binds` and `test_a_literal_over_a_parquet_table`. The rest stay, in `test_run_sql_codec_refused`: their queries have no FROM, or scan memory |
| `test_run_sql_partition_topn` | `run_sql` | `komira_plan_stream` | 4 / 4 | moved in part. For the sink of the lowered plan, `test_at_most_n_is_cut_as_a_partition_top_n` and `test_at_most_n_equals_the_forms_that_are_not_fused` stay, in `test_run_sql_engine_internals` |
| `test_run_sql_q6` | `run_sql`, `register_parquet`, `EngineOptions`, the footer cache; `pipeline_exec.tpch_q6` | `komira_plan_stream` | 16 / 55 | moves in part, once the table builder leaves `pipeline_exec.tpch_q6` (an engine module). Stay: `test_the_footer_is_read_once_across_bind_and_lower`, `test_two_queries_on_one_context`, `test_a_file_replaced_between_queries_is_read_again` (footer cache counts), `test_options_are_validated` |
| `test_run_sql_refusal_position` | `run_sql` | `komira_plan_stream` | 2 / 17 | moved: the position is read from `sql.sql_parse_text`, and the closing query reads `generate_series(1, 1)` |
| `test_run_sql_s3` | `run_sql_with`, the S3 opener | none fits | 8 / 24 | stays: fake object store |
| `test_run_sql_set_ops` | `run_sql` | `komira_plan_stream` | 12 / 7 | moved in part: every test function, without the cases `literals`, `union_literals` and `union_scan_vs_literal`, whose SELECTs have no FROM; they stay, in `test_run_sql_codec_refused` |
| `test_run_sql_spill` | `run_sql`, `register_parquet` | `komira_plan_stream` | 1 / 5 | moved in part: `test_the_same_budget_without_a_spill_directory_is_refused_at_execute`. The rest stay, in `test_run_sql_engine_internals`: spill directory |
| `test_run_sql_star_exclude` | `run_sql` | `komira_plan_stream` | 3 / 4 | moved |
| `test_run_sql_subquery` | `run_sql` | `komira_plan_stream` | 13 / 9 | moved in part: every test function, without the case `scalar_select_no_from`, which stays, in `test_run_sql_codec_refused`. libkomira answers the NULL lists of `in_list_null` and `not_in_list_null` |
| `test_run_sql_timers_off` | `run_sql`, `register_parquet`, `phase_timers` | none fits | 1 / 7 | stays: the timers of its own binary |
| `test_run_sql_topn` | `run_sql`, `register_parquet` | `komira_plan_stream` | 6 / 20 | moved |
| `test_run_sql_union_all` | `run_sql`, `register_parquet` | `komira_plan_stream` | 17 / 48 | moved: the branches with no FROM read `generate_series(1, 1)` |
| `test_run_sql_url_refused` | `run_sql` | none: the front end refuses each | 10 / 23 | moved |
| `test_run_sql_window` | `run_sql` | `komira_plan_stream` | 10 / 7 | moved |
| `test_run_sql_window_frames` | `run_sql` | `komira_plan_stream` | 9 / 16 | moved |

## Limits

The context does not yet hold a source registry, a plan cache or the plan
validation switch.

**Spill.** `EngineOptions.spill_directory` lets a GROUP BY over fixed-width
keys (integers, floats, DATE32, BOOL, DECIMAL128, one or more columns) that
outgrows `memory_budget_bytes` spill instead of being refused at `execute`:
the grouped sink writes a worker's group table to disk by hash partition,
merges one partition at a time and deletes the files when the query ends
(`pipeline_exec`'s README says how). The answer is the one without a
spill, since the folds are exact. Each spill writes a sub-directory of its own
(`thsplc_groupagg_<pid>_<counter>`), so contexts and processes can share one
directory; a query that does not spill never creates it. Not spilled, and
refused over the budget as before: a GROUP BY with COUNT(DISTINCT) (its
refusal says so), a GROUP BY over a string or a mixed string key, the sort
(ORDER BY), and the output rows of every partition, which must fit the budget
together, since the result is returned whole.

`run_sql` serves the plans `lowering` cuts, one kind per line in name order:

- aggregation;
- distinct;
- filter;
- limit (with or without an offset);
- Parquet scans (one file or several; through `run_sql_with`, objects of an S3
  or GCS bucket or an Azure container too, from a catalog table whose source
  names the bucket: no SQL text names an object-store URL yet, the context's
  footers read local files only, and the session holds no store settings or
  credentials);
- partition top-n: the top rows of each group (`WHERE rn <= N` or `rn < N`
  over a ROW_NUMBER or RANK window, which the optimizer fuses into one; RANK
  keeps every tied row);
- projection;
- `read_csv` scans of local files, one file or the UNION ALL of a glob's files
  (decoded whole before the first morsel; with `header=false` every line is a
  row and the columns are named `column0`, `column1`, ... as DuckDB names
  them);
- sort and top-n;
- the one-row relation a SELECT with no FROM reads (an integer literal of the
  result's SELECT list or of a UNION ALL branch's is INT32 when it fits, as in
  DuckDB; an integer literal anywhere else, `1 + 1` included, is still INT64);
- UNION ALL, the concatenation of its branches (UNION is a distinct over that
  concatenation);
- window functions (ranking, LAG and LEAD, FIRST/LAST/NTH_VALUE and SUM,
  COUNT, AVG, MIN and MAX over any `ROWS` or `RANGE` frame SQL allows, a
  `RANGE` offset over one INT64, INT32 or FLOAT64 order key, with INT64,
  INT32, FLOAT64, BOOL or STRING partition and order keys).

The post-rewrite gate and the plan validation gate are not called from
`run_sql`.

`post_rewrite_gate` is a free-standing check; its call sites belong to the
engine context. The plan validation gate that `plan_validation_routes` is the
ledger for is `plan_validation_gate`; its call sites (the `@parameter if` and
switch guards at each route) belong to the engine context, a later slice. No
ledger row is COVERED yet: the guard tests the first-draft rows named are not
in this slice, so those rows are WIRED_UNPROVEN until their tests arrive, and a
test here checks that a COVERED row only names a test file this package ships.
`deps` in the BUCK file is the full transitive closure; a later slice that
pulls a new library adds it in the same change.

# SQL frontend: SQL leaves the SDKs and the C API

Status: decided; the direction was chosen by the owner. The SDKs carry no SQL, and ABI 2.0 removed
the SQL and register calls from `libkomira` (slice 13 of [section 3](#3-order-of-work)). The
tables in sections 2.2 to 2.4 and the order of work keep the "today" of the time they were
written, the code before those removals; the
decisions are the end state. What the code does now is said in sections 1.2 and 1.3. The decisions are in [section 4](#4-decisions).

SQL is served by a separate program, the SQL process, the way DuckDB's ecosystem serves SQL. Its
interface (protocol, command line, sessions, catalogs, output formats) is defined in
`docs/design/sql_endpoint.md` (in progress). This document covers the SQL library it uses, the C API and SDK changes, the
plan path, the tests and the order of work; section 1.4 lists what it leaves to the endpoint
design.

Related: [the libkomira calls that run a query](libkomira_run_abi.md),
[sources, credentials and writes](credentials_and_writes.md),
[streamed results](streaming_results.md), [the TypeScript package](typescript_package.md),
[the Python DataFrame surface](dataframe_surface.md).

## 1. End state

The SDKs and the C API speak plans. SQL is a separate program.

### 1.1 What exists

| part | what it is | accepts | produces |
|---|---|---|---|
| `libkomira` | the engine as a shared library with a C API | plans (`komira.plan.v1` envelopes), source descriptions, credentials | Arrow streams |
| Python, TypeScript, Mojo SDKs | frame APIs: lazy frames that build a plan | frame calls | a plan, then a result through `libkomira` |
| SQL library (`src/sql`) | tokenizer, parser, binder, SQL function table | SQL text, a table catalog | a logical plan, as plan bytes |
| the SQL process (package `src/sql_shell`) | a serving program; its interface is defined by the endpoint design | SQL text from its clients | results to its clients |

The SQL library is a Mojo library that links no engine code to run a query. The SQL process links
the SQL library and loads `libkomira` at run time, like the Mojo SDK does. It sends plans through
the same C call as every frame.

### 1.2 What a user writes

Python. Frames only. The pandas and polars shapes stay.

```python
import komira
df = komira.read_parquet("trips.parquet")
out = df[df["fare"] > 10].groupby("zone")["fare"].sum().materialize()
```

TypeScript. A frame API in the shape of nodejs-polars. `node/` has it, and the TypeScript package
has no SQL entry: its exports are `Session`, the readers, the frame, the expressions, the
credentials and `Result`.

```ts
import * as k from "@komira-ai/komira";
const out = await k.scanParquet("trips.parquet")
  .filter(k.col("fare").gt(10))
  .groupBy("zone").agg(k.col("fare").sum())
  .collect();
```

Mojo. `LazyFrame` (`src/komira/src/komira/frame.mojo`), as today, with the missing verbs added. Today it has
`filter`, `select`, `with_columns`, `group_by`, `sort`, `head` and `collect`.

```mojo
var out = scan_parquet("trips.parquet").filter(col("fare") > 10).collect()
```

SQL. A user sends SQL text to the SQL process; how (its protocol and command line) is defined by
the endpoint design.

There is no SQL method on a session and no `run_sql` in any SDK: the Python SDK
(`python/komira`), the TypeScript package (`node/`) and the Mojo SDK (`src/komira`) have none.
`run_sql` exists only in the SQL process's own package (`src/sql_shell/sql_run`), which binds SQL in
its process and runs the plan through `sdk_exec`'s plan door; it is test-only.

### 1.3 The C API after the change

`libkomira` is at ABI 2.0 and exports the calls listed in `src/so/abi/komira.tsv`; the
`libkomira` target in `src/so/BUCK` holds the dynamic symbol table to exactly that list
(`exports_exact`). Its dependency closure holds no SQL library (`//src/sql`): a check over the
target's dependency graph is red if one returns.

Stays: context calls (`komira_ctx_new`, `komira_ctx_new_with_options`, `komira_ctx_free`), error
calls (`komira_last_error`, `komira_last_error_code`, `komira_last_error_step`),
`komira_plan_stream`, `komira_plan_render`, the run-handle calls (`komira_run_new`,
`komira_run_free`, `komira_run_cancel`, `komira_run_progress`), the source helpers
(`komira_parquet_schema`, `komira_parquet_source`, `komira_csv_binding`, `komira_json_binding`),
and the credential calls (`komira_credential_add`, `komira_credential_set`,
`komira_credential_seal`).

Added before anything left (minor versions of ABI 1, and part of 2.0):

- `komira_plan_stream_run(ctx, plan, len, run, out)`: the plan door under a run handle, so frames
  and the SQL process get cancel and progress.
- `komira_bind_source(ctx, name, source_bytes, len, scope)`: the call `komira_add_sql_binding` (until ABI 2.0, 2027-01-01)
  was, under a name that does not say SQL ([decision 3](#4-decisions)). The binding name stays on the
  session: a plan never carries it. A plan scan carries the source's location and its
  `WireSourceAccess` (credential name, endpoint, region), so frames read object-store and HTTP
  sources with credentials the session holds by name ([decision 2](#4-decisions)).

Went, in the one ABI major version of the last slice, 2.0 ([decision 4](#4-decisions)):

- `komira_sql_stream` (removed 2027-01-01)
- `komira_sql_stream_run` (removed 2027-01-01)
- `komira_add_sql_binding` (replaced by `komira_bind_source`, removed 2027-01-01)
- `komira_register_parquet`, `komira_register_csv`, `komira_register_json` (removed 2027-01-01),
  `komira_register_arrow_stream` (removed 2027-01-01). A plan scan carries its own source; these calls only fill a
  name table for SQL. Arrow-table registration is dropped, not replaced
  ([decision 5](#4-decisions)).

The error steps `parse` and `bind` (`KOMIRA_STEP_PARSE`, `KOMIRA_STEP_BIND`) keep their numbers
as constants of the C API, which names the step of a refused call. The SQL
process reports them for its own statements. The SQL error codes stay documented, owned by the SQL
process.

### 1.4 Defined by the endpoint design

These are not decided here; `docs/design/sql_endpoint.md` (in progress) defines them:

- the SQL process's protocol and command line (whether it has a REPL, `-c` or `-f`);
- its output formats;
- its sessions and catalogs: how tables are registered and named;
- how `CREATE TABLE AS` holds the new table (the earlier draft proposed a session scratch Parquet
  file registered as the table).

## 2. How it works

### 2.1 The path

```
SQL text
  -> SQL library: tokenize, parse, bind (reads Parquet footers for schemas)
  -> logical plan in memory
  -> plan_wire: komira.plan.v1 WirePlanEnvelope (raw, not optimized)
  -> komira_plan_stream / komira_plan_stream_run in libkomira
  -> optimize -> common-subexpression elimination -> lower -> execute
  -> Arrow stream -> the SQL process returns it to its client
```

Wire format: `komira.plan.v1.WirePlanEnvelope` (`src/plan_proto/plan.proto`), format version 4,
or 5 when the envelope carries a write target. This is the format frames already use. The
optimized-plan format is not used: the engine optimizes, not the caller.

Where optimization runs: inside `libkomira`, as it does for frames today. Frames and SQL already
share one path from the optimizer down (`run_plan_batch` in `src/sdk_exec/engine_plan.mojo`,
which the plan door `run_plan` calls, and `run_plan_with`, which the SQL process's in-process
`run_sql` calls). SQL adds only parse and bind in front of it. The
split removed those two steps from the library and nothing else.

The plan decoder derives each node's output schema and refuses a plan whose wire schema
disagrees. The SQL library builds its plan with the same Mojo plan types and the same `plan_wire`
encoder the engine decodes with, so it cannot drift from the engine's type rules. This is why the
SQL library is Mojo and lives in this repository ([decision 1](#4-decisions)).

### 2.2 What the SQL library needs that a plan does not give today

| need | today | change |
|---|---|---|
| table name to source and schema | `SqlCatalog` (`src/sql/sql_catalog.mojo`), held by the engine context | the SQL process owns the `SqlCatalog`; how sessions and catalogs are filled is defined by the endpoint design |
| Parquet footers at bind time | read inside the engine | the SQL process reads them with the same `parquet_footers` library |
| object-store and HTTP sources | bound by name through `komira_bind_source` (which replaced `komira_add_sql_binding` in ABI 2.0, 2027-01-01), whose input `WireBoundSource` (`src/plan_proto/bound_source.proto`) holds a location and a `WireSourceAccess` and is never part of a plan; the plan codec refuses a non-local file system at encode (`PLAN_WIRE_UNSUPPORTED_REMOTE_FS`) | the plan scan carries the location and a `WireSourceAccess` (credential name, endpoint, region), never a session binding name; the codec accepts it; the session holds the credentials by name ([decision 2](#4-decisions)) |
| Hive-partitioned Parquet | the codec carries partition columns resolved up front, and refuses a lazy Hive scan (a directory scan or a Hive predicate) at encode (`PLAN_WIRE_UNSUPPORTED_HIVE_PARQUET`) | the codec accepts the lazy scan, using `komira_parquet_source` facts |
| `COPY ... TO ... PARTITION_BY` | `WireWriteTarget.partition_by` (field 5, format version 7) carries the columns, the engine's `run_plan_write` writes the tree (`src/sdk_exec/engine_write_partitioned.mojo`), and komira-sql binds them | done |
| `COPY ... TO` a CSV file with DuckDB's CSV options (DELIMITER, QUOTE, ESCAPE, NULL, HEADER, DATEFORMAT, TIMESTAMPFORMAT) | `WireWriteTarget.csv` (`WireCsvWriteOptions`, field 6, format version 9) carries them, `run_plan_write` writes the file in that dialect, and komira-sql binds them | done |
| `CREATE TABLE AS` | the binder accepts it and records the table name, and `run_sql` refuses it at step `bind` (`STATEMENT_NOT_A_QUERY`): nothing registers the table; the plan has no create arm | runs in the SQL process, with no engine change and no create arm in the plan ([decision 6](#4-decisions)); how the process holds the table is defined by the endpoint design |
| in-memory tables from Arrow | `komira_register_arrow_stream` (removed in ABI 2.0, 2027-01-01) | dropped, not replaced ([decision 5](#4-decisions)) |
| scalar subqueries that need running first | the engine refuses at step `optimize` (`OPTIMIZE_UNRESOLVED_SCALAR`) | the conformance pass decides whether the binder avoids this; if not, the SQL process runs the inner plan and inlines the value |
| user-defined functions | the plan door refuses envelopes with UDFs (`PLAN_WIRE_UDFS_DROPPED`) | SQL does not call user functions; unchanged |

### 2.3 Tests and the DuckDB comparison

The DuckDB side does not change. The conformance corpus (`src/tests/conformance/komira_sql_conformance`)
is SQL text plus answers written by the pinned DuckDB, checked byte for byte by a build action
that uses no komira code. That half stays where it is.

The komira side changes its runner. The Node package's `sql_conformance_test` root, which ran the whole
corpus through `Session.sql` (removed 2026-12-28), left with SQL in the TypeScript package. A runner in the SQL
process's package does this for each case:

1. read the case text and the Parquet tables
2. bind and encode with the SQL library
3. run the plan through `komira_plan_stream`
4. render the Arrow result to the DuckDB text form
5. compare with the committed answer, or with the refusal and difference lists

Rules that keep the lists stable: the runner reports errors as `<step>: <reason>` with the same step
names as today (`parse`, `bind`, `optimize`, `lower`, `execute`) and the same reason text. Then
`refusals.tsv` and `differences.tsv` do not change. A mismatch in a list line is a failing test,
not an edit.

Before the old path is removed, a differential test runs every case through both paths (the
in-process `run_sql` and the SQL library and plan door path) and requires equal bytes. When that is green over the
full corpus, the old path has nothing left to prove.

Other SQL-driven suites move with their subject:

- The tests named `test_run_sql_*` test parse, bind and run together. They are in the SQL
  process's package (`src/sql_shell/tests/`), with the `COPY` read-back against DuckDB and
  `copy_runner`. Those that need only the engine's answers are built as
  `//src/sql_shell:sql_linked_tests`: each binds its SQL in its own process and runs the plan
  bytes through the published libkomira (`komira_sql_door`), and compiles none of the engine.
  The rest are built as `//src/sql_shell:run_sql_tests`, a library with no libkomira directory,
  and call `sql_run`'s `run_sql`, which `run_sql` of `sdk_exec` was before ABI 2.0. The engine-only coverage they gave is
  the plan tests (`test_run_plan_*`) of `komira_engine_linked_conformance`, which run plan bytes through
  the published libkomira, and of `sdk_exec`, for what the library does not expose. `sdk_exec`'s README
  says of each test file which of the two it can be.
- The end-to-end SQL suite (`src/sql_shell/sql_e2e`) runs through two doors, a library each: the
  shell door (`sql_e2e_shell`) calls the SQL library and the plan door, and the run_sql door
  (`sql_e2e_run_sql`) calls `sql_run`'s `run_sql` (bound in process, the plan run by sdk_exec's
  plan door); the cases the shell does not answer yet are listed in
  its `shell_gaps.tsv`, which the shell door holds to the shell's refusal, and only those run through
  the run_sql door. Both doors read the same DuckDB answer files, so no target holds libkomira's directory and the engine. Its case
  list and DuckDB answers are unchanged.
- The SQL task tree (`python/docs/sql_tasks`, the SQL form of the pages of
  [task_examples_languages.md](task_examples_languages.md)) is run by the SQL process: each
  folder's `example.sql` and each probe is a target of `sql_task_examples`
  (`src/sql_shell/task_examples.bzl`), which runs `komira-sql -f example.sql` over a copy of the
  file in an empty folder and holds its output to `expected_output.txt`, or, for a probe, its
  refusal to `probe_<name>.error.txt`, byte for byte.
- Benchmarks: the TPC-H and h2o query text (`src/bench_corpus`) stays as data. `bench_plans`
  feeds each query to the SQL library at build time and stores its plan; the komira arm of
  `src/sql_shell/bench_runner` (`StoredPlanArm`, `--plans`) runs the stored plan of each
  `query.key()`, so the engine is measured without the parser, and `bench_plan_answers` holds each
  answer to DuckDB's. The TypeScript lane runs per-query frame programs, as its polars lane does; the
  Python lane runs per-query frame programs too (`python/bench_lane/queries_komira.py`), as its
  pandas lane does ([decision 8](#4-decisions)).

### 2.4 What moves where, by package

| package | today | after |
|---|---|---|
| `src/sql` | parse, bind, catalog and function table, linked into `libkomira` (through `src/so`) and `sdk_exec` | the SQL library the SQL process uses; done in ABI 2.0: it leaves `libkomira` and `sdk_exec` |
| `src/sql_shell` (new) | - | the SQL process (its interface as the endpoint design defines it) and the conformance runner |
| `src/sdk_exec` | `engine_sql` (`run_sql`), `engine_catalog`, `engine_plan`, the partitioned write | done in ABI 2.0: keeps `engine_plan`, lowering, execute, write; `engine_sql` (`run_sql`), `engine_catalog` and the context's catalog leave; the partitioned write stays and is driven by `WireWriteTarget` |
| `src/so` | the exports of `src/so/abi/komira.tsv`, SQL helpers in `sources.mojo` and `bindings.mojo`, a dependency on `//src/sql` | done in ABI 2.0: plan-only exports; the session holds the bound Parquet sources in a map of its own; the `//src/sql` dependency removed |
| `src/plan_wire`, `src/plan_proto` | shared | shared; gain the remote-source scan (a location and a `WireSourceAccess`), the lazy Hive scan and partition columns on write |
| `src/optimizer`, `src/plan_ir`, `src/plan_expr`, `src/lowering` | shared | unchanged |
| `python/komira` | done (removed 2026-12-29): `Session.sql`, `register_parquet`, `register_csv`, `register_json`, `register`, `add_sql_binding`, `ParseError`, `BindError`, `_run.run_sql` were removed | frames only; sources by `komira.files` in readers; the SQL error classes are removed |
| `node/` | done (removed 2026-12-28): `Session.sql`, `registerParquet`, `registerCsv`, `registerNdjson`, `addSqlBinding` and the addon's SQL calls were removed; the package is a frame API over the plan-door addon calls | frames only |
| `src/komira` (Mojo SDK) | done (removed 2026-12-08): `Session.sql`, `add_sql_binding` and `_lib.run_sql` were removed | frames only; verbs added |
| the conformance corpus package | visible to the SQL process's package (the Node runner is deleted) | visible to the SQL process's package |

### 2.5 Shipping

`libkomira` stops carrying a SQL parser, so it gets smaller and builds faster. The SQL process is a
separate release artifact. It is not inside the Python wheel or the npm package ([decision 9](#4-decisions)).

## 3. Order of work

Rule for every slice: one pull request; it adds before it removes; every test that exists before
the slice still exists, or is moved with its subject and shown green in the new place in the same
pull request. Main stays green.

| # | slice | test that proves it |
|---|---|---|
| 1 | `komira_plan_stream_run` in the ABI (minor version) | C driver test: start a plan, cancel it, see the cancel error; the progress callback fires. The same cases as the SQL cancel tests today (`src/so/tests/c/abi_driver.c`, `src/so/tests/test_sql_cancel.mojo`), run through a plan. |
| 2 | Python and Mojo frame terminals take a run handle: cancel and progress for frames | the Python cancel and interrupt tests that use `sql` today (`python/tests/test_sql_cancel.py`, `test_sql_interrupt.py`), rewritten to a frame; each fails if the handle is not passed. |
| 3 | A plan scan carries a location and a `WireSourceAccess`; the codec accepts object-store and HTTP sources and the lazy Hive scan; `komira_bind_source` added beside the old name | codec round-trip tests; a plan-door test that reads a fake object-store source with credentials; the existing binding tests pass through both names. |
| 4 | `WireWriteTarget` gains partition columns; the engine writes by plan | a plan-door test writes a partitioned dataset and reads it back, with the same data as the SQL partition-by test (`src/sql_shell/tests/test_run_sql_copy_partitioned.mojo`). |
| 5 | `src/sql_shell` library: SQL text to plan bytes to the plan door, in process; catalog and footers owned by the library | new test: every case of a small corpus slice runs through the old `run_sql` and the new path, bytes equal. |
| 6 | Differential test over the full corpus (old path against new path) | green over all cases; list lines equal. A binder change that alters any case's answer turns it red. |
| 7 | The SQL process: its interface as the endpoint design defines it, cancel of a running query, `CREATE TABLE AS` | process tests: a client sends SQL and gets the answer; a syntax error reports line and column; cancelling a long query cancels it; the further tests the endpoint design names. |
| 8 | Conformance runner in the SQL process's package; corpus visibility changed; the Node runner was removed with SQL from the TypeScript package | the full corpus through the SQL library and the plan door equals the committed answers and lists. |
| 9 | Move `test_run_sql_*`, `sql_e2e` and the Mojo DuckDB tests to the SQL process's package; the benchmark runner uses stored plans | the moved tests pass in the new place; benchmark answers equal DuckDB answers. |
| 10 | Frame gaps that SQL-only examples need, as each is built ([section 3.1](#31-frame-gaps-that-sql-only-examples-show)) | each item: a frame test with a DuckDB or committed answer, plus a probe that fails if the verb is removed. |
| 11 | TypeScript frame API and plan-door addon call | the same program in Python and TypeScript produces byte-equal plan bytes (golden files); results equal a DuckDB answer. |
| 12 | Remove SQL from the Python SDK, then TypeScript (done), then Mojo (three pull requests). Tests that used `sql` as an oracle use frames and committed answers. Examples and quickstarts become frames. | the SDK's own tests; the installed-package smoke test (`python/smoke`) runs a frame quickstart; the exact public-name test (`python/tests/test_load.py`) holds the new `__all__`, without the SQL error class names. |
| 13 | Done (ABI 2.0, 2027-01-01). ABI major version: remove `komira_sql_*`, `komira_add_sql_binding`, `komira_register_*`; drop `//src/sql` and `engine_sql` from `libkomira` and `sdk_exec` | the exact export list of the `libkomira` target (`exports_exact`) is red if a removed name returns; a new dependency-closure test is red if `libkomira` links `src/sql`; all other suites unchanged. |
| 14 | Done. Release the SQL process artifact: `komira-sql`, an archive for the platform, and `komira_sql`, a conda package, rows of release/artifacts.textproto that are not members of `komira_all`; its page, [sql_shell.md](../sql_shell.md) | install test: install the artifact, run one query (`//src/tests/e2e/komira_sql_install_e2e`: each artifact installed into an empty prefix answers a query; every console block of the page runs as shown with the installed program). |

Slices 3, 4 and 10 are independent of 5 to 9 and can run in parallel. Slice 12 waits for 1 to 4
([decision 11](#4-decisions)). Slice 13 waits for 12 and for the last SDK caller.

### 3.1 Frame gaps that SQL-only examples show

These are things a user can write in SQL and cannot write as a frame today. Only the first three
block slice 12 ([decision 11](#4-decisions)):

1. Cancel and progress on frames (slices 1 and 2).
2. Reading object-store and HTTP sources with credentials in frame readers (slice 3).
3. `partition_by` on frame writes (slice 4).

Every other gap is closed as it is built, or the example that needs it moves to the SQL process. The
gaps known today, in `python/komira`:

- Date and timestamp arithmetic at the frame level: differences, adding days, building from epoch.
  The plan has interval arithmetic; the frame verbs are not all there.
- String functions: `.str.split` without `n` (`expand=True`), `.str.rsplit` and `.str.rpartition`
  are refused by name; `+`, `.str.cat`, `.str.strip`, `.str.split` with `n` and `.str.partition`
  are built from the plan's `concat`, regular expressions and CASE.
- Range (non-equi) joins.
- `quantile`. Median, standard deviation and variance exist today.
- `where`, `mask`, `cut`, `pivot`, `pivot_table` and `crosstab` are built, and so is `between`. The
  pivots run the plan of the distinct values at the call
  (see [pivots whose output columns are decided by the data](schema_deciding_breaker.md)).

## 4. Decisions

1. **The SQL library and the SQL process live in komira, the process as `src/sql_shell`, beside
   `src/sql`, which becomes the library the process uses.** The binder needs the Mojo plan types and the `plan_wire`
   encoder the engine decodes with, so it cannot drift from the engine's type rules, and a package
   in another repository cannot depend on Mojo libraries here today.
2. **A plan scan carries the source's location and a `WireSourceAccess` (credential name,
   endpoint, region), never a secret and never a session binding name; the session holds the
   credentials by name.** This is [decision 4 of sources, credentials and writes](credentials_and_writes.md#4-the-plan-a-location-and-a-credential-name-never-a-value). A plan can be rendered, stored and sent:
   a secret in it would travel with it, and a binding name means different sources in different
   sessions, so a reader of the plan could not tell which. The session already holds sealed
   credentials (`komira_credential_seal`), and a credential name is all a scan needs to reach
   them.
3. **`komira_bind_source` is added, and `komira_add_sql_binding` (ABI 2.0 removed it, 2027-01-01) is kept until the one ABI major
   bump at the end.** Binding a name to a source on the session is not a SQL thing, so the call
   gets a name that does not say SQL; the binding name stays on the session and never enters a
   plan (decision 2). Keeping the old name until the end keeps every caller working while the SDKs move.
4. **There is one ABI major bump, last, when no SDK calls the old names.** All additive work lands
   first in minor versions; removing once means callers break once, and only after nothing calls
   what is removed.
5. **Arrow-table registration is dropped, not replaced.** A frame from Arrow needs an in-memory
   source in the plan, which the codec refuses on purpose; `komira_register_arrow_stream` (removed in ABI 2.0, 2027-01-01) only
   filled a name table for SQL, and nothing after the split reads that table.
6. **`CREATE TABLE AS` runs in the SQL process, with no engine change and no create arm in the
   plan.** The plan format stays free of a create arm, and the engine does not change. How the
   process holds the new table is defined by the endpoint design (section 1.4).
7. **No SQL in any SDK (owner decision); users use the SQL process.** The SDKs speak frames and
   plans only, so there is one way to build a query in each language and one SQL implementation,
   the SQL process.
8. **Benchmarks: stored plans for the engine lane, frame programs for the language lanes.** The
   engine lane runs plans the SQL library made at build time, so it measures the engine without
   the parser; the Python and TypeScript lanes run per-query frame programs, as their pandas and
   polars lanes already do.
9. **The SQL process is a separate artifact, not in the wheel or the npm package.** The SDK
   packages shrink, and the SQL process can be released on its own.
10. **No deprecation release: one release removes SQL, with a changelog line that points to the
    SQL process.** The packages are young; a release where `sql` still works and warns delays the C API
    change for no user gain.
11. **Only three things block SDK removal: cancel and progress on frames, credentialed sources in
    frame readers, and `partition_by` on frame writes.** Every other frame gap is closed as it is
    built, or its example moves to the SQL process. These three are the ones a user of `sql` relies
    on today that a frame cannot do at all and the SQL process cannot stand in for inside a program.

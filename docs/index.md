# Documentation index

The canonical docs: each row names what one doc is the authority FOR. When a doc and the code
disagree, the code is what runs; when two docs disagree, the one listed here wins for its row.
The rows are in the order `LC_ALL=C sort -f` gives their lines (byte order, case folded), here
and in the table of design docs below, so a new doc's row goes in its sorted place and two changes
that each add a doc edit different lines.

| Authority for | Doc |
|---|---|
| Adding a plan vocabulary member without conflicts (design, not built): an open claim file per wire number that lands before the work starts, every declared number as a file, what is left to the design that stops committing generated code, a pull request that adds a member and how two of them merge, the order of work | [design/plan_vocabulary_without_conflicts.md](design/plan_vocabulary_without_conflicts.md) |
| Benchmark programs as a mopm package: `bench`, programs shipped as source and built on the user's machine, the one `RESULT` line and its contract, the strict command line, exact operation counts, the installed source held to the tested bytes, and what the README e2e reader and the buildrules pin learn | [design/benchmark_programs.md](design/benchmark_programs.md) |
| Build self-tests (design, not built): dissolving `tools/build/tests/run_tests.sh` into targets, Zig unit tests next to each tool, and one Zig test target per buck2-driving scenario under `//tools/build/selftest`; the inventory of every check, its bucket and planted mutant, and the slice plan | [design/build_selftests.md](design/build_selftests.md) |
| Columnar memory: Arrow buffers, columns, batches, IPC and the C Data Interface | [design/columnar_memory_and_arrow.md](design/columnar_memory_and_arrow.md) |
| Contacts and CRM (design, not built): address books, cards and contact groups modelled after Outlook and Apple Contacts, the CRM entities, the stored rows, keys and uniqueness, the change feed, erasure, and the authorization resource kinds | [design/contacts_and_crm.md](design/contacts_and_crm.md) |
| Continuous integration: the one job, the runner on the farm, approving a fork's run, farm access | [ci.md](ci.md) |
| Coverage census: each library's line and branch coverage, ranked, files no test compiles, and the metrics each package holds at the 99% target (the doc is a build output, `./buck2 build //:coverage_census --show-output`) | [tools/build/coverage/census.md](../tools/build/coverage/census.md) |
| Databases: the backend-neutral Database trait and its operations, row types, SQL rendering, pools, migrations, and the SQLite and Postgres drivers | [design/databases.md](design/databases.md) |
| Developer setup: buck2, the build farm, running the tests | [DEVELOPMENT.md](../DEVELOPMENT.md) |
| Every native file the Python wheel carries (the Mojo runtime libraries included) with the third-party code inside it, its licence and where NOTICE reproduces the notice; what the wheel does not carry; telemetry and network behaviour | [design/wheel_licence_audit.md](design/wheel_licence_audit.md) |
| Generated sources: why the output of the AWS, Google Cloud and proto generators is committed and checked for freshness (options weighed, the single-path rule, the line limit, the coverage exclusion, the transition ledger, when to reconsider) | [design/generated_sources.md](design/generated_sources.md) |
| How the stores stack (design, not built): one commit layer, a shared table layer with row ids and two delete forms, derived indexes bound to a snapshot, topics and the table store as a tail plus a base, six named compaction operations, Iceberg as an export | [design/storage_stack.md](design/storage_stack.md) |
| HTTP authentication and authorization: bearer-JWT verification and trust anchors, JWK Set fetching, the `Principal`, client credentials, the remote decision point (AuthZEN) contract and its safety conditions, the decision cache, the flags and the 401/403/503 failure modes | [design/http_auth.md](design/http_auth.md) |
| HTTP: the HTTP/1.1 and HTTP/2 client and server on one reactor, request parsing and response framing, middleware and routing, gRPC serving, connection pooling and reuse, outbound time budgets, and TLS over s2n-tls | [design/http.md](design/http.md) |
| Iceberg tables in the user's catalog (design, not built): the REST create and commit requests, one commit step by step (requirements, 409 retries, unknown outcomes, cleanup, idempotency), what komira writes (paths, field ids, types, transforms, metrics), pruning by partition and bounds, the Iceberg arm of the write target and who commits, the SQL and Python surface, the error tokens and the order of work | [design/iceberg_tables.md](design/iceberg_tables.md) |
| Installing the Python package from PyPI: the platforms and what it needs, the first program and what it prints, what does not work yet, troubleshooting | [install.md](install.md) |
| Logging, spans and metrics: record rings and drains, log levels, sinks, EXPLAIN ANALYZE and series metrics, and the access-gated log and metrics read routes | [design/logging_and_telemetry.md](design/logging_and_telemetry.md) |
| Login system (design, not built): sessions, passwords, email codes, TOTP per organization, API keys, five-minute identity tokens, live permission checks with an allow-only cache, device login, users, organizations, memberships and invites; what goes to komira and what to komira-work, and the port slices | [design/login_system.md](design/login_system.md) |
| Lowering and running a bound plan (built; the design as written, with what each step built): `lower(plan, host_profile, inputs)` and the cutter into pipelines, the target IR for the first slices, `lowering` and `pipeline_exec`, the batch driver, the closed registry of untyped sinks, `EngineContext` and `EngineOptions`, `run_sql` and the `read_parquet` footer reader, the MVP (TPC-H Q1 and Q6) and the order after it, testing against recorded answers | [design/lowering_and_pipeline.md](design/lowering_and_pipeline.md) |
| Mojo safety: pointers, origins and the Mojo 1.0 spellings | [design/mojo_safety_and_idioms.md](design/mojo_safety_and_idioms.md) |
| Native code in conda packages (plan, not built): each library ships its own shared library, how Mojo links them, per-library state, system codecs, built once and checked at install in beta, the ordered slices; supersedes the earlier plan of one shared library for all of komira's C | [design/native_packaging.md](design/native_packaging.md) |
| Object storage: store traits and conditional writes, local and in-memory stores, the CAS manifest and the primitives built on it, the presigned-URL seam | [design/object_store.md](design/object_store.md) |
| Object-store URLs (design, not built): reading, writing and listing `s3://`, `gs://` and `az://` from Python and SQL, as ordered slices over the sources-and-credentials model: the store library per store, the provider chains, the DuckDB, pandas and polars surfaces it mirrors, `glob()`, testing against stand-in servers, and when the catalogue status of the four cloud-storage tasks may change | [design/object_store_urls.md](design/object_store_urls.md) |
| Per-ISA variants of libkomira (design, partly built: the variant links, the `VARIANTS` manifest and the Python selector exist; the wheel's copy of the directory, the Node selector and `target_features` in the compile do not): the CPU levels each platform ships (x86-64-v2, v3 and later v4; one Apple silicon build; generic and Neoverse N1 on arm64), the self-contained directory's `VARIANTS` manifest and layout, how the build links one library per level, how the Python and Node loaders pick the highest one the CPU runs, and the size cost | [design/isa_variants.md](design/isa_variants.md) |
| Pivots whose output columns are decided by the data (design, not built): which operations are of this kind, the decision for the SDK route (a pivot verb runs its long-form aggregate when called, holds the small result in the session and builds the wide plan over it), what the user sees, the cap on distinct values, the pandas-shaped `pivot_table`, `crosstab`, `pivot` and `unstack`, the polars `LazyFrame.pivot`, SQL `PIVOT`, what the route cannot do, the engine-level breaker not taken, and the slices | [design/schema_deciding_breaker.md](design/schema_deciding_breaker.md) |
| Port audit: where each package of the earlier tree's SDK path went, file by file (moved, replaced, dropped or gap), the gaps and their tasks, and the audit of the 236-package category split | [design/port_audit.md](design/port_audit.md), with per-package tables under design/port_audit/ |
| Product coverage: which plan capability each surface's end-to-end tests exercise, the matrix ledger, and the census | [surface_capability_matrix.md](surface_capability_matrix.md) |
| Program sources in the coverage census: a `bins` entry of `mopm.toml` left out of the numbers, the strict manifest reading, the build-graph evidence that a test runs the program (`UnrunProgram`), the report and the library gate | [design/coverage_program_sources.md](design/coverage_program_sources.md) |
| Protobuf and gRPC: .proto-to-Mojo code generation, protobuf wire primitives and proto3 JSON codecs, well-known types, the gRPC and Connect client and its retries, the Connect server | [design/protobuf_grpc_and_codegen.md](design/protobuf_grpc_and_codegen.md) |
| Query semantics: what a logical plan must return (NULLs in logic, aggregates, joins and sorts; arithmetic edges; casts; strings; result types; window functions), governed by one rule, same SQL, same result as DuckDB, with every item marked MATCHES, REPRESENTATION DEPARTURE, PARITY GAP or EXTENSION | [design/query_semantics.md](design/query_semantics.md), [result types](design/query_semantics_types.md), [further items](design/query_semantics_more.md), [scans](design/query_semantics_scans.md), [rulings, parity gaps and code status](design/query_semantics_rulings.md) |
| Reading an Excel (.xlsx) sheet as a table (design, not built): which files and parts are read, how a date is recognised (number formats, the 1900 and 1904 systems), the new `zip` and `xlsx` libraries and the additive streaming entries in `zlib` and `xml`, streaming a sheet larger than memory with the shared strings bounded before any cell is read, the cell types per column, `read_xlsx` and `read_excel` with what each refuses, testing with no Excel, the owner's decisions and the slices | [design/excel_read.md](design/excel_read.md) |
| README API coverage: which public symbols the README examples use, its ledger, and the census | [readme_api_coverage.md](readme_api_coverage.md) |
| Shuffle through an object store: hash partitioning, map segments, the seal that closes the map phase, claiming and reading reduce partitions exactly once, and reaping epochs below the slowest consumer | [design/shuffle.md](design/shuffle.md) |
| Sources, credentials and writes (design, not built): one binding model for every SDK: sources as objects (`komira.files`, `komira.iceberg`, frames), named credentials, a SQL name bound on the session with `add_sql_binding` or for one `sql()` call, the binder over a statement and its bindings, the plan carrying a location and a credential name and never a value (one named exception: a presigned URL's query string, in a plan that stays in the process), who binds credential names locally and on a job manager, cache identity, the libkomira calls, `https://` reads, `COPY ... TO` and catalog writes, and the error codes | [design/credentials_and_writes.md](design/credentials_and_writes.md) |
| Storing a graph over data (proposed, not built): Iceberg tables with a delta tail and derived CSR, text and vector indexes, the earlier comparison with search splits, and how other systems store knowledge graphs | [design/data_graph_storage.md](design/data_graph_storage.md) |
| Streamed results (design, not built): a caller who asks for a stream gets a query's batches as the engine makes them, each dispatch of the last pipeline run when the reader asks and bounded in claims and bytes, while `sql()` keeps returning the whole answer; the bound and the context's one budget, order, `LIMIT`, what cannot stream and what runs materialised inside the stream, late errors and their code on the run handle, cancel and early release; what the earlier engine streamed and that its results never did; `komira_sql_open` and `komira_plan_open` over the Arrow C stream; `Session.stream` in Python and Node, `read_csv(chunksize=n)` and the polars terminals; streamed writes; the tests, the pull requests that build it, the decisions taken, and a `read_csv(chunksize=n)` chunk as a `pyarrow.Table` | [design/streaming_results.md](design/streaming_results.md) |
| Text and row formats: reading and writing CSV, Avro and ORC files (CSV dialects and schema inference, parallel decode, per-format compression framing, ORC skipping) and the XML codec | [design/text_and_row_formats.md](design/text_and_row_formats.md), [schemas, codecs and skipping](design/text_and_row_formats/schemas_codecs_and_skipping.md) |
| The async runtime: the reactor, per-worker event loops and wakes, fork-join dispatch, spawned tasks and join handles, waiting on I/O as explicit state machines, cooperative cancellation, and the Runtime trait and its conformers | [design/async_runtime.md](design/async_runtime.md) |
| The build tooling, and using komira from another repository | [tools/build/README.md](../tools/build/README.md) |
| The cryptographic primitives over AWS-LC, and certificate chain validation | [design/crypto_and_tls.md](design/crypto_and_tls.md) |
| The end-to-end tests | [tools/build/tests/README.md](../tools/build/tests/README.md) |
| The engineering rules every change is written to and reviewed against, each with an id (the shared core, the language rules, komira's own) | [AGENTS.md](../AGENTS.md) |
| The environment relay (design; stage 1, the move, is built): the ticket format and the checks the relay makes against the issuer, the six calls (grant, publish, send, bridge, close, list) as HTTP and as Mojo library calls, the signal frame that marks a view stale, the at-most-once rule, connection and size limits with the first deployment's sizing, the flags, and the move of the code into this repository | [design/environment_relay.md](design/environment_relay.md) |
| The knowledge graph port (design, not built): the packages that bring the data-graph store, ingest and read path into komira, the seams, the engine dependencies of each and the order of the pull requests | [design/knowledge_graph_port.md](design/knowledge_graph_port.md) |
| The knowledge graph: not here yet, and what replaces it until then | [knowledge_graph.md](knowledge_graph.md) |
| The libkomira calls that run a query (port; the two calls are built, the abort containment is not): `komira_sql_stream` (ABI 1.3) and `komira_plan_stream` (ABI 1.8) ported from the earlier SDK, the result as a caller-allocated Arrow C stream that outlives its context, in-process optimize of an authored plan, which SDK surface calls which entry, abort containment at the boundary, the earlier calls not carried, and what is new relative to the earlier ABI | [design/libkomira_run_abi.md](design/libkomira_run_abi.md) |
| The Mojo rules | [tools/build/mojo/README.md](../tools/build/mojo/README.md) |
| The Mojo runtime libraries from PyPI's `mojo-compiler` 1.0.0 wheels against the pinned conda package: layout, per-library hashes, what differs, why the Python wheel carries the pinned libraries itself, what happens with two Mojo runtimes in one process (four load orders, build ids), and the licence of the three files | [design/mojo_runtime_pypi_vs_conda.md](design/mojo_runtime_pypi_vs_conda.md) |
| The notification service (design, not built): the port of the earlier tree's notifications and what is new, rule by rule with the case behind each (one notification per dedupe key, per-person inbox rows and read state, no customer text, content-blind best-effort push, the device registry, mail from an outbox, the shared states for faults, history), the API, how existing producers map onto kinds, which parts go to komira and which to the service's own repository, and the slices in order | [design/notification_service.md](design/notification_service.md) |
| The optimized plan (design, not built): `OptimizedPlan`, the serializable optimized logical plan a client submits, its recorded optimizer decisions, snapshot pins, digest and admission refusals, streaming selected by an `UNBOUNDED` scan, `OptimizedSegment` after a cross-host cut, and its versioning: backward compatibility with no window, checked by a golden corpus; user code in plans (Python and TypeScript UDFs with explicit return types, aggregate UDFs, the environment image); sources, index access paths and graph operators (Iceberg, Delta, topic and row-store pins, text and vector search, index lookup, graph traversal) | [design/optimized_plan.md](design/optimized_plan.md), [design/optimized_plan_udfs.md](design/optimized_plan_udfs.md), [design/optimized_plan_udf_runtime.md](design/optimized_plan_udf_runtime.md), [design/optimized_plan_sources.md](design/optimized_plan_sources.md), [design/optimized_plan_decisions.md](design/optimized_plan_decisions.md) |
| The Python DataFrame surface (design, partly built: the private plan builder and encoder exist, and so do the first part of the pandas-shaped `DataFrame` and the core of the polars-shaped `komira.pl`): two skins, pandas-shaped at `komira` and polars-shaped at `komira.pl`, over one plan builder; every frame lazy; attributes that never fall through to columns; the refusal policy; where pandas, polars and the plan differ; each verb mapped to its row of the surface capability matrix | [design/dataframe_surface.md](design/dataframe_surface.md), [design/dataframe_surface_verbs.md](design/dataframe_surface_verbs.md) (its verbs and refusal tables) |
| The Python package (design, partly built: the SQL-first release under `python/` exists): where `python/` lives, its module names, the first release's SQL-first API (`Session`, `sql`, `Result`), what is carried from the earlier SDK and what is dropped (the SQL-text route, the route switch, environment-variable lookups), `py.typed` and the PEP 639 metadata | [design/python_package.md](design/python_package.md) |
| The search index format and the changes a graph store needs (proposed, not built): several fields per document, per-document deletes and compaction, a vector region, adjacency | [design/search_index_format.md](design/search_index_format.md) |
| The TypeScript package (design, not built): the first release's SQL-first surface over the Node addon (`Session`, `sql`, `Result`), the Arrow C stream read in the addon and handed to `apache-arrow` without a copy, errors and cancellation, the npm packages per platform, which carry `libkomira` and the Mojo runtime in the same self-contained directory as the wheel, the release set and `npm.yml` with trusted publishing, the tests from the installed package and the reuse of the SQL conformance cases, where the Excel SDK port differs, and the decisions for the owner | [design/typescript_package.md](design/typescript_package.md) |
| The Zig compile wrapper (design, not built): one Zig program replacing both `mojo_wrapper.sh` copies, the behaviours it keeps (hermetic environment, the `cc` shim, the CPU-time watchdog and its exit 124, the output checks), the cache impact, the tests and planted mutants, and the Linux-then-macOS rollout | [design/zig_compile_wrapper.md](design/zig_compile_wrapper.md) |
| The Zig gate runner (design, not built): one tool that replaces the gate runners of Mojo and Rust tests, the memory cap, the time limit of a `mojo_test` and the time bounds of coverage and mutation runs; every behaviour to keep, the rule changes, the one cache invalidation, the tests and planted mutants, the rollout | [design/zig_gate_runner.md](design/zig_gate_runner.md) |
| UDF runtimes (design, not built): one interface every language implements to run user-defined functions, the language-neutral UDF reference in the plan, the C ABI over the Arrow C Data Interface, capabilities and statuses, versioning and the conformance corpus | [design/udf_runtime_interface.md](design/udf_runtime_interface.md), [design/udf_runtime_conformance.md](design/udf_runtime_conformance.md) (its conformance corpus), [design/udf_python_worker.md](design/udf_python_worker.md) (the `komira/python` runtime: zygote, workers, supervision, descriptor) |
| What each release of the Python package added or changed: the sections it keeps, and the entries (one file each) no section holds yet | [python/CHANGELOG.md](../python/CHANGELOG.md), [python/changelog.d/](../python/changelog.d/) |
| What komira can do for each of the 100 most common data-analysis tasks, ranked, with the issues that block the rest, and a runnable example with its output per task that has one | [tasks/README.md](tasks/README.md); adding SQL, TypeScript and Mojo examples (design, not built): [design/task_examples_languages.md](design/task_examples_languages.md) |
| What komira is, and the map of its docs | [README.md](../README.md) |
| What the Python package's DataFrames can do, one page per feature, with examples | [python/docs/](../python/docs/dataframe/overview.md) |
| Whether komira can build the three Mojo runtime libraries from Modular's published Apache-2.0 source instead of shipping Modular's binaries: where the source is (by tag, and the state the 1.0.0 binaries came from), what libkomira imports from each, what the source needs to build, what binds a from-source runtime to the compiler, the work as tasks, and Modular's licence texts quoted | [design/mojo_runtime_from_source.md](design/mojo_runtime_from_source.md) |
| Why the build is shaped this way: pinned tools as action inputs, the compiler wrapper and its watchdog, the fixed target CPU, whole-closure deps, vendored C and C++ libraries, one execution platform per OS | [design/mojo_rules_and_toolchain.md](design/mojo_rules_and_toolchain.md) |
| Why the build is the gate: a library's test_srcs gate its published package, the staged test environment, and the build lints as validations (shell, workflows, action pins, endpoints, doc links) | [design/gates_test_welding_and_lints.md](design/gates_test_welding_and_lints.md) |

## Design docs

Each design doc covers one subsystem: what it is for, how it works, why it is
built that way, what must always hold, where the code is, how it is tested,
and its limits. A family's doc lands together with the libraries it describes;
"no design doc yet" marks a subsystem whose libraries are here and whose doc is not.
Each row is one doc of a family, or one subsystem that has none yet.

| Family | Doc |
|---|---|
| agents | MCP and local models: coming with `mcp_server` and `komira_localmodel` |
| applications | [contacts and CRM](design/contacts_and_crm.md) (design, not built) |
| applications | [the knowledge graph port](design/knowledge_graph_port.md) (design, not built) |
| applications | [the notification service](design/notification_service.md) (design, not built) |
| build | [build gates, test welding and lints](design/gates_test_welding_and_lints.md) |
| build | [build self-tests](design/build_selftests.md) (design, not built) |
| build | [task examples in SQL, Python, TypeScript and Mojo](design/task_examples_languages.md) (design, not built) |
| build | [testing the code in our documents](design/documentation_tests.md) (design, not built) |
| build | [the Mojo rules and toolchain](design/mojo_rules_and_toolchain.md) |
| build | [the Zig compile wrapper](design/zig_compile_wrapper.md) (design, not built) |
| build | [the Zig gate runner](design/zig_gate_runner.md) (design, not built) |
| cloud | deploy marks: coming with the cloud SDK libraries |
| cloud | the AWS, GCP and Azure clients and their credentials and secrets: no design doc yet |
| connectors | file-system discovery: no design doc yet |
| connectors | [crypto](design/crypto_and_tls.md) |
| connectors | [databases](design/databases.md) |
| connectors | [HTTP authentication and authorization](design/http_auth.md) |
| connectors | [HTTP](design/http.md) |
| connectors | [login system](design/login_system.md) (design, not built) |
| connectors | [object stores](design/object_store.md) |
| connectors | [protobuf, gRPC and code generation](design/protobuf_grpc_and_codegen.md) |
| core | [columnar memory and Arrow](design/columnar_memory_and_arrow.md) |
| cross-cutting | [Mojo safety and idioms](design/mojo_safety_and_idioms.md) |
| execution and operators | pipelines and morsel dispatch, aggregation, joins, top-N and the kernels: no design doc yet |
| execution and operators | sort and window: coming with the engine libraries |
| execution and operators | [lowering and running a bound plan](design/lowering_and_pipeline.md) (design, not built) |
| execution and operators | [shuffle through an object store](design/shuffle.md) |
| observability | [logging and telemetry](design/logging_and_telemetry.md) |
| plan and optimizer | logical plans and expressions, physical planning, the plan wire format: no design doc yet |
| plan and optimizer | the query optimizer: coming with `optimizer` |
| plan and optimizer | [pivots whose output columns are decided by the data](design/schema_deciding_breaker.md) (design, not built) |
| plan and optimizer | [query semantics](design/query_semantics.md) |
| plan and optimizer | [the optimized plan an SDK submits](design/optimized_plan.md) (design, not built) |
| runtime | the job supervisor and its job report wire: no design doc yet |
| runtime | [the async runtime](design/async_runtime.md) |
| SDK and SQL | the plan-carrier surface: coming with `sdk` |
| SDK and SQL | UDFs, the SQL lexer, parser, syntax tree and binder (`sql`): no design doc yet |
| SDK and SQL | [object-store URLs](design/object_store_urls.md) (design, not built) |
| SDK and SQL | [per-ISA variants of libkomira](design/isa_variants.md) (design, not built) |
| SDK and SQL | [sources, credentials and writes](design/credentials_and_writes.md) (design, not built) |
| SDK and SQL | [streamed results](design/streaming_results.md) (design, not built) |
| SDK and SQL | [the libkomira calls that run a query](design/libkomira_run_abi.md) (port, not built) |
| SDK and SQL | [the Python DataFrame surface](design/dataframe_surface.md) (design, not built) |
| SDK and SQL | [the Python package](design/python_package.md) (design, not built) |
| SDK and SQL | [the TypeScript package](design/typescript_package.md) (design, not built) |
| SDK and SQL | [where a change to the Python package writes](design/python_sdk_change_layout.md) (built) |
| search | [storing a graph over data](design/data_graph_storage.md) (proposed, not built) |
| search | [the search index format](design/search_index_format.md) (the format today, and proposed changes; not built) |
| storage | CDC: coming with its library |
| storage | the file-based Iceberg writer and the catalog client as built, compression codecs, Parquet, an MVCC table store: no design doc yet |
| storage | [Iceberg tables in the user's catalog](design/iceberg_tables.md) (the catalog write path and the pruned scan; design, not built) |
| storage | [reading an Excel (.xlsx) sheet as a table](design/excel_read.md) (design, not built) |
| storage | [text and row formats](design/text_and_row_formats.md) (CSV, Avro, ORC, XML) |

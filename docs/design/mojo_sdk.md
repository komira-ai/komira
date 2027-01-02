# The Mojo SDK: a polars-shaped package over the shared library, and a surface for physical plans

Status: design, partly built. Slice 1, the untyped SDK `komira` with its polars-shaped `LazyFrame`,
and the error package `komira_error`, is on `main` (komira-ai/komira#2578).
Nothing of it is published yet, and the rest is not built. **EXISTS** names code on `main`.
**PROPOSED** is new. Statements the author deduced rather than read are marked *(inferred)*. The
owner's rulings are collected under [Decisions for the owner](#decisions-for-the-owner).

## What problem does this solve?

A Python user runs `pip install komira` and gets frames over their files. The TypeScript
package offers frames over the Node addon ([python_package.md](python_package.md),
[typescript_package.md](typescript_package.md)). SQL text runs in the SQL shell, a program of its
own, not in a package. Both packages reach the engine the same way: through the C
interface of the shared library `libkomira` (`src/so`,
[libkomira_run_abi.md](libkomira_run_abi.md)). A Mojo user has the same now in the repository, and
not yet from the registry. **EXISTS:**
- `src/komira` is the untyped Mojo SDK: `scan_parquet` starts a polars-shaped `LazyFrame`, whose
  `collect()` runs it as a logical plan through the shared library (§1). `src/komira_error` holds
  the one error type both Mojo SDKs raise.
- Slice 4's cancel and progress: `LazyFrame.collect_background()` returns an `InProcessQuery`,
  polars' name for the handle of `collect(background=True)`, with `cancel()`, `progress()`,
  `fetch()` and `fetch_blocking()`, over `komira_run_*` and `komira_plan_stream_run` (ABI 1.12),
  its FFI in `komira._lib`. A cancelled query's fetch raises `QUERY_CANCELLED` and never rows.
- `src/komira` has no SQL call: `Session.sql` and `Session.add_sql_binding` (removed 2026-12-08), which ran SQL text,
  left the SDK in slice 3's SDK-removal step (below, "SQL text is not a Mojo SDK surface").
- Neither is a package on mopm, the registry the release publishes to: both are rows of
  [release/UNPUBLISHED.md](../../release/UNPUBLISHED.md), and no mopm package carries `libkomira`
  yet (§2, §4).
- `src/so/session.mojo` has an internal `Session`: the state behind libkomira's C handle, inside the
  shared library and exported by no package. `komira`'s private `Session` (`komira._session`)
  shares its name in a different package, so a user never sees both.

The owner has said what the Mojo SDKs are:
- **The untyped Mojo SDK is the package `komira`, and it looks like polars.** Its slice 1 is a
  polars-shaped `LazyFrame` (`scan_parquet`, `filter`, `group_by`, `agg`, `collect`) over the C
  interface's logical-plan entry. It calls the shared library through its C
  interface, as the Python and TypeScript packages do, and does not link the engine. Asked whether
  the untyped SDK calls the shared library and does not link the engine, the owner said: "yes we
  did this because compiling the engine was so expensive that it didn't make sense for the untyped
  path to do that".
- **Writing physical plans is a separate, Mojo-only surface.** It looks different from the untyped
  SDK, it has no counterpart in the C interface, and it is the one Mojo surface that links the
  engine's Mojo libraries.
- **The typed Mojo SDK is that surface, `komira_direct`.** Asked whether a typed SDK would exist
  beside the two, the owner said: "the typed mojo SDK is komira_direct". So there are two Mojo
  SDKs, not three.
- **One Mojo.** Every Mojo package is built with the tree's one pinned compiler, and the owner ruled
  that it is Mojo 1.2.0 only. `main` pins 1.1.0 today (`tools/build/platforms/table.bzl`);
  komira-ai/komira#2296 moves the pin to 1.2.0 and drops 1.1.0. No package is built or published
  for two Mojo versions (§7).

**SQL text is not a Mojo SDK surface.** SQL text for Mojo belongs to the separate SQL process design
(komira-ai/komira#2635, open), by the owner's decision of 2026-12-02. `komira` is the frame, and
nothing else. The SDK-removal step of slice 3 dropped `Session.sql` and `Session.add_sql_binding` (2026-12-08,
komira-ai/komira#2705) from slice 1, with their README examples, before `komira` is published
(§11), and rewrote their tests over frames. This document describes only the frame from here on, and names those two calls
only where it says what leaves.

This document records what slice 1 built, designs the rest of both SDKs, and computes what must be
published for each. It adds no code and publishes nothing.

Fixed before this design, and not reopened here:
- **One C interface.** Every language's SDK uses the same calls
  ([libkomira_run_abi.md](libkomira_run_abi.md)). This design adds no call to it. What `komira`
  would want and the interface lacks is listed as a gap in the interface (§1), not built in Mojo
  around it.
- **Sources are values** ([credentials_and_writes.md](credentials_and_writes.md), decision 12).
  The owner prefers one `files` source to a reader name per format. In Mojo the frame reads a
  source, and the `files` value carries a credential (slice 4's `scan_parquet(Files)`).
- **The Mojo rules** of [AGENTS.md](../../AGENTS.md) and
  [mojo_safety_and_idioms.md](mojo_safety_and_idioms.md) hold for every new line.

## Words this document uses

- **the shared library**: `libkomira` (`libkomira.so` on Linux, `libkomira.dylib` on macOS), the
  engine built once as one library with a C interface. The Python wheel carries it today.
- **C interface**: the functions the shared library exports, one row each in
  `src/so/abi/komira.tsv` (ABI 1.17 on `main`).
- **form**: one way to write a program: a language and the part of komira it uses. This is the word
  of the task-examples design ([task_examples_languages.md](task_examples_languages.md)), which
  gives each form its own tree of task examples and its own tab on a task page. Mojo has two forms
  in this design: **Mojo** (the untyped SDK, key `mojo`) and **Mojo direct** (the physical-plan
  surface, key `mojo_plan`).
- **published**: a package on mopm. In the repository that means a member of `PACKAGES`.
- **closure**: every library a library needs, directly or through the libraries it needs.
- **wave**: a group of libraries that can be published together, because every library each of them
  needs is published already or in an earlier wave (§5).
- **FFI boundary**: the one module that holds foreign pointers (the library handle, C strings, the
  Arrow stream) and turns them into Mojo values. The repository's rule is that foreign code is
  called only from the module that owns the foreign resource, behind safe functions.
- **welded test**: a test the build runs before a library's package can exist, so a failing test
  fails the build.
- **install test**: the release's README end-to-end test (`//release/readme_e2e/verify:<name>`). It
  installs the packages into an empty project, the way a user does, and runs the README examples
  against them (§9).
- **logical plan**: the plan of what a query computes, before it is cut into pipelines
  (`komira.plan.v1`). A `LazyFrame` builds one in Mojo and hands it over. (Before ABI 2.0 the shared library
  also turned SQL text into one; the SQL shell does that now.)
- **Arrow C stream**: the standard C struct of the Arrow format (`ArrowArrayStream`) through which
  the library hands back a result in batches.
- **sink**: the step that ends a pipeline and gathers its rows (aggregate, sort, collect, ...).
- **physical plan**: the plan the executor runs: pipelines, the operators in each, and the step that
  ends each pipeline, as data (`physical_plan`). The engine's lowering makes it from a logical plan.
- **tree**: the directory of one form's task examples, with one directory per task.
- **tab**: the part of a task page that shows one form's program and output.
- **slice**: one step of the work, one or more pull requests, that ends with a test showing it works
  (§11).

## The Mojo SDKs

| | Mojo: the untyped SDK, `komira` | Mojo direct, the typed SDK, `komira_direct` |
|---|---|---|
| what the user writes | a polars-shaped `LazyFrame` over files (`scan_parquet`, `scan_csv`, `scan_ndjson`, `filter`, `select`, `with_columns`, `group_by(...).agg(...)`, `sort`, `head`, `unique`, `drop_nulls`, `collect`, `sink_parquet`, `sink_csv`, `sink_ndjson`), run as a logical plan; reads rows back or writes them to a file | the physical plan itself, in Mojo types (`PhysicalPlan`, `PipelineId`, its expressions and aggregates): pipelines, their operators and the step that ends each, run as written |
| when names and types are checked | at run time: `collect` checks a frame's names and types against the files' schema before it sends the plan, and the library binds the plan | the plan's shape when the user's program is compiled; its columns against the files' schemas when the plan is submitted (§5). Schemas as compile-time values are the subject of [komira_direct.md](komira_direct.md) (§6) |
| what it rests on | the shared library's C interface (§1 to §3) | the engine's Mojo libraries, linked into the user's program (§5) |
| what installing it compiles | `komira` and the 19 libraries of its closure (§4); no engine | `komira_direct` and the 93 libraries of its closure (`sdk_exec`, its 91 and `komira_error`), the engine among them; of these, 59 packages are still to publish (§5) |
| built | first: slice 1 is on `main`, not yet published | after `komira` (slices 6 to 10) |

The untyped SDK comes first because the task examples need it and because it needs only four
packages and the shared-native support in mopm (§4). The physical-plan surface needs the engine's
closure published.

## 1. The untyped SDK, `komira`: the page a stranger writes

**EXISTS.** The whole program, the first example of
[src/komira/README.md](../../src/komira/README.md) without the `COPY` that writes its input:

```mojo
from komira import col, scan_parquet

def main() raises:
    var trips = scan_parquet("trips.parquet")
    print(
        trips.filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
```

It prints the answer as a table:

```text
+-------+-------+-------+
| city  | total | trips |
| str   | f64   | i64   |
+-------+-------+-------+
| Lyon  | 42.25 |     2 |
| Paris |   8.5 |     1 |
+-------+-------+-------+
2 rows
```

**EXISTS (slice 2a).** The setup around it, on Linux x86_64 or macOS on Apple silicon, with
`komira-ai/komira` from the registry:

```sh
mopm init --name hello
# in the mopm.toml that init wrote, set [toolchain] mojo to the tree's one pinned Mojo (§7)
mopm add komira-ai/komira
mopm sync
mopm build main.mojo -o main --prefix .mopm/.pixi/envs/default
./main
```

The setup lines are sourced, not invented:
- `mopm init`, `[toolchain] mojo` and `mopm add komira-ai/<name>` are what the release's `prod-add`
  job does as a user ([docs/ci.md](../ci.md), "prod-add").
- `mopm sync` installs the compiler through pixi ([src/bench/README.md](../../src/bench/README.md)).
- The `mopm build ... --prefix .mopm/.pixi/envs/default` line is that README's own way to build an
  installed source.

*(inferred)* Building the user's own `main.mojo` the same way works too. The shared library comes
with the package (§2), so the user installs nothing else. Slice 2a's install test proves it.

### Its names, and the C calls each one makes

**EXISTS.** The package is `komira-ai/komira`, imported as `komira` (`src/komira/src/komira/__init__.mojo`).
Every call that can fail (`scan_parquet`, `scan_csv`, `scan_ndjson`, `files`, `collect` and the sinks) raises `komira_error`'s `KomiraError` by type (`raises KomiraError`). The frame's verbs,
`Expr` and the `Result` accessors do not raise; `collect` reports what the verbs got wrong. Each C
call is one the C interface already has.

| name | what it is | the C calls (ABI version) |
|---|---|---|
| `scan_parquet(source: String) -> LazyFrame` | a frame over local Parquet files: one file, a directory's files, or a glob, made absolute as `files` makes it. It reads nothing | none |
| `scan_csv(source: String, *, separator: String = ",", has_header: Bool = True) -> LazyFrame` and `scan_ndjson(source: String) -> LazyFrame` | a frame over one local CSV or newline-delimited JSON file, made absolute as `files` makes it (a URL is passed as written, for the library to refuse); it reads nothing. A separator that is not one ASCII character is refused | none |
| `LazyFrame`: `filter`, `select`, `with_columns`, `group_by` (to a `LazyGroupBy`, whose `agg` gives a frame), `sort`, `head`, `unique`, `drop_nulls` | each verb returns a new frame and reads nothing; a frame is a `Copyable` value | none |
| `LazyFrame.join(other, on, how = "inner", *, left_on, right_on, suffix = "_right", validate = "m:m", nulls_equal = False, coalesce = None, maintain_order = None, ...)`, `LazyFrame.join_where(other, *predicates, suffix = "_right")` and `concat(items, *, how = "vertical", ...)` | a frame over two frames (a join, `on` or `left_on` and `right_on` each a name or a list of names) or over several (a concat), each with verbs of its own; it reads nothing | as `collect`, with each scan's source read in turn |
| `LazyFrame.collect() -> Result` | builds the frame's logical plan, a `komira.plan.v1.WirePlanEnvelope`, in Mojo from the published `plan_proto`, and runs it in a new `Session` of its own | `komira_parquet_source` (1.11), read by the two-call protocol, for the scan's schema and source; then `komira_plan_stream` (1.8); for a CSV or JSON frame, `komira_csv_binding` or `komira_json_binding` (1.1), read the same way, in place of `komira_parquet_source` |
| `LazyFrame.sink_parquet(path, *, compression = "zstd", ...)`, `sink_csv(path, *, ...)` and `sink_ndjson(path, *, ...)` | run the frame in a new `Session` and write its rows to the file `path`, with polars' keywords; a keyword at a value komira does not write is refused (`ARGUMENT_INVALID`) before any call; `sink_parquet(path, partition_by=[...])` (or one name as a `String`) writes the Hive-partitioned directory `path` instead | as `collect`, with the envelope's write target (version 5, or 7 with partition columns); the library answers one row of `Count` |
| `Expr`, `col(name)`, `lit(value)` and `len()` | a value tree: `==` `!=` `<` `<=` `>` `>=`, `&` `\|` `~`, `+` `-` `*` `//` `%`, `alias`, `is_between`, the aggregates `sum`, `mean`, `min`, `max` and `count`, and `is_null`, `is_not_null`, `fill_null` and `cast`. An Int, Float64, String or Bool beside an `Expr` is a literal | none |
| `Expr.__floordiv__`, `__mod__` and their reflected forms, and `Expr.is_between(lower, upper, closed="both")` | Python's floor division and remainder over Int64 and Float64 (the sign of the divisor; NULL for an integer divisor of 0), and a range test of `closed` "both", "left", "right" or "none", each an `Expr` | none |
| `Expr.str` and `Expr.dt` | polars' string functions `to_lowercase`, `to_uppercase`, `len_chars`, `starts_with`, `ends_with` and `contains(literal=True)`, and the temporal `truncate("1d" \| "1w" \| "1mo")`, each an `Expr` | none |
| `Expr.dt.epoch(time_unit)`, `Expr.dt.total_days()`, `Expr.dt.total_seconds()`, `Expr.str.to_date(format)`, `Expr.str.to_datetime(format, time_unit=)`, and `-` of two Dates or two Datetimes | polars' date functions, each an `Expr`: the difference is a Duration, the totals Int64 (Float64 with `fractional=True`), `epoch` a count since 1970-01-01, and the parsers a Date or a Datetime read by a format or ISO 8601 | none |
| `from_epoch(column, time_unit = "s") -> Expr` | an integer column read as a count since 1970-01-01: a Datetime, or a Date for `"d"` | none |
| `Expr.str.strip_chars`, `strip_chars_start` and `strip_chars_end`, and `+` of two Strings | polars' trims of whitespace or of the characters given, and the join of two Strings (or a String and a literal), NULL where either is; each an `Expr` | none |
| `when(condition).then(value)...otherwise(value)`, `Expr.over(partition_by, *, order_by, ...)` and `Expr.rank(method, *, descending, seed)` | polars' CASE and windows, each an `Expr`: an aggregate inside `over` is its partition's, broadcast over its rows, and one beside a column in `select`, `with_columns` or `filter` is the whole frame's | none |
| `files(location, *, credential, endpoint, region, url_style) -> Files`, and `Files.location()` | a source value; it does no I/O. `scan_parquet(String)` makes its location the same way; `credential` is a `Credential` (`aws_keys`, `aws_profile`, `gcp_token`, `azure_key`, `azure_sas`, `ambient`, `anonymous`) that writes `<set>` for each secret | none: it holds the location, the credential and the `WireBoundSource` bytes |
| `scan_parquet(source: Files)`, `scan_csv(source: Files, ...)` and `scan_ndjson(source: Files)` | a Parquet frame over a local or object-store source: at `collect` or a sink its credential is sealed on the frame's private `Session`, the source bound there as `#frame-source-<n>`, and the plan built over the bound table's Parquet source. CSV and JSON take only a local source, read as a path, and refuse a URL one before the library is called (`BIND_SOURCE_UNSUPPORTED` for an object store, `STORAGE_URL_REFUSED` for any other URL) | `komira_credential_add`, `_set` and `_seal` (1.2), `komira_bind_source` (1.14), `komira_bound_source` (1.15); every library the loader opens (2.0) has them |
| `Result`, and `Result(table)` | the answer of `collect`: `num_rows()`, `num_columns()`, `column_names()`, `table()` (a `ref [self] Table`), and `Writable` for `print` | the stream's batches, read once and released (§3) |
| `KomiraError`, `Stage`, `stage_of` and the codes, from `komira_error` | what each call raises: `stage`, `code`, `step`, `status` and `message` (Errors, below) | `komira_last_error` (1.0), `komira_last_error_code` and `komira_last_error_step` (1.7) |

`Session`, one engine in the shared library, is private (`komira._session`): the SDK-removal step
of slice 3 removed `Session.sql` and `Session.add_sql_binding` (2026-12-08, komira-ai/komira#2705), so a user has nothing to call on
it, and each `collect` and sink opens its own (`komira_ctx_new`, 1.0; `komira_ctx_free` on drop). A frame takes no
engine options until a change needs them, as polars' `collect` takes none. `scan_parquet` takes a
`files` value as well as a path, so a frame reads a remote source with its credential. The behaviour, as the package README states it:
- **The frame follows polars**, and komira's Python frames (`komira.pl`): output names (a column
  keeps its name, an expression takes its leftmost input's, an aggregate its input's, `len()` is
  `len`), `filter(a, b)` keeps the rows where every predicate is true, `with_columns` replaces in
  place and adds after, `sum` over no values is 0, `sort` places NULLs first unless `nulls_last`,
  and there is no row order without `sort`.
- **What `collect` refuses**, at stage `BIND`, before the plan is sent: a column that is not there
  (`COLUMN_NOT_FOUND`, naming the columns), an expression it builds no plan for
  (`EXPRESSION_UNSUPPORTED`, spelled as the user wrote it), and two outputs of one verb with one
  name (`NAME_DUPLICATED`). Operators and aggregates are over Int64, Float64, String and Bool
  columns, `min` and `max` over numbers, and `/`, `//` and `%` are not offered; each such
  expression is refused by name, never answered differently. Slice 3 adds the rest of komira.pl's
  verbs and rules.
- **Options (of the private `Session`; no public call takes them).** `threads` and
  `memory_limit` mean what they mean in Python's `Session(threads=..., memory_limit=...)`. Absent
  means the host's own value, and below 1 is refused before the call
  (`ARGUMENT_INVALID`). An engine that does not start is `CONTEXT_NOT_CREATED`. Nothing reads an
  environment variable for configuration.
- **`files` and `scan_parquet`.**
  - An empty location and one holding a NUL byte are refused. A leading `~` or `~/` is expanded
    through `HOME`, and a relative path is made absolute against the working directory and
    normalized when `files` is called, as Python's `komira.files` does.
  - A URL (`s3://`, `gs://`, `az://`, `abfs://`, `abfss://`) keeps its text, with its scheme
    lower-cased. `files` takes `credential=`, `endpoint=`, `region=` and `url_style=` as Python's
    does and checks them before any call; `scan_parquet(String)` reads local files only and
    refuses a URL, while `scan_parquet(Files)` reads local and object-store files through the
    session's bound source.
- **CSV and JSON, and writing files.** **EXISTS** (slice 3's readers and writers). `scan_csv`
  and `scan_ndjson` read them, with the column types the library infers (`komira_csv_binding`,
  `komira_json_binding`); `sink_parquet`, `sink_csv` and `sink_ndjson` write a frame's rows
  through `komira_plan_stream` with a write target. Names, defaults and refusals are komira.pl's;
  a keyword at a value komira does not write is `ARGUMENT_INVALID` before the call, and what the
  library refuses (a URL, a missing directory) keeps the library's code.
- **Rows and NULLs.** **EXISTS** (slice 3). `unique` (a Distinct over every column, or a
  `row_number` or `count` window per value of a subset) and `drop_nulls` (a Filter of
  `is_not_null`), and the expressions `is_null`, `is_not_null`, `fill_null` (a CASE in polars'
  common type of its branches) and `cast` (komira.pl's dtype names; `strict=False` a TRY_CAST).
  Names, semantics and refusals are komira.pl's.
- **Joins and concat.** **EXISTS** (slice 3). A frame is a plan tree (`Query` in
  `src/komira/src/komira/_run.mojo`): its verbs over one scan, over the join of two frames, or
  over the concat of several. `LazyFrame.join` takes every `how` komira.pl takes (inner, left,
  right, full, semi, anti, cross), on `on` or on `left_on` and `right_on`, each a name or a list
  of names, with `suffix` and `coalesce`; `join_where` is the cross join under a Filter of its
  predicates; `concat` is a Union (`how="vertical"`). The plans are komira.pl's: the right input
  is renamed to polars' names first and a Project over the join gives polars' output columns
  (`_join.mojo`). Names, defaults, semantics and refusals are komira.pl's, each refused when the
  frame is collected or written: before any file is read, the refusals that need no columns (an
  unknown `how`, `nulls_equal=True`, a `validate` other than "m:m", a `maintain_order` other
  than None or "none", keys given wrongly, a concat's `how` other than "vertical"); once the
  columns are read, keys that are not columns or are of two types, how="right" with
  `coalesce=False`, and frames of other columns or types. komira.pl's refusal of two frames of two
  sessions has no Mojo form: a Mojo frame holds no session, and each `collect` runs the whole
  tree in one session of its own, binding each `files` source under a name of its own.
- **Floor division and ranges.** **EXISTS** (slice 3). `//` and `%` build komira.pl's plan: over two
  integers the engine's truncating quotient or remainder with the sign correction (an Int64, NULL
  for a divisor of 0), over a Float64 side `floor(a / b)` and `a - b * floor(a / b)`;
  `is_between(lower, upper, closed)` is two comparisons joined by AND, and a `closed` that is not
  "both", "left", "right" or "none" is refused when the frame is collected (`ARGUMENT_INVALID`).
- **Strings and dates.** **EXISTS** (slice 3). `.str`: `to_lowercase`, `to_uppercase` and
  `len_chars` (the engine's `lower`, `upper` and `length`), and `starts_with`, `ends_with` and
  `contains(literal=True)` (its string tests); `.dt`: `truncate("1d" | "1w" | "1mo")` (the
  EXTRACT of `trunc_day`, `trunc_week` or `trunc_month`, of its input's type). Names, semantics
  and refusals are komira.pl's: a regular expression, another duration and a Datetime with a
  time zone are refused by name.
- **Dates.** **EXISTS**. `-` of two Dates or two Datetimes of one unit (a Duration),
  `.dt.total_days()`, `.dt.total_seconds()`, `.dt.epoch(time_unit)`, `from_epoch(column,
  time_unit)`, and `.str.to_date` and `.str.to_datetime`, which read text by a format or ISO 8601.
  Each is built from the plan's casts, int64 arithmetic, CASE and regular expressions, as
  komira.pl builds it, and its answers are held to the pinned DuckDB's in
  `src/tests/conformance/komira_frame_dates_conformance`. The frame has no timedelta value, so
  nothing adds a length to a date.
- **Trims and joins of strings.** **EXISTS**. `.str.strip_chars`, `strip_chars_start` and
  `strip_chars_end` are a regular-expression replace of every run of the characters at the end or
  ends (Unicode's White_Space when none are given), and `+` of two Strings is `concat` under a
  CASE whose arm for a NULL operand is that operand: the nodes komira.pl builds
  (python/komira/_text.py). `+` of a String and a number is refused by name.
- **Case logic and windows.** **EXISTS** (slice 3). `when(...).then(...).otherwise(...)` (a CASE
  typed as `fill_null`, a NULL value of any type), `over` (an aggregate per partition, a
  partition-by node of its own) and `rank("average" | "min" | "max" | "dense" | "ordinal")`, and an aggregate
  beside a column broadcast over the frame; a window under a sort sorts again on top. Names,
  semantics and refusals are komira.pl's. The windows that read rows in order (`cum_*`,
  `rolling_*`, `shift`, `diff`) are next.
- **Threads.** The C interface allows one thread at a time per context (`libkomira_run_abi.md`,
  §7). Each `collect` opens a `Session` of its own, and a session's calls take `mut self`, so the
  compiler holds a session to one caller at a time. Two sessions share nothing.
- **Faults.** A fault the library treats as fatal ends the process. It does so for Python's and
  Node's callers too ([libkomira_run_abi.md](libkomira_run_abi.md), §8, the fail-fast list).
  Missing codec libraries are not such a fault: the library probes them before each run and
  refuses by name.

### Errors

The owner asked for errors that say where a query failed: "is the error in logical plan parsing? Is
it in logical plan optimization? Is it in building the physical plan? Or is it a runtime error?
Like runtime error would be common to both komira and komira_direct sdk's." The owner then decided
where they live: "we keep komira_error as a package and put all these in there ... It can be linked
to both untyped and typed sdk's."

**The package (EXISTS).**
- `komira_error` is one small package (`komira-ai/komira_error`, `src/komira_error`). It holds the
  error type every Mojo komira package raises, each error with the stage it belongs to. It imports
  nothing.
- `komira` imports it, and `komira_direct` will. They are the owner's "untyped and typed sdk's".
- So an error is one type wherever it comes from, and `komira_direct` does not depend on `komira` or
  on the shared library.

**The stages, onto what the library already reports.** The library tells every refusal's step
(`komira_last_error_step`, ABI 1.7: 1 parse, 2 bind, 3 optimize, 4 lower, 5 execute, 0 none;
[libkomira_run_abi.md](libkomira_run_abi.md)). `komira_error.stage_of(step, code)` maps them onto
the owner's stages.

| stage (`komira_error.Stage`) | the owner's words | the library's steps | examples of codes |
|---|---|---|---|
| `PARSE` | "logical plan parsing" | `parse`, and the decoding of a plan's bytes (no step, with a `PLAN_WIRE_*` code) | `PLAN_WIRE_UDFS_DROPPED`, `PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED` |
| `BIND` | the second half of making the logical plan: names and types resolved | `bind`, which is also where a source's refusals come; `collect`'s own checks | `CREDENTIALS_NOT_FOUND`, `STORAGE_URL_REFUSED`, `COLUMN_NOT_FOUND`, `EXPRESSION_UNSUPPORTED` |
| `OPTIMIZE` | "logical plan optimization" | `optimize` | `OPTIMIZE_UNRESOLVED_SCALAR` |
| `PHYSICAL_PLAN` | "building the physical plan" | `lower`; in `komira_direct`, the checks at submit (§5) | `LOWERING_SINK_UNSERVED`; **PROPOSED** for `komira_direct`: `PHYSICAL_PLAN_COLUMN_UNKNOWN` |
| `RUNTIME` | "a runtime error" | `execute` | `MEMORY_BUDGET_EXCEEDED`, `QUERY_CANCELLED`, `STORAGE_IO` |
| `SETUP` | (before a query runs) | none: the library is not reached or a context is not made; and no step with any other code | `LIBRARY_NOT_LOADED`, `LIBRARY_VERSION_UNSUPPORTED`, `CPU_UNSUPPORTED`, `ARGUMENT_INVALID` |

`BIND` is a stage of its own, as Python had `BindError` beside `ParseError` (removed 2026-12-29). Together `PARSE` and
`BIND` are the owner's "logical plan parsing".

**The types (EXISTS)**, all in `komira_error`
([src/komira_error/README.md](../../src/komira_error/README.md)):
- `Stage`: the six values above.
- `KomiraError`: the one error type every Mojo komira package raises, with `stage`, `code`, `step`,
  `status` and `message`. `code`, `step` and `status` are none when there is nothing to say: an
  error that never reached the C interface has no status. Printed, it is its message.
- `stage_of(step, code)`: the table from the library's step and code to a stage.
- The codes the Mojo packages raise themselves, as named constants: `ARGUMENT_INVALID`,
  `COLUMN_NOT_FOUND`, `CONTEXT_NOT_CREATED`, `CPU_UNSUPPORTED`, `EXPRESSION_UNSUPPORTED`,
  `LIBRARY_NOT_LOADED`, `LIBRARY_VERSION_UNSUPPORTED`, `NAME_DUPLICATED` and `RESULT_NOT_READ`.
  **PROPOSED**, for `komira_direct` (slice 9): `PHYSICAL_PLAN_COLUMN_UNKNOWN`,
  `PHYSICAL_PLAN_RESULT_NOT_ROOT`, `PHYSICAL_PLAN_SINK_UNSERVED` and `PHYSICAL_PLAN_TYPE_MISMATCH`.
  Two of them the executor raises already (slice 8, **EXISTS**), as the code that starts its error
  text, the way the engine names every code (`PHYSICAL_PLAN_SINK_UNSERVED: segment 1 ends in ...`):
  `physical_plan.sink_capability.PHYSICAL_PLAN_SINK_UNSERVED` and
  `physical_plan.result_root.PHYSICAL_PLAN_RESULT_NOT_ROOT`. A plan `lower` built passes both
  checks, so the library never reports them; `komira_error` gets their constants with
  `komira_direct`, the first package to raise them as a `KomiraError`, at its checks at submit.

  The library's own codes keep their names.

**Which package raises which stage.**

| | `SETUP` | `PARSE` | `BIND` | `OPTIMIZE` | `PHYSICAL_PLAN` | `RUNTIME` |
|---|---|---|---|---|---|---|
| `komira` | yes | yes | yes | yes | yes (lowering, in the library) | yes |
| `komira_direct` (**PROPOSED**) | yes (engine options) | no | no | no | yes (its checks at submit) | yes (the same executor, so the same codes) |

- **Where each field comes from in `komira`.** After a status other than 0, `komira._lib` reads the
  three last-error calls of the context before any other call on it. The message comes from
  `komira_last_error`, the code from `komira_last_error_code`, and the step from
  `komira_last_error_step`; the stage comes from `stage_of`.
- **In `komira_direct`.** Its errors come from its own checks or from the engine's raised text. They
  have no `status`, since nothing crosses the C interface.

**What a user writes**, to catch one stage:

```mojo
from komira import scan_parquet
from komira_error import Stage

def main() raises:
    try:
        print(scan_parquet("trips.parquet").select("nosuch_column").collect())
    except e:   # a KomiraError
        if e.stage == Stage.BIND:
            print("not in the file:", e)
        else:
            raise e^
```

**Typed raises (EXISTS).** Every `komira` call that can fail is declared `raises KomiraError`, so `except e:`
gives `e` that type. `tools/build/examples/typed_raises` holds, with no komira code, the uses the
SDK makes of typed raises on the pinned compiler, as the repository asks of a claim about the
compiler. One rule follows from them, and both READMEs state it: a `try` body that calls a komira
function may call only functions that raise `KomiraError`.

**How Python's and TypeScript's classes relate.**
- **Python** picks a subclass by code, then by step:
  - `ParseError` and `BindError` (removed 2026-12-29) matched Mojo's stages `PARSE` and `BIND`;
  - `UnsupportedOperation`, `MemoryLimitError`, `CredentialsError` and `StorageError` are by code,
    and cross the stages (a `MemoryLimitError` is stage `RUNTIME`, a `CredentialsError` is `BIND`);
  - `LibraryLoadError` and `UnsupportedCpuError` are Mojo's `SETUP`;
  - else `KomiraError` (`python/komira/_errors.py`, `_CODE_CLASSES`, `_STEP_CLASSES`).
- **TypeScript** is coarser. Node's `errorClass(status, code)` has no step table and one subclass
  for refusals (`UnsupportedOperation`, else `KomiraError`), and it maps fewer codes than Python
  (`node/src/errors.ts`).
- **What Mojo keeps.** It keeps the code, the step and the message, so a program can match any of
  Python's distinctions. The stage is the owner's grouping.

### `Result`, and `print(result)` when formatting fails

**EXISTS** (`src/komira/src/komira/result.mojo`, `src/komira/src/komira/_display.mojo`).
- **What it holds.** `Result` holds the `arrow.table.Table` read from the stream. `Table` is
  `Movable`, so `Result` lends it by `ref` and does not copy it.
- **How `print(result)` looks.** It writes the result as a table between `+---+` rules: column
  names, a row of short type names, one line per row (at most 20), then the row count (`N rows`,
  with `(showing 20, ... M more rows)` when rows were cut). A NULL prints as `NULL`.
- **The printer.** `_display.mojo` has the layout of `sdk`'s `format_table`
  (`src/sdk/table_display.mojo`), reading a chunked `Table` across its chunks. It is a copy, so
  `komira` prints without depending on `sdk`. *(PROPOSED)* Moving `format_table` into `arrow`, so
  that `sdk`, `komira` and `komira_direct` share one printer, is a change to `arrow` of its own.
- **When formatting fails.**
  - `Writable`'s `write_to` cannot raise at the pinned compiler, so `Result` does not format inside
    `write_to`. It formats the first 20 rows once, when it is made, and keeps the text.
  - A query that ran is never lost to a printing failure. If formatting fails (a date, binary or
    decimal cell has no reader yet), the `Result` keeps the rows and, as its text, one fixed line
    naming the failure: `komira: the result could not be printed: <why>`. The rows stay readable
    through `table()`.
  - `print(result)` writes the kept text, the table or that line, and cannot fail, so the user never
    sees a half-printed table.

### Logical plans

**EXISTS.** The C interface's other way in is a logical plan: `komira_plan_stream(ctx, plan, len,
&stream)` (1.8), with a `komira.plan.v1.WirePlanEnvelope`. Python's DataFrame terminals send one,
and so does `komira`'s `LazyFrame.collect()`:
- `src/komira/src/komira/_plan.mojo` builds the envelope (version 4) from the published `plan_proto` messages
  and encodes it with `proto_codec`, with no I/O; a sink's write target and the version it needs (5,
  or 7 with partition columns) are `src/komira/src/komira/_write_target.mojo`'s;
- the library derives each node's output schema again and compares it
  (`PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED`), so `_plan.mojo` computes each node's schema by the rules
  Python's `komira.pl` encodes, and its header states them;
- `group_by(...).agg(...)` runs as an aggregate of slot columns under the projection that names
  them, as Python's does.

It is the untyped SDK's frame API, not the physical-plan builder of §5. Its names follow Python's
polars-shaped skin ([dataframe_surface.md](dataframe_surface.md)). It adds no library to publish.

### What the C interface does not offer

These are gaps in the C interface, listed for its own design. `komira` does not build around them
in Mojo:
- **`files` over CSV or JSON.** `WireFileSource` has no format field, so a `files` source is
  Parquet. The frame's readers (`scan_csv`, `scan_ndjson`) go through the plan entry instead.
- **A spill directory.** A context takes only a worker count and a memory budget
  (`src/so/README.md`, "Not done").
- **A way to report which Mojo runtime the library was built with.** Python compares the runtime
  libraries' build ids itself (`python/komira/_runtime.py`). A call returning the build's Mojo
  version would let every binding check it the same way (§2).
- **A printer of a result.** The library returns Arrow only. Each SDK prints in its own code.

## 2. How the shared library reaches a Mojo user

**What the package carries, per platform.** The library already exists as the self-contained
directory `//src/so:libkomira[dist]`, which the wheel copies whole into `komira/_lib/`
(`python/BUCK`). `komira`'s welded tests and README examples run against
`//src/so:libkomira[mojo_host_dist]` (**EXISTS**), which is `[dist]` without the three Mojo
runtime libraries the user's own Mojo already has (below). The published package carries the same
files.

| platform | files | built today |
|---|---|---|
| Linux x86_64 | `libkomira.so` alone: the native code is linked into it | yes |
| macOS arm64 | `libkomira.dylib` alone: the native code is linked into it, with install name `@rpath/libkomira.dylib` | yes, on the farm's Macs |
| Linux arm64 | none | no |

Linux arm64, said for each package:
- **`komira`** has no linux-arm64 build because the shared library has none. That is listed with
  the gate's exceptions ([task_examples_languages.md](task_examples_languages.md)).
- **`komira_direct`** does not use the shared library, and it is not built for linux-arm64 either.
  No mopm package is built for linux-arm64 today ([docs/releases.md](../releases.md)), and its
  closure links `awslc`, whose static archive has no linux-arm64 build (`src/awslc/README.md`:
  "Not built: ... the linux arm64 assembly set"). It is outside the gate, so this is no gate
  exception.

**How mopm carries it.** A mopm package used to declare only static archives (`[native.<id>]`,
linked into the user's program) and conda-forge libraries opened at run time
(`[native-dependencies]`). komira-ai/mopm#418 and komira-ai/mopm#419 let a package carry a
provided shared native, a shared library the package builds itself, which mopm installs into the
environment's `lib/`; komira-ai/buildrules#198 pins that mopm and lets `mojo_package` and
`mojo_conda` carry one. In slice 2a (**EXISTS**):
- **One file on Linux.** A package carries one shared native per platform. The native owners' code
  is linked into `libkomira.so` as static archives, as on macOS, and the wheel and the npm package
  take the same one file.
- **The package.** `src/komira` has its `mopm.toml`, `mopm-toolchain.toml` and `mopm.lock`, with
  the one library as its shared native (`[native.komira] kind = "shared"`, `mode = "load"`,
  `provided = true`), as komira-ai/komira#2588 did for its three packages. The release stages it as
  `<subdir>/komira-ai/komira.native/libkomira.so` (`libkomira.dylib` for osx-arm64).
- mopm's limits allow it *(inferred)*: the Linux package file is a few MB, under its 100 MB limit
  per package file and 512 MiB unpacked.

**How `komira` opens it (EXISTS, `src/komira/src/komira/_lib.mojo`).**
- `komira` opens `libkomira.so` (`libkomira.dylib` on macOS) by name, from the loader's search
  path. The installed package puts it in the environment's `lib/`; a program `mopm build` links
  carries `-rpath <env>/lib`, and the install test gives its runs that directory. On Linux the
  install test runs the README examples and both scenarios against the installed library.
- The one file's NEEDED entries are glibc and the Mojo runtime only
  (`//tools/build/package/libkomira:libkomira_single_file_test`), so no C++ runtime has to come
  from the environment or the host.
- The user gives no path and sets no environment variable: configuration is passed in code, not
  in the environment.
- Each `Session` opens the library, and it is never closed:
  - the library is linked `DF_1_NODELETE`, because the Mojo standard library's process-wide
    values must outlive it (`tools/build/mojo/shared_lib.bzl`);
  - the release callbacks of every stream it returns are its own code
    ([libkomira_run_abi.md](libkomira_run_abi.md)).

**One Mojo runtime in the process.**
- The library needs `libKGENCompilerRTShared` and the two runtime libraries it needs in turn. A Mojo
  program has them loaded already.
- The loader matches a needed library by name against the libraries already loaded. So the shared
  library binds to the user's own runtime, and a second copy is never mapped. `komira`'s welded
  tests run exactly that way, against `[mojo_host_dist]`: on Linux in the pull request check, and
  on a farm Mac after merge (below, §9).
- That is safe only for the same build of the runtime:
  - every package is built with the tree's one pinned Mojo (§7), and `komira`'s `mopm.toml` names
    that one version;
  - `mopm add` resolves a package only for the project's Mojo.
  - So a program on another Mojo does not get this build of `komira`.
- Python also compares the runtime's build ids before it loads the library (`_runtime.py`). The same
  check in Mojo waits on the C interface gap of §1: a call that reports the build's Mojo version.

**The CPU.**
- On Linux the library is built for x86-64-v3. **EXISTS:** `komira` reads the CPU's flags before it
  opens the library. On a CPU without them it raises a `KomiraError` with code `CPU_UNSUPPORTED`
  naming the missing flags, where Python raises `UnsupportedCpuError`.
- The variants directory of [isa_variants.md](isa_variants.md) (a `VARIANTS` manifest and an
  x86-64-v2 floor) is built for libkomira (komira-ai/komira#2149). **EXISTS:** the same selector in
  Mojo as in Python, `komira._variants` (`select_variant`), which `open_library` uses for a path in a
  directory with a manifest; its test `test_variants` reads the Python selector's fixtures and table.
  Still slice 5: the package carrying that directory. A mopm provided shared native is one
  `lib<id>.so` per platform, and `komira` opens it by its bare name, so neither the package nor the
  open names a directory yet.

**Licences.**
- `komira` carries no Modular runtime library, so no Modular licence file *(inferred)*.
- It carries the notices of the third-party code inside the library, as the wheel does
  ([wheel_licence_audit.md](wheel_licence_audit.md)).

## 3. The FFI boundary

**EXISTS.** The FFI boundary is one private module, `komira._lib` (`src/komira/src/komira/_lib.mojo`). It owns
every foreign pointer, and its `# FFI-BOUNDARY:` header says who owns and frees each one. Every
`Pointer` in it has an adjacent `# SAFETY:` comment saying why it is sound. It has its row in
`tests/pointer_lint_ffi.tsv`, the pointer lint's list of FFI modules, and so does the stand-in
library its tests open.

| foreign thing | who owns it | who frees it, and when |
|---|---|---|
| the library handle (`OwnedDLHandle`) | a heap slot the `Library` value owns, opened by each `Session` | the slot's memory when the `Library` is dropped; the handle is never closed (§2) |
| the context (`void *` from `komira_ctx_new*`) | the `Session`, as a private `Int` word | `komira_ctx_free`, once, when the `Session` is dropped |
| C strings (a Parquet, CSV or JSON path) | a NUL-terminated copy of the Mojo `String`, built for the call; a `String` holding a NUL is refused first, as Python refuses one | the copy is dropped after the call. The library copies what it keeps |
| `WireBoundSource` and `WirePlanEnvelope` bytes | a `List[UInt8]` from `encode_proto` that the caller owns | dropped after the call; the library copies or decodes them before it returns |
| `WireParquetSource` bytes, and the error text and code (the two-call protocol) | `komira._lib`: it asks for the length, then allocates exactly that and asks again | dropped once copied into a `String`, a `KomiraError` or the decoded source |
| the `ArrowArrayStream` struct | `komira._lib`, allocated on the heap, since a stack slot is not kept alive across the callbacks (as `arrow_ipc`'s `c_data_stream.mojo` records for its scratch structs) | the library fills it only on success. `arrow_ipc`'s `drain_record_batch_stream_table` copies every buffer into a `Table` and calls the stream's `release` once, on every path. Then `komira._lib` frees the slot, on every path |

The checks when a `Session` opens the library:
1. On Linux x86_64, the CPU's flags against x86-64-v3 (`CPU_UNSUPPORTED`), before the library is
   opened.
2. Open the library (`LIBRARY_NOT_LOADED` when the loader cannot).
3. Resolve `komira_abi_version` alone and call it. A major other than 2 is refused
   (`LIBRARY_VERSION_UNSUPPORTED`, naming both versions).
4. Check that every call the package makes is there.

No public name takes or returns a pointer:
- `Session` holds a `Library` value and an `Int`;
- `Files` holds a `String`;
- `LazyFrame`, `LazyGroupBy` and `Expr` hold strings and value trees;
- `Result` holds a `Table` and a `String`;
- `KomiraError` holds strings and an `Int`.

`arrow_ipc`'s `CArrowArrayStream` is a public struct with pointer fields, so `komira` imports it
only inside `komira._lib` and never names it in its own API.

## 4. What `komira` needs published

`komira` imports `komira_error` (for `KomiraError`), `arrow` (for `Table`), `arrow_ipc` (to read the
stream) and `plan_proto` with `proto_codec` (for `WireBoundSource`, `WirePlanEnvelope` and
`WireParquetSource`). `komira_error` imports nothing. **EXISTS:** `[dependencies]` of
`src/komira/mopm.toml` names those five, and `mopm.lock` holds the whole closure:
- `arrow`'s closure: `arrow`, `atomic_alias`, `byte_buffer`, `compression`, `containers`,
  `counters`, `host_probe`, `libc`, `lz4`, `simd_ops` and `zlib`;
- `arrow_ipc`: `arrow`'s closure, plus `async_api` and itself;
- the `plan_proto` set: `encoding`, `json`, `plan_proto`, `proto_codec` and `protobuf`;
- `komira_error`.

All are published except `arrow`, `arrow_ipc` and `komira_error`, which are rows of
[release/UNPUBLISHED.md](../../release/UNPUBLISHED.md) on `main`. So the untyped SDK publishes
**four packages**, in this order, each after the ones it imports:
- `arrow`, then `arrow_ipc`, then `komira_error`: komira-ai/komira#2588 (open) moves them to the
  package layout and into the release;
- then `komira`, in slice 2a, once the Linux library is one file and the package carries it (§2).

Notes on them:
- **Coverage.** The repository holds every package a pull request touches to 99% line and branch
  coverage. komira-ai/komira#2578 measured `komira` and `komira_error` above it, and
  komira-ai/komira#2588's check measures `arrow` and `arrow_ipc` (its "Decisions" give the numbers
  and the query); the pull request that publishes each measures again.
- **Names.** All four are in the registry's `komira-ai` namespace. `arrow` and `arrow_ipc` are
  listed in `release/prod_claimed_names.txt` already. The owner created `komira-ai/komira` and
  `komira-ai/komira_error` on beta and on prod, so publishing waits on no registry step. The pull
  request that adds each to the release adds its name to that file, on its own line in sorted
  order, because its check still holds every release member to it (§5, "Names").
- **Why the plan entry, not `komira_register_parquet` (removed 2027-01-01).** The frame reads
  its source through `komira_parquet_source` and the plan, encoded as protobuf, although
  `komira_register_parquet` (1.1, removed in ABI 2.0, 2027-01-01) took a bare path. Sources are values in every SDK
  (credentials_and_writes.md, decision
  12), and the same `files` value later carries a credential for a remote file, which
  `komira_register_parquet` (removed 2027-01-01) could not. The encoding libraries are published already.

The engine is compiled once, by the release, into the shared library, as it is for the wheel. A
user's build of a program that imports `komira` compiles `komira` and the 19 libraries of its
closure. None of them is an engine library *(inferred: a `.mojoc` holds no machine code, so the
user's build compiles every library it imports)*.

## 5. Mojo direct: `komira_direct`

**PROPOSED.** A separate package, `komira_direct`, imported as `komira_direct`. The name is the
owner's, and so is the ruling that it is the typed Mojo SDK. The user's code
writes the physical plan: the pipelines, the operators inside each one, and the step that ends each
pipeline. The plan goes to the executor as written. There is no binder, no optimizer and no
lowering, so nothing reorders, pushes down, fuses or chooses a sink for the user. Schemas are
run-time values: the plan reads them from the sources when it is submitted.

It looks different from the untyped SDK and has no counterpart in the C interface. It is the one
Mojo surface that links the engine's Mojo libraries, so its user pays the engine's compile time.
Its engine is an `Engine` value of its own, over `sdk_exec`'s `EngineContext`, in the user's
process. It does not use the shared library.

### What exists to build on

All of this is **EXISTS** and public:
- **The physical plan** (`src/physical_plan/physical_plan.mojo`, IR version 21). A plan is a list of
  `SegmentDescPod`, one per pipeline. Each holds a source (`SourceSpecPod`, for example
  `SourceSpecPod.parquet(path, projection, pushed_filter, spec_is_total, fs)`), a chain of
  `MorselOp` (`filter`, `project`, `limit`, `join_probe`), and a sink tag (`SINK_AGG`,
  `SINK_COLLECT`, `SINK_SORT`, `SINK_TOPN`, `SINK_HASH_BUILD`, ...). The sink also has a key type
  tag, an orientation, an order key and its dependencies with their edge tags.
- **The plan as lowering emits it.** `LoweredPlan(segments, params, result_seg_id)`
  (`src/lowering/lowered_plan.mojo`). Its `ParamTable` holds each sink's data by index. For example
  `AggSinkData(group_by_exprs, agg_exprs, output_schema, ...)` (`src/physical_plan/sink_data.mojo`).
- **Expressions.** `Expr` is an owned tree with factories (`Expr.col_ref(name)`, `Expr.col_idx(i)`,
  `Expr.literal(ScalarValue...)`, `Expr.binary(op, l, r)`). `AggExpr(func, child, alias)` holds an
  aggregate (`src/plan_expr`).
- **The executor's entry point.** `run_lowered_plan_with(ctx, lowered, opener) raises ->
  RecordBatch` (`src/sdk_exec/engine_execute.mojo`). It feeds the `ParamTable` to the segment
  builder in index order and runs the segments on the context's workers.
- **A precedent.** `src/pipeline_exec/tests/test_group_agg_plan.mojo` builds a scan, filter and
  grouped-aggregate plan by hand. `src/pipeline_exec/plan_harness.mojo` has its helpers, which are
  test support.

None of those public signatures takes or returns a pointer (§7).

### What the user writes, for one real pipeline

One local Parquet file, scanned, filtered, grouped and aggregated, then printed. In SQL this is
`SELECT city, count(*) AS trips, sum(fare) AS total FROM 'trips.parquet' WHERE fare > 10 GROUP BY
city`. *(PROPOSED; the spelling of list arguments follows whatever the pinned compiler accepts for
lists of the SDK's `Expr`.)*

```mojo
from komira_direct import Engine, PhysicalPlan, parquet, col, lit, count_rows, sum_of

def main() raises:
    var engine = Engine()
    var plan = PhysicalPlan()
    # One pipeline: a Parquet scan, a filter, and a hash aggregate, the sink that ends it.
    var trips = plan.pipeline(parquet("trips.parquet", columns=["city", "fare"]))
    plan.filter(trips, col("fare") > lit(10.0))
    plan.hash_aggregate(trips, keys=[col("city")],
                        aggregates=[count_rows("trips"), sum_of(col("fare"), "total")])
    plan.set_result(trips)
    var result = engine.run(plan^)           # check the plan, then run it as written
    print(result)
```

`engine.run` returns a `Result` of `komira_direct`'s own, over the result batch. It prints the
same `format_table` text as `komira`'s `Result`, by the same rule: the first 20 rows are formatted
when it is built, and a formatting failure keeps the rows and prints one fixed line (§1). So a Mojo
physical plan example prints the same way as a Mojo example. The pipeline's output schema, a
run-time value, is read with `engine.schema_of(plan, trips)` when a program wants it.

Each call maps to the IR, and the builder fills the fields the user does not choose:

| builder call | what it emits |
|---|---|
| `plan.pipeline(parquet(path, columns))` | a `SegmentDescPod` with `SOURCE_PARQUET` and `SourceSpecPod.parquet(path, columns, None, spec_is_total=True)`; its id is its position. The IR says the flag is derived and never declared, so the builder makes it true by what it accepts: one local file (a glob or a directory is listed into `SourceSpecPod.parquet_files` first) |
| `plan.filter(p, e)`, `plan.project(p, exprs, names)`, `plan.limit(p, n)` | `MorselOp.filter`, `MorselOp.project` and `MorselOp.limit` appended to that pipeline |
| `plan.hash_aggregate(p, keys, aggregates)` | sink `SINK_AGG`, with the key type tag taken from the key's type in the run-time schema (`KEY_DTYPE_STRING` here, `KEY_DTYPE_COMPOSITE` for several keys) and always `SINK_ORIENT_COLUMNAR`; lowering may pick `SINK_ORIENT_DICT_ENCODED` from footer facts, which the builder does not read. The `AggSinkData` is appended to `params.agg`, and its `output_schema` comes from the input schema and the aggregate list. `ORDER_ROW_RANGE` is set when a sum or mean is over a float, so the answer does not depend on the worker count |
| no sink named | `SINK_COLLECT` |
| `plan.pipeline(output_of(p))` | `SourceSpecPod.from_sink_output(p)`, with `p` in the new pipeline's `deps` and the waiting edge `EDGE_E3_PUBLISH_WAIT` |
| later: `sort`, `top_n`, `hash_join(build=p1, probe=p2, ...)` | `SINK_SORT`, `SINK_TOPN`, and `SINK_HASH_BUILD` on `p1` with `MorselOp.join_probe` on `p2` |
| `engine.run(plan)` returns a `Result` | reads each source's schema, checks the whole plan (below), builds the `LoweredPlan`, and calls `run_lowered_plan_with(ctx, lowered, LocalOnlyScanFs())` |

The user chooses the shape: how the plan is cut into pipelines, where a filter runs, which sink ends
each pipeline, and which side of a join is built. That is what this surface has and the untyped
SDK does not. The builder
chooses only what follows from those choices.

### What lowering guarantees today, and how the plan builder checks it instead

`lower` builds most invariants by construction. The executor checks part of the rest:
- `check_plan` (`src/pipeline_exec/plan_check.mojo`) runs before any pipeline does.
- `RealBuilder` checks each pipeline as it builds it, after earlier pipelines have already run.
- A few things nothing checks.

A hand-built plan could break any of them, so the plan builder's rule is a check at submit, before
any pipeline runs. A broken plan is refused by name and never crashes. The table shows what the
executor does today with a broken plan and what the plan builder does.

| invariant | today, for a plan `lower` did not build | the plan builder |
|---|---|---|
| IR version, ids equal positions, deps in range and acyclic, edge tags with a policy, the order key only on `SINK_AGG` | named, before any pipeline runs (`check_plan`) | by construction, and `check_plan` still runs |
| the Parquet spec is total | a named refusal at build | by construction (one file, or a listed set) |
| a sink's data index is in range for its sink kind | named, but late (at that pipeline's build) | by construction: the builder assigns the indices and feeds them in order |
| the sink's (kind, key type, orientation) is one the executor serves | named, before any pipeline runs: `check_plan` checks every segment against the capability table (`physical_plan.sink_capability`), `PHYSICAL_PLAN_SINK_UNSERVED` | checked at submit: `PHYSICAL_PLAN_SINK_UNSERVED` |
| a join probe's build pipeline ends in `SINK_HASH_BUILD` | **not checked**: the probe takes whatever the build pipeline published | by construction (`hash_join` names both sides) |
| the result pipeline is published and is the plan's only root | named, before any pipeline runs: `run_lowered_plan_with` refuses a result that is not in the plan, a result another pipeline reads, and a stray root (`physical_plan.result_root`), `PHYSICAL_PLAN_RESULT_NOT_ROOT` | checked at submit: `PHYSICAL_PLAN_RESULT_NOT_ROOT` |
| a column named in an expression exists in the rows that reach it | named, but at the first morsel, inside a worker | checked at submit against the run-time schema: `PHYSICAL_PLAN_COLUMN_UNKNOWN` |
| a column given by position is in range | **unchecked in a release build**: `Slab.__getitem__` is a `debug_assert` only, so an out-of-range ordinal reads out of bounds | the builder's expressions name columns by name and never by position |
| expression types fit (a filter is boolean, a sum is over a number) | partly: aggregate output types at sink build (`check_declared_type`), the rest when a kernel meets the data | checked at submit: `PHYSICAL_PLAN_TYPE_MISMATCH` |
| a sink's `output_schema` agrees with what the sink produces (names, types, nullability) | partly: `check_declared_type`, and a NULL in a non-nullable column at run time | by construction: the builder derives it |
| no logical plan or correlated subquery inside an expression | checked only inside `lower` (the purity gate). The evaluator returns NULL for that tag, so the result would be wrong | by construction: the builder's expressions have no subquery |
| a float sum gives the same answer at any worker count | not checked; lowering sets `ORDER_ROW_RANGE` | by construction (the table above) |

Two changes make this hold:
- **In the executor (EXISTS, slice 8).** The sink capability table is in `physical_plan`
  (`physical_plan.sink_capability`), and `check_plan` runs it on every segment before any pipeline
  runs, after that segment's other checks. `check_plan` and `run_plan` take only the segments, and
  the result segment's id lives in `LoweredPlan`, which `pipeline_exec` does not depend on. So the
  check that the result pipeline exists and is the plan's only root
  (`physical_plan.result_root.check_result_root`) runs first in `run_lowered_plan_with` in
  `sdk_exec`, before anything of the run is set up. Before, a missing result was named only after
  the whole run (`out.take(lowered.result_seg_id)`). A lowered plan passes both checks, and the
  table is the one list `lowering` (which still refuses at `lower`, `LOWERING_SINK_UNSERVED`) and
  the executor share. Each refusal's text starts with its code and names the segment: the triple
  for a sink, the reader for a result another segment reads, the stray root beside the result.
- **In `komira_direct` (PROPOSED).** The checks that need schemas: column names, types and output schemas.
  The builder holds the flowing schema of each pipeline when the plan is submitted, so it can run
  them.

Each refusal is a `komira_error.KomiraError` at stage `PHYSICAL_PLAN` (§1, Errors) whose code is
the name above and whose message names the pipeline, the operator and the column. `komira_direct`
depends on `komira_error` and the engine's closure (below), and not on `komira` or the shared
library.

### What is stable enough to expose, and what is not

The physical IR is not stable, and the design documents say so:
- [lowering_and_pipeline.md](lowering_and_pipeline.md) §2.2 calls it the interim IR and lists six
  changes still to come: `parquet_spec_is_total` goes, the `ParamTable` indices become inline sink
  parameters, `cancel_slot` and `error_slot` go, logical subtrees become pipeline references, a wire
  form replaces the version check, and each pipeline gets a memory budget. Every one of them breaks
  a plan written against today's fields.
- The version check is an exact match. A producer and the executor must be the same build.
- The IR changes about weekly. Commits since 2026-10-01 (`git log --since=2026-10-01 --oneline --
  <dir> | wc -l`): `physical_plan` 12, `lowering` 25, `pipeline_exec` 23.

So:
- **Exposed.** The builder's own vocabulary:
  - `PhysicalPlan` and `PipelineId` (an id, not an `Int`);
  - the sources: `parquet` now, and CSV and JSON later;
  - the operators `filter`, `project` and `limit`;
  - the sinks `hash_aggregate` and collect, then `sort`, `top_n` and `hash_join`;
  - the expressions: `col`, `lit`, comparisons, arithmetic, `and`, `or`, `not`, `is_null`;
  - the aggregates `count_rows`, `count`, `sum_of`, `min_of`, `max_of`, `mean_of`;
  - `Schema` and `RecordBatch` from `arrow`.

  These words name what the executor does: a pipeline ends at the sink that breaks it,
  lowering_and_pipeline.md §2.3. They outlast any one layout of the IR *(inferred)*.
- **Not exposed.** `SegmentDescPod`, `SourceSpecPod`, `MorselOp`, `ParamTable`, sink indices, edge
  tags, `ir_version`, key type and orientation tags, order keys, morsel sizes, the estimates and the
  slots. The builder writes them. When the IR changes, the change updates the builder and its welded
  tests in the same pull request, because `komira_direct` is built in this
  repository. A user's program
  does not change.

One design statement bears on the plan builder. lowering_and_pipeline.md (§2.2, "Exit condition")
says no consumer of the interim IR exists outside `pipeline_exec`, and nothing serializes a
`LoweredPlan`, until the self-contained IR lands. The plan builder adds a second producer, in the
same process and the same build, and nothing serializes its plans. This document reads that as
allowed. Read the other way, as also closing the IR to a second producer, it would make the plan
builder wait for the self-contained IR. That is a question of when, not of what exists at the end,
so this design settles it by the reading above ("What the design decides, and why").

### Which libraries it needs

`komira_direct` links the engine: `sdk_exec` for `EngineContext` and `run_lowered_plan_with`, and
`physical_plan`, `plan_expr`, `plan_ir`, `lowering`, `pipeline_exec` and `parquet_footers` for the
plan and its schemas. So it needs the engine's closure published, which the next section computes.

The executor alone is smaller, computed the same way:
- `pipeline_exec`'s closure is 69 libraries, 45 of them unpublished, with no `sql`, `optimizer` or
  `lowering`;
- `lowering`'s is 21.

The entry point the builder uses needs `EngineContext`, though. That held the SQL catalog (`sql`)
and holds the footer cache (`parquet_footers`, whose closure had `sql` and `lowering`); ABI 2.0 removed the
catalog from `EngineContext`, and the closure measured here is the one before that. A narrower package
would need an execution context outside `sdk_exec`. That is a later refactor, not this design.

### How the plan builder is tested

- **The README example.** The README of `komira_direct` holds the plan above. It writes its input
  file first, with `komira_direct`'s `write_parquet(batch, path)` over `sdk_exec`'s
  `write_parquet_result`, and asserts the rows. So the install test runs it against the installed
  packages.
- **Task pages.** This surface is the form "Mojo direct", key `mojo_plan`. Its tree is
  `src/komira_direct/docs/tasks/`, in its own package, as komira-ai/komira#2495 places a tree, and
  it has its own tab. This path replaces `src/komira/docs/mojo_plan_tasks/` of the text the two
  designs shared earlier, which assumed both forms were one package. A task is shown in that form
  only when the builder can write its plan. Until the builder lands, every task's `mojo_plan` record
  is `not-shown`, with that reason.
- **Welded tests.**
  - The same query through `komira` and through `komira_direct` gives the same rows.
  - Each submit refusal of the table above is asserted by its exact message: an unknown column, a
    filter that is not boolean, a sum over a string, an unserved sink, a result pipeline that is
    not the root, and a pipeline that reads the output of a pipeline that does not exist.
  - Under the executor change (**EXISTS**), a hand-made `LoweredPlan` with an unserved sink and one
    with a stray root are refused before any pipeline runs:
    `sdk_exec/tests/test_run_lowered_plan_checks.mojo`, by exact message with the run's progress at
    0 of 0.

### The engine's closure

#### How it was computed

From the BUCK graph, not estimated:
- `./buck2 uquery "deps(//src/sdk_exec:sdk_exec)" --output-attribute deps --output-format json`
  (a query, not a build), on `main` before slice 6 (after ABI 2.0) for the first table and with
  slice 6 for the second. Since slice 6 the build computes the closure itself: `//src/sdk_exec:sdk_exec_closure_test`
  reads the import names of `sdk_exec`'s `deps` and of their closure from the build's providers and
  fails naming each library of the closure the `deps` lack.
- Then the `deps` attribute was walked transitively from `//src/sdk_exec:sdk_exec`. Only Mojo
  library targets were kept (`mojo_library`, and `mojo_adopted_library` with the deps of its
  `:lib`).
- Test dependencies are left out, because `test_deps` never reach a package.
- For each library the result was matched to `PACKAGES` (published) and to the row of
  `release/UNPUBLISHED.md` (not published, with its reason).

The result:

| | libraries |
|---|---|
| `sdk_exec`'s closure, not counting `sdk_exec` | **95** |
| published (in `PACKAGES`) | 35 |
| not published | 60 |
| of the 60: depends on an unpublished library | 34 |
| of the 60: no README example | 17 |
| of the 60: native dependency pending | 6: `async_rt`, `fs`, `http_core`, `objectstore`, `parquet_codec`, `scan_source` |
| of the 60: none (ready now) | 3: `column_format`, `plan_expr`, `secret_store` |

Three facts about the graph:
- **The declared `deps` were incomplete.** Before slice 6 `sdk_exec`'s own `deps` listed 88 of the
  95. The other 7 (`cgroup`, `decimal_literal`, `op_agg_hash`, `op_fused_kernels`,
  `op_join_build`, `orc`, `retry`) were reached only through its dependencies. A library's `deps`
  must list its full closure. Slice 6 adds the 7, and drops the 4 that no import needs (`http_client`,
  `http_core`, `net`, `uuid`; next fact).
- **The ledger's import lists can be shorter.** For several libraries the "imports" in
  UNPUBLISHED.md (each library's own imports) name fewer libraries than its BUCK `deps` (which hold
  the full closure). Two examples:
  - `sdk`: the ledger names 8, and BUCK adds `agg`, `arrow_ipc`, `expr`, `kernels`, `op_agg_state`,
    `parquet_codec` and `plan_stats`;
  - `pipeline_exec`: BUCK adds 10.

  The order below follows BUCK, so it never publishes a library before something it builds with.
  Some libraries could go a wave earlier by their imports alone.
- **Four of the declared `deps` were there for Iceberg catalogs.** Until ABI 2.0 one module of
  `sdk_exec`, `engine_iceberg.mojo` (`register_iceberg_table`), imported `iceberg_catalog`, which
  brought in `http_client`, `http_core` (with s2n-tls), `net` and `iceberg`. ABI 2.0 removed that
  module (`sql_run` in the SQL shell has its own `register_iceberg_table`), but `http_client`,
  `http_core`, `net` and `uuid` stayed in `sdk_exec`'s `deps`, where no import of it needs them.
  SQL's `iceberg_scan('<path>')` does not need them: `engine_lower.mojo` imports `iceberg_scan`,
  which stays.

#### The recommended closure: without the Iceberg catalog

**EXISTS** (slice 6): `sdk_exec`'s `deps` are the closure of its modules' imports, with no
Iceberg catalog client and no HTTP stack in it.
- ABI 2.0 removed `engine_iceberg.mojo`, so slice 6 has no module to move into a library of its own.
  `src/so/BUCK` lists `iceberg_catalog` and
  `iceberg_scan` among its deps, but no source under `src/so` names `engine_iceberg` or
  `register_iceberg_table`.
- The Iceberg cases of `sql_shell/tests/test_run_sql_engine_internals.mojo` call `sql_run`'s own
  `register_iceberg_table`.
- `http_client` is not a test dependency of `sdk_exec`: the S3 and Azure cases of `test_run_plan_remote`
  run through libkomira, in `komira_engine_linked_conformance`.

The same walk over the imports of `sdk_exec`'s other modules then gives:

| | libraries |
|---|---|
| closure | **91**, plus `sdk_exec` |
| published | 34 (`uuid` leaves the closure) |
| to publish | **57**, then `sdk_exec`, then `komira_direct`: **59 packages** |
| of the 57: depends on an unpublished library | 32 |
| of the 57: no README example | 17 |
| of the 57: native dependency pending | 5: `async_rt`, `fs`, `objectstore`, `parquet_codec`, `scan_source` |
| of the 57: none | 3: `column_format`, `plan_expr`, `secret_store` |
| left out of the physical-plan surface's first package (Iceberg catalogs) | `http_client`, `http_core`, `iceberg`, `iceberg_catalog`, `net` |

The split matters most for `http_core`. It is the one native library with no path in a single pull
request: s2n-tls built on komira's renamed aws-lc (`komira_s2n_*` called by `external_call`) would
become a new `native_library`, and its renaming build runs on linux-x86_64 only today. Leaving it
out keeps the hardest native step off the road to the first physical plan. The untyped SDK reads
Iceberg tables through the shared library meanwhile, since the library links all of this already.

#### Published already (34 of the 91)

`arrow`, `arrow_ipc`, `async_api`, `atomic_alias`, `awslc`, `byte_buffer`, `cgroup`, `clock`,
`compression`, `containers`, `counters`, `crypto`, `dynamic_filter`, `encoding`, `fork_join`, `hashing`,
`host_probe`, `json`, `libc`, `log`, `lz4`, `metrics`, `name_registry`, `parquet_api`,
`plan_proto`, `proto_codec`, `protobuf`, `retry`, `scalar_arithmetic`, `simd_ops`, `spsc_ring`,
`sync`, `trace`, `zlib`.

`sdk_exec`'s `deps` also name `runtime_paths` (published) through the alias
`//tools/build/mojo/runtime_paths`. No source of `sdk_exec` outside `tests/` imports it, so it is a
test dependency. The walk does not count it, and a package lists it under `[dev-dependencies]`, as
`log` does. It stays in the BUCK `deps`, where `sdk_exec_closure_test` sees it as a library of the
closure like any other.

#### In publishing order, as computed over the closure of 86

This section, its table and its counts ("the 56") were computed over the closure of 86, before
slice 6. The closure of 91 that slice 6 leaves holds libraries the table does not have
(`file_binding`, `op_asof`, `orc` and `udf_host`) and no longer holds `sql`, and `arrow` and
`arrow_ipc` (waves 1 and 2) have since been published (komira-ai/komira#2588, §4, slice 2a), so 57
are left to publish.
Slice 7 computes the waves again over the libraries `sdk_exec_closure_test` reads before its first
pull request.

The wave of a library is one more than the highest wave among its unpublished BUCK `deps`. Wave 1
needs only published libraries. Libraries in the same wave do not depend on each other, so they can
go in one pull request or in several. Earlier moves have put five to nine libraries in one pull
request (komira-ai/komira#2006 moved nine).

The columns:
- "reason today" is UNPUBLISHED.md's reason.
- "coverage" is the line coverage in the library's own `coverage_census.tsv`, measured by the census
  of 2026-10-10 (`csv`'s of 2026-10-27). "not measured" means the library has no census file. These
  numbers are old. The pull request's check measures again, and the repository holds every touched
  package to 99% line and 99% branch.
- "unpublished deps" counts the library's BUCK `deps` among the 56.
- "work before or in its pull request" lists the work. No row has a name to claim first: every
  name is in the `komira-ai` namespace ("Names", below).

| wave | library | reason today | coverage | unpublished deps | work before or in its pull request |
|---|---|---|---|---|---|
| 1 | `arrow` | none | 67.8% | 0 | tests to reach 99% line and branch |
| 1 | `phase_timers` | no README example | not measured | 0 | write a README `mojo` example; measure coverage; reach 99% if short |
| 1 | `secret_store` | none | 100.0% | 0 |  |
| 2 | `arrow_ipc` | depends on an unpublished library | 86.1% | 1 | tests to reach 99% line and branch |
| 2 | `column_format` | depends on an unpublished library | 77.6% | 1 | tests to reach 99% line and branch |
| 2 | `exec_types` | no README example | 47.3% | 1 | write a README `mojo` example; tests to reach 99% line and branch |
| 2 | `plan_expr` | depends on an unpublished library | 54.4% | 1 | tests to reach 99% line and branch |
| 2 | `secret_registry` | depends on an unpublished library | 98.5% | 1 | tests to reach 99% line and branch |
| 3 | `column_kernels` | depends on an unpublished library | 67.0% | 2 | tests to reach 99% line and branch |
| 3 | `decimal_literal` | no README example | not measured | 1 | write a README `mojo` example; measure coverage; reach 99% if short |
| 3 | `json_index` | no README example | 100.0% | 2 | write a README `mojo` example |
| 3 | `parquet_codec` | native dependency pending | 96.0% | 2 | package the vendored Brotli decoder as a static archive with a `native_library`, as snappy is; tests to reach 99% line and branch |
| 3 | `plan_stats` | depends on an unpublished library | 57.6% | 2 | tests to reach 99% line and branch |
| 3 | `udf` | no README example | 17.5% | 2 | write a README `mojo` example; tests to reach 99% line and branch |
| 4 | `agg` | no README example | 92.4% | 2 | write a README `mojo` example; tests to reach 99% line and branch |
| 4 | `kernels` | depends on an unpublished library | 52.7% | 4 | tests to reach 99% line and branch |
| 4 | `parquet_writer` | depends on an unpublished library | not measured | 3 | measure coverage; reach 99% if short |
| 4 | `scan_source` | native dependency pending | 63.2% | 4 | package its own C (`native/komira_scan_source_inmem_id.c`) as a static archive; tests to reach 99% line and branch |
| 5 | `expr` | no README example | 100.0% | 4 | write a README `mojo` example |
| 5 | `plan_ir` | depends on an unpublished library | 88.5% | 4 | tests to reach 99% line and branch |
| 5 | `row_format` | depends on an unpublished library | 96.3% | 3 | tests to reach 99% line and branch |
| 6 | `agg_api` | no README example | 28.7% | 4 | write a README `mojo` example; tests to reach 99% line and branch |
| 6 | `batch_eval` | no README example | not measured | 6 | write a README `mojo` example; measure coverage; reach 99% if short |
| 6 | `join_assembly` | depends on an unpublished library | 64.7% | 4 | tests to reach 99% line and branch |
| 6 | `physical_plan` | depends on an unpublished library | 97.2% | 5 | tests to reach 99% line and branch |
| 6 | `plan_wire` | depends on an unpublished library | 99.7% | 5 |  |
| 7 | `async_rt` | native dependency pending | 86.2% | 3 | package its own C (`reactor/_posix_shim.c` and the `_sched_labels.inc` it includes) as a static archive; tests to reach 99% line and branch |
| 7 | `host_profile` | depends on an unpublished library | not measured | 2 | measure coverage; reach 99% if short |
| 7 | `morsel` | depends on an unpublished library | 96.2% | 9 | tests to reach 99% line and branch |
| 7 | `op_agg_state` | depends on an unpublished library | 99.9% | 7 |  |
| 8 | `fs` | native dependency pending | 98.8% | 3 | package its own C (`_fs_shim.c`) as a static archive; tests to reach 99% line and branch |
| 8 | `jsonl` | depends on an unpublished library | 99.6% | 6 |  |
| 8 | `lowering` | no README example | not measured | 7 | write a README `mojo` example; measure coverage; reach 99% if short |
| 8 | `op_agg_hash` | no README example | not measured | 7 | write a README `mojo` example; measure coverage; reach 99% if short |
| 8 | `op_sources` | no README example | not measured | 7 | write a README `mojo` example; measure coverage; reach 99% if short |
| 8 | `operator_api` | no README example | not measured | 11 | write a README `mojo` example; measure coverage; reach 99% if short |
| 9 | `avro` | depends on an unpublished library | 99.3% | 4 |  |
| 9 | `csv` | depends on an unpublished library | 83.2% | 6 | tests to reach 99% line and branch |
| 9 | `objectstore` | native dependency pending | 83.6% | 2 | package its own C (`_objectstore_shim.c`) as a static archive; tests to reach 99% line and branch |
| 9 | `parquet` | depends on an unpublished library | 99.9% | 7 |  |
| 9 | `scan_planning` | depends on an unpublished library | 75.2% | 3 | tests to reach 99% line and branch |
| 10 | `iceberg_scan` | depends on an unpublished library | not measured | 16 | measure coverage; reach 99% if short |
| 10 | `optimizer` | no README example | 100.0% | 11 | write a README `mojo` example |
| 10 | `sdk` | depends on an unpublished library | 99.0% | 15 |  |
| 10 | `shuffle` | depends on an unpublished library | 85.8% | 1 | tests to reach 99% line and branch |
| 10 | `sql` | depends on an unpublished library | 99.9% | 18 |  |
| 11 | `engine_runtime` | no README example | not measured | 12 | write a README `mojo` example; measure coverage; reach 99% if short |
| 11 | `parquet_footers` | depends on an unpublished library | not measured | 23 | measure coverage; reach 99% if short |
| 12 | `op_join_build` | depends on an unpublished library | not measured | 6 | measure coverage; reach 99% if short |
| 12 | `op_sort` | depends on an unpublished library | not measured | 10 | measure coverage; reach 99% if short |
| 12 | `parquet_scan` | depends on an unpublished library | not measured | 15 | measure coverage; reach 99% if short |
| 13 | `op_fused_kernels` | depends on an unpublished library | not measured | 9 | measure coverage; reach 99% if short |
| 13 | `op_spill_rows` | depends on an unpublished library | not measured | 19 | measure coverage; reach 99% if short |
| 13 | `op_window` | no README example | not measured | 12 | write a README `mojo` example; measure coverage; reach 99% if short |
| 14 | `op_join_probe` | depends on an unpublished library | not measured | 16 | measure coverage; reach 99% if short |
| 15 | `pipeline_exec` | depends on an unpublished library | not measured | 37 | measure coverage; reach 99% if short |
| 16 | `sdk_exec` | depends on an unpublished library | not measured | 56 | measure coverage; reach 99% if short |
| 17 | `komira_direct` | new | new | 57 | the package of §5 with its README example |

#### What each kind of row takes

- **One pull request each, nothing before it except its wave.** These need only their place in the
  order: `secret_store`, `plan_wire`, `op_agg_state`, `jsonl`, `avro`, `parquet`,
  `sdk`, `sql`. The rest of a "depends" row's work is the move itself. That move is what the
  `mopm_migrate` tool does: the layout `src/<name>/src/<name>/`, then `mopm.toml`,
  `mopm-toolchain.toml`, `mopm.lock`, `buildrules.mojo.bzl` and its lock, `coverage_floor.txt`, the
  `PACKAGES` and `mopm_native_ids.bzl` rows, the UNPUBLISHED.md row deleted, and the
  dependents' rows rewritten
  ([tools/build/mopm_migrate/README.md](../../tools/build/mopm_migrate/README.md),
  [release/UNPUBLISHED.md](../../release/UNPUBLISHED.md)).
- **A README example to write (16).** The release refuses a package whose README holds no `mojo`
  example. Most of these are engine internals (`lowering`, `op_window`, `engine_runtime`, ...), so
  the example shows the library's own public call on a small input, as the published packages'
  READMEs do. It can be written in the same pull request as the move.
- **Coverage first (25 below 99% by the old census, 20 not measured, 11 at or above 99%).** The
  repository holds a touched package to 99%, and a move touches every file. *(inferred)* This is the
  largest part of the work: `arrow` (67.8% of 7,042 lines), `column_kernels` (67.0% of 7,061) and
  `udf` (17.5% of 674) are the biggest gaps. The real numbers come from each pull request's check.
- **Native code to package (5).** `mopm_migrate` refuses a library that owns C or links one, so
  each of the five is moved by hand, after the published precedents. Each one's C must also build
  for macOS, since `release-macos.yml` builds the libraries of the macOS set and every //src library
  for darwin-arm64 after the merge ([docs/ci.md](../ci.md)).

  | library | wave | native code | route (precedent) | libraries of the 56 that wait for it |
  |---|---|---|---|---|
  | `parquet_codec` | 3 | none of its own; it links the vendored Brotli decoder (`//third_party/brotli:brotlidec`, symbols renamed `komira_brotli_*`) | the vendored library as a static archive with buildrules' `native_library`, as `compression` did for snappy (komira-ai/komira#2034). A static archive keeps the README's "neither library is needed at run time" | 8 |
  | `scan_source` | 4 | `native/komira_scan_source_inmem_id.c`, 16 lines, one counter | own C as a `[native.<id>] kind = "static"` archive (`libc`, `log`, `metrics`, `async_api`) | 37 |
  | `async_rt` | 7 | `reactor/_posix_shim.c`, 3,280 lines, which includes `reactor/_sched_labels.inc`; it already branches on `__APPLE__` and `__linux__` | the same, with the `.inc` file shipped beside the C *(inferred: no published static native has a header to carry yet)* | 24 |
  | `fs` | 8 | `_fs_shim.c`, 676 lines | the same | 20 |
  | `objectstore` | 9 | `_objectstore_shim.c`, 374 lines; it calls `fs`'s shim symbols | the same, with `fs` as a dependency | 10 |

  The last column counts the libraries whose BUCK closure holds the native library, and `sdk_exec`
  and `komira_direct` wait for all five. Each is one pull request *(inferred)*. `async_rt` is the
  largest C, and `scan_source` holds back the most libraries.
- **Names.** No name has to be claimed first. The registry's namespace design keeps package names in namespaces
  (komira-ai/mopm, `docs/design/namespaces.md`): komira's packages are `komira-ai/<name>`, and the
  `komira-ai` organization namespace exists on beta and on prod. A package in it is created by the
  registry's create call from anyone who may write the namespace, or by its first publish, since
  `mopm publish` creates a package that does not exist yet. The earlier per-name claim and its
  30-day expiry are gone. So each wave's pull request publishes its libraries with no step outside
  the repository *(inferred: this needs the release's publisher to be a publisher of the
  `komira-ai` namespace, which that design specifies; `komira` and `komira_error` were created by
  hand, so slice 1 does not depend on it)*.

  **What `//release:prod_claimed_names_cases` still means.** The check holds every release member
  to a line of `release/prod_claimed_names.txt`, because "the registry creates a package name only
  for its claimed owner" and a member not claimed on prod would fail `prod-stage`. Under namespaces
  that reason is gone for a `komira-ai` name: its first publish creates it. Two parts still hold:
  the file keeps the retired `kci_*` names, which stay flat names outside the namespace, and refuses
  dropping one; and its format rules (sorted, no repeats, not empty). The member rule now asks for
  a line that guards nothing. This design does not change the check. Until a pull request of its
  own narrows it to those two parts (and rewrites its text in [docs/ci.md](../ci.md)), each pull
  request that adds a release member adds its name to the file, on its own line in sorted order.

*(inferred)* The lower bound is 15 publishing pull requests (one per wave of the 56), then
`sdk_exec` and `komira_direct`. Five of them carry a native move. The coverage and README work
comes before or within them. Libraries of one wave that are ready can share a pull request, and a
library that needs tests first goes in a later one of the same wave.

## 6. Compile-time schemas: a later step of `komira_direct`

`komira_direct` is the typed Mojo SDK (the owner's ruling), so there is no third package. What
§5 designs is typed in its Mojo values: a plan is a `PhysicalPlan`, a pipeline a `PipelineId`, an
expression an `Expr`, so a program that joins an expression where a pipeline belongs does not
compile. Its schemas are run-time values, read from the files when the plan is submitted.

A further step would make a schema a compile-time value: a column named by type parameters, so a
missing column is a compile error, and each operator specialised for the program's key and
aggregate types ([lowering_and_pipeline.md](lowering_and_pipeline.md), §4.1). Its operator tables
**EXISTS** (`op_agg_stage`'s `HashAggTable[KB, *Aggs]`, `op_sort`'s `Stage_Sort`, `op_window`'s
top-n stages, `expr`'s `ExprX` traits, `plan_expr.typed_schema` and `sdk.auto_schema`'s
`derive_schema[T]()`), but a front end over them does not. The port left it out on purpose ("Typed
execution path not kept", [port_audit/sdk_group.md](port_audit/sdk_group.md)), and no test runs
such a program end to end. If it comes, it is more of `komira_direct`'s builder, raising the same
`komira_error.KomiraError`, and it publishes the libraries it adds beyond the engine's closure
(`eval`, `op_agg_stage` and `op_join_stage` among them). This design gives it no slice. That design
is [komira_direct.md](komira_direct.md), which puts compile-time schemas in `komira_direct`'s first slice
(§11).

## 7. The Mojo rules, and what a user's build needs

How the two packages obey the rules:
- **No pointer type in a public API.**
  - `komira`'s public names hold values: strings, value trees, an `Int` and a `Table` (§3).
  - `komira_direct` exposes its own values (`Engine`, `PhysicalPlan`, `PipelineId`, its
    expressions and aggregates) and `arrow`'s `Schema` and `RecordBatch`.
  - The IR it emits is pointer-free in its public fields too (`physical_plan.mojo`'s header says it
    is inert data with no `Pointer`). `Expr` keeps its `OwnedPointer` children in private
    fields.
- **Pointers, wildcard origins and foreign calls.** `komira`'s foreign pointers live in
  `komira._lib` alone, with `# SAFETY:` and `# FFI-BOUNDARY:` comments (§3). `komira_direct` has
  no FFI of its own: native code stays in the engine libraries that own it. `//:pointer_lint` runs
  over both, like every library under `src/`.
- **Packaging is `.mojoc`, and `deps` list the whole closure.**
  - Each library is a `.mojoc`. `komira` and `komira_error` are packages, a `.conda` with a
    `mopm.toml` each, built by buildrules' `mojo_package` (komira-ai/komira#2588 did it for
    `komira_error`). `komira_direct` is a package from its first commit.
  - `komira`'s adopted label lists the packages `[dependencies]` names, and `mopm.lock` holds its
    whole closure (§4); `komira_direct`'s BUCK `deps` are `komira_error`, `sdk_exec` and its 91
    (§5).
  - Each `mopm.toml` `[dependencies]` names only what the package imports. mopm resolves the rest
    from each package's own dependencies (`>=0.1,<0.2`, [docs/ci.md](../ci.md)).
- **Files, tests and examples.** Every file stays under 1,000 lines, every test file is in
  `test_srcs`, and every public name appears in a README example.

A user's build needs:

| | what | where it is fixed |
|---|---|---|
| Mojo | the tree's one pinned Mojo, which every package and the shared library are built with, and no other. The owner ruled it is Mojo 1.2.0 only; `main` pins 1.1.0 until komira-ai/komira#2296 moves the pin and drops 1.1.0, and `komira` is published after that | `tools/build/platforms/table.bzl`, `MOJO` in [packages.bzl](../../release/readme_e2e/packages.bzl), the Mojo version in each `mopm-toolchain.toml` and `mopm.toml` |
| mopm | a mopm with pixi on `PATH`. `komira` needs a mopm that carries a provided shared native (komira-ai/mopm#418, komira-ai/mopm#419), pinned here through buildrules (§2) | `MOPM` in packages.bzl, `mopm-toolchain.toml` |
| the project | `mopm init`, `[toolchain] mojo` set to that one pin (init writes mopm's own default, and `mopm add` resolves the newest build for the project's Mojo), `mopm add komira-ai/komira`, `mopm sync` | the `prod-add` job ([docs/ci.md](../ci.md)) |
| platform | Linux on x86_64 or macOS on arm64. Neither Mojo package is built for linux-arm64 (§2 says why for each) | [docs/releases.md](../releases.md) |
| host | what the Python wheel needs on Linux: glibc 2.35 or newer and an x86-64-v3 CPU, since the same shared library is inside it | [docs/install.md](../install.md) |
| system libraries | `compression` opens libzstd, libbz2 and liblzma, and `zlib` and `lz4` open libz and liblz4, at run time. Each package declares them as `[native-dependencies]`, so `mopm sync` installs them from conda-forge | those packages' `mopm.toml`, `tools/build/package/system_libs.bzl` |

## 8. The relation to the C interface

`komira`'s frame makes the same `komira_plan_stream` call as Python's frames, and as Node's frame
once the TypeScript package has one ([typescript_package.md](typescript_package.md)). So every
language's frame takes the same route from the C interface down:

```
Python  frame .collect() ──┐
Node    frame .collect() ──┼─ komira_plan_stream ─ libkomira: bind, optimize, lower, execute
Mojo    LazyFrame.collect ─┘                                                     │
                                                                     Arrow C stream back
```

SQL text is not on this route for Mojo: it is the SQL process design's (komira-ai/komira#2635).

What differs for a Mojo caller, beside Python:

| | Python | Mojo (`komira`) |
|---|---|---|
| opening the library | `ctypes.CDLL` on the copy in the wheel's `_lib/` | `OwnedDLHandle` by name, from the environment's `lib/` (§2) |
| the Mojo runtime | the wheel carries its own three runtime libraries, and checks build ids against any already loaded | the user's own Mojo runtime, at the same pin (§2) |
| the result | the Arrow C stream handed to pyarrow, read once | the stream read into an `arrow` `Table`, released at once (§3) |
| errors | `KomiraError` and its subclasses from code and step | `KomiraError` with the same code, step, status and message (§1) |
| threads | a lock per session | the compiler holds it (`mut self`) |
| the frame's plan | built in Python by `komira.pl` | built in Mojo by `komira._plan`, by the same schema rules (§1) |

The physical-plan surface has no C counterpart, and it never crosses a process or a build. So the
physical IR needs no wire form for it.

## 9. How Mojo examples are tested

The two kinds of Mojo example follow the one documentation and test framework
([documentation_tests.md](documentation_tests.md)) the other languages use.

### README examples

Every README example of `komira` and of `komira_direct` runs in the pull request check, and again
against the installed packages.

1. **The welded README gate** (**EXISTS**, for `komira` and `komira_error` among every library).
   Each `mojo` fence of the README is cut into a program, compiled against the library's `.mojoc`
   and its closure in the build, and run ([tools/build/mojo/README.md](../../tools/build/mojo/README.md)).
   For `komira` the run needs the shared library on the loader's path:
   - `src/komira` is a buildrules `mojo_package` whose `[native.komira]` is the shared library, a
     provided shared native: every welded test finds it in `lib/` beside its binary. The adopted
     label's `lib_dirs` names `//src/so:libkomira[mojo_host_dist]`, and its directory reaches every
     run of the README examples, and of a library that depends on `komira`, as `--lib-dir`, the way
     buildrules gives a package's conda-forge libraries to its tests. A test run is not a user's
     configuration, so this is not configuration by environment variable.
   - `src/komira` and `src/komira_error` are in `//release:darwin_src_libs`, so after merge
     release-macos.yml runs the same tests and examples on a farm Mac against the macOS library
     ([docs/ci.md](../ci.md), "The macOS build of every //src library"). No pull request builds that
     list. Published, `komira` is in `//release:mopm_darwin_libs`, which `release-macos.yml` builds
     after the merge, and whose osx-arm64 half the release's `mopm-stage` builds before it stages.
   - A README example asserts the rows it reads back, as documentation_tests.md judges README
     examples by exit status. Each writes its input first, as CSV text, and turns it into Parquet
     with `scan_csv(...).sink_parquet(...)` where it reads Parquet (§11).
2. **The install test** (**EXISTS** for the published packages:
   `//release/readme_e2e/verify:<name>`). It is what a stranger does, run offline
   ([tools/build/readme_e2e/README.md](../../tools/build/readme_e2e/README.md)):
   - it makes an empty project (`mopm.toml` with a name and version, `[toolchain] mojo` and an empty
     `[dependencies]`);
   - it runs `mopm add komira-ai/<name>@=<version> --overlay <staged set>`, the same `.conda` files
     the release uploads, against a loopback registry that refuses everything else;
   - it checks each locked file against the staged one byte for byte;
   - it compiles each README example with the pinned Mojo against the installed prefix only, and
     runs it with an empty working directory.

   For `komira` (**EXISTS** on Linux, slice 2a):
   - the tool unpacks the shared native into the prefix's `lib/`, refuses an installed closure
     that declares one its package does not hold, naming the library, and gives each run the
     prefix's `lib/` as `--lib-dir`, so the program finds the library there;
   - beside the README examples, two scenarios run from the installed package, each output
     compared byte for byte with a committed file (`release/readme_e2e/verify/scenarios/komira/`): a
     `LazyFrame` query (`scan_parquet`, `filter`, `group_by` with `agg`, `sort`, `collect`) over
     one Parquet file, and one over a glob of two;
   - **PROPOSED**: the same install test on a farm Mac. The e2e rule is built for linux-x86_64
     only today (limit `readme-e2e-linux-x86-64`); the macOS libraries are built and their welded
     tests run by `//release:mopm_darwin_libs`, and the macOS `.conda` files are checked byte for
     byte against the plan, but not installed.

The release then adds `komira` to the packages the `prod-add` job installs from the prod registry
([docs/ci.md](../ci.md)). That runs in the release workflow, not in the pull request check, which
runs only the build and unit tests.

### Task-page examples

The task pages ([docs/tasks/](../tasks/README.md)) follow
[task_examples_languages.md](task_examples_languages.md), which owns the runner.
- **The runner (PROPOSED, slice 2b).** That design's `mojo_task_examples` builds each
  `example.mojo` against the installed `komira` package, runs it from an empty directory, and
  compares what it prints with `expected_output.txt`, byte for byte, with a macOS twin of each.
  Its six `refuses_*` targets show that it goes red, naming the line, on a wrong expected output,
  an example that raises, one that does not compile, and the three ways a probe can be wrong.
- **The output.** It is the `Result` table text in both Mojo forms, since `print(result)` writes it
  for `komira`'s `Result` and for `komira_direct`'s (§5).
- **The trees, one per form, each in its package:**
  - Mojo (key `mojo`): `src/komira/docs/tasks/<rank>-<slug>/`;
  - Mojo direct (key `mojo_plan`): `src/komira_direct/docs/tasks/<rank>-<slug>/`.

  Each holds `example.mojo`, `expected_output.txt` and `page.md`. A form draws its tab only once its
  package is published. The first Mojo example was rank 75, and the others land in batches in rank
  order; a task's `mojo` record stays `not-shown` with its reason until its example is written.
- **The frame only.** A Mojo task example uses the frame, with no `sql` beside it, since SQL text
  is not a Mojo SDK surface. A task whose verbs the frame does not have yet keeps its `mojo` record
  `not-shown`, naming the part of slice 3 that brings them. Rank 75 reads two CSV files and joins
  them with `join_where`. **EXISTS**: its folder,
  `src/komira/docs/tasks/75-join-value-falls-two-bounds/` (`example.mojo`, `expected_output.txt`,
  `page.md`). Until the runner is built, the welded test `test_join` runs the example's two joins
  and holds what they print to its `expected_output.txt` byte for byte; the runner then runs the
  file itself, and the catalogue's `mojo` record of rank 75 turns `works` with it.
- **How many of the catalogue's tasks the Mojo form can show.** The tasks komira.pl's verbs can
  write, once slice 3 has them; task_examples_languages.md counts them per form. Ranks 22, 89 and 90
  store rows in a database with Python's `sqlite3`, and komira writes to no database. Ranks 31 and
  93 read cloud storage with a credential: a frame reads an object-store source (slice 4), and their
  Mojo examples come with the other task examples. This design does not count them again.

## 10. Tests of `komira` itself

**EXISTS.** The welded tests in `src/komira/tests/`, each in `test_srcs` (`src/komira/BUCK` says what
each holds):
- `test_plan`: a frame's plan, its types and its refusals, with no library;
- `test_frame`: `LazyFrame` queries that answer, and what `collect` refuses, against libkomira
  itself; the README's first program prints exactly its stated table;
- `test_join`: `join` on each `how`, `join_where` and `concat` against libkomira itself, each
  answer's exact rows, rank 75's two joins held to its `expected_output.txt`, and what `collect`
  refuses of them;
- `test_join_plan`: the plans of `join`, `join_where` and `concat`, and each of their refusals
  with its code and words, with no library;
- `test_session`: frame queries and the engine a plan runs in: a frame over a glob of two files,
  a frame reading its files again when collected again, two frames collected one after the
  other, zero rows and more than twenty, each type's printed cells, and a private `Session` with
  options, or after a refusal, running a frame's plan;
- `test_refusals`: each refusal of libkomira itself, with its stage, code, step and status,
  reached through a frame or a plan the test builds, not SQL text. A URL the library does not
  read is `STORAGE_URL_REFUSED`; `test_files_sources`
  holds a `files` source read by the frames (the bound local source, CSV and JSON from a local
  source, the refusals of a remote one before any request) and `test_credentials` the credential
  values; the reads of a remote one are `src/tests/e2e/komira_objectstore_e2e`'s (below);
- `test_no_sql`: no call the package makes or requires of a library is a SQL call;
- `test_library`: the checks before the library is used (a missing library, an old or foreign ABI,
  a missing call, the CPU flags) and every way a refusal is read, against stand-in libraries the
  test builds;
- `test_files`: what `files` keeps, refuses and sends;
- `test_working_directory`: a relative location with no working directory, and `~` with no `HOME`;
- `test_display`: the printer's exact text, chunks, the row limit, every type name and reader, and
  a `Result` whose cell cannot be printed.

`src/tests/e2e/komira_objectstore_e2e` reads `s3://` and `az://` sources through frames, from
loopback fakes that check every signature (s3_server's `FakeS3`, komira_azure_blob_e2e's Blob
service): one object and a glob of two give the rows and the aggregate of the local files; a wrong
secret, an unknown key id, a wrong Shared Key and a missing key are the store's refusals word for
word, with no credential value in the text; `ambient()` (`CREDENTIALS_NOT_FOUND`), `anonymous()` and
`aws_profile` on S3 (`BIND_SOURCE_UNSUPPORTED`) are refused before any request. A `gs://` source is
read over TLS only, so `test_files_sources` holds its plaintext endpoint's refusal before any dial,
and no test reads one.

`src/komira_error/tests/test_komira_error.mojo` holds the step-to-stage table, the fields, and typed
and plain catches, and `tools/build/examples/typed_raises` holds the compiler's typed raises with no
komira code.

Together they follow every place a call can fail, in call order: opening the library, the options,
a context, a source, a frame's plan, each C call's refusal, each engine stage, and printing. Everything below the C interface is libkomira's, already tested by its gate drivers.

Each later slice adds welded tests of its own, named in §11: the frame's verbs against the rows
the test states, a credential that never appears in an error text, a cancelled query
refused by name, and a selector table for the CPU variants.

## 11. Slices, in order

The order is the owner's: the polars-shaped frame first; then credentials and
cancel; then the CPU variants; then the `komira_direct` chain. Publishing `komira` and its task
pages (slices 2a and 2b) and the rest of the frame (slice 3) come between, because a stranger
installs the first and the task examples need both. Slice 3's first step, the SDK removal, goes
before slice 2a publishes anything.

**Done.**

| slice | what landed | what ended it | carried by |
|---|---|---|---|
| 1 | `komira_error` (`KomiraError`, `Stage`, `stage_of`, the codes); `komira`: `komira._lib` with its CPU and ABI checks and its row in `tests/pointer_lint_ffi.tsv`, the `LazyFrame` (`scan_parquet`, `filter`, `select`, `with_columns`, `group_by(...).agg(...)`, `sort`, `head`, `collect` over `komira_plan_stream`), `col`, `lit` and `len`, `Session` and `files`, `Result` and its printer, the welded tests of §10 and the README examples; the typed-raises proof; `mojo_library`'s `lib_dirs` and `libkomira[mojo_host_dist]`; both packages in `//release:darwin_src_libs`, built on the farm's Macs after merge | the README's first program prints its table, welded on Linux in the pull request check and on a farm Mac after merge | komira-ai/komira#2578 |
| 3, readers and writers | `scan_csv` and `scan_ndjson` over `komira_csv_binding` and `komira_json_binding`, and `sink_parquet`, `sink_csv` and `sink_ndjson` through `komira_plan_stream` with a write target, with komira.pl's names, defaults and refusals; their welded tests and README examples | each reader's rows and types equal a committed table, and each writer's file read back equals its source frame, welded on Linux in the pull request check and on a farm Mac after merge | the frame's readers and writers |
| 6, the engine's closure prepared | `so`'s `error_code` rule in `sdk_exec` (`src/sdk_exec/error_code.mojo`), which `so`'s `Session` and `udf_runtime` import; `sdk_exec`'s `deps` without the 4 libraries no import of it needs since ABI 2.0 removed `engine_iceberg.mojo` (`http_client`, `http_core`, `net`, `uuid`) and with the 7 of the closure they lacked (`cgroup`, `decimal_literal`, `op_agg_hash`, `op_fused_kernels`, `op_join_build`, `orc`, `retry`). No behaviour change | `sdk_exec`'s closure is the 91 of §5, re-derived by the command §5 names, and `//src/sdk_exec:sdk_exec_closure_test` fails, naming the library, when `sdk_exec`'s `deps` lack a library of the closure buck2 computes | komira-ai/komira#3056 |
| 8, the executor's checks | the sink capability table in `physical_plan` (`physical_plan.sink_capability`), which `lowering` admits against and `check_plan` runs on every segment (`PHYSICAL_PLAN_SINK_UNSERVED`); `physical_plan.result_root.check_result_root`, which `run_lowered_plan_with` runs before anything of the run is set up (`PHYSICAL_PLAN_RESULT_NOT_ROOT`) | a hand-made `LoweredPlan` with an unserved sink, a result outside the plan, a result another segment reads or a stray root refused by name before any segment runs (`sdk_exec/tests/test_run_lowered_plan_checks.mojo`); every plan of the golden corpus runs unchanged | komira-ai/komira#3055 |

**Still to do.** Each row says what lands, what ends it, what it needs, and the change that carries
it.

| slice | what lands | what ends it | what it needs | carried by |
|---|---|---|---|---|
| 2a | **Publishing `komira`.** `arrow`, `arrow_ipc` and `komira_error` move to the package layout and into the release. The Linux libkomira becomes one file with its native libraries linked in, as the macOS one is, and the wheel and the npm package take it. `src/komira` gets its `mopm.toml`, `mopm-toolchain.toml`, `mopm.lock` and the buildrules files, with that one library as its shared native; `komira` joins `PACKAGES` and the native ids, its `UNPUBLISHED.md` row goes, and its name joins `release/prod_claimed_names.txt`. The install test learns to install and find a shared native, with the two scenarios and the negative case of §9 | the install test, `//release/readme_e2e/verify:komira`, runs a `LazyFrame` query over one local Parquet file and one over a glob in a stranger's empty project, on Linux and on a farm Mac, each output byte for byte; after merge, the release's beta install check is green on both | slice 1, and slice 3's SDK-removal step, so that what is published has no SQL text; mopm's provided shared native and buildrules' support for it (komira-ai/mopm#418, komira-ai/mopm#419, komira-ai/buildrules#198, merged); the tree on its one Mojo, 1.2.0 (komira-ai/komira#2296) | three changes: komira-ai/komira#2588 (the three libraries); the one-file Linux libkomira; the `komira` package and its install test |
| 2b | **The Mojo task-page tree.** The `mojo` profile of the README examples tool, `mojo_task_examples` with its six `refuses_*` targets and a macOS twin of each example, `src/komira/docs/tasks/75-join-value-falls-two-bounds/`, and docs/tasks/README.md (task_examples_languages.md's slice 5) | rank 75 shown in Mojo, run against the installed package on Linux and on a farm Mac; every other task's `mojo` record `not-shown` with its reason; each `refuses_*` target red naming the line | slice 2a, and slice 3's joins (rank 75 reads two CSV files, which `scan_csv` does, and joins them) | the Mojo task-page tree |
| 3 | **The rest of the frame** (part (a)'s joins and concat **EXIST**), after one SDK-removal step: `Session.sql` and `Session.add_sql_binding` (removed 2026-12-08) left `komira`, with their README examples, and the README examples and tests write their input as CSV text and turn it into Parquet with the frame's own `sink_parquet` instead of SQL's `COPY`. Then three parts, each with komira.pl's names, semantics and refusals: (a) `join` (inner, left, right, full, semi, anti, cross), `concat`, `unique`, `drop_nulls`, `fill_null`, `is_null` and `cast`; (b) the `.str` and `.dt` namespaces; (c) `when`/`then`/`otherwise` and `over`. What the plan entry refuses is refused by name, never emulated in Mojo | after the removal, `komira` exports no SQL call and every test and README example passes without one; for each verb, the rows equal the rows the test states; each refusal komira.pl has is refused by the same code; a README example per verb group, run on Linux and on a farm Mac | slice 1; each part after the one before it, since they change the same files | four changes, in order: the SDK removal; joins, concat and nulls; the `.str` and `.dt` namespaces; `when` and `over` |
| 4 | **Credentials and cancel.** Credentials with remote files: credential values mirroring `komira.files`' (ambient, an AWS profile, explicit keys) over `komira_credential_*`, and `files("s3://...", credential=...)`, which `scan_parquet` takes; no credential in argv, an environment flag or a printed value. Cancel and progress: a query handle with `cancel()` and `progress()` over `komira_run_*` and a plan-run call, `komira_plan_stream_run`, its FFI in `komira._lib` | a query over a bucket through a fake object store gives the rows of the local read, a wrong credential is refused by name, and no error text holds a credential value; a cancelled query raises `QUERY_CANCELLED` rather than returning partial rows, progress is monotonic and ends at the total, and the session answers after a cancel | slice 2a; for cancel, `komira_plan_stream_run` in the C interface (ABI 1.12, on `main`) | two changes: credentials and remote files; cancel and progress |
| 5 | **The CPU-level variants**: the `VARIANTS` selector of [isa_variants.md](isa_variants.md) in `komira._lib`, as Python's loader has it, with every variant in the one shared native | `komira` runs on an x86-64-v2 CPU: a selector table test (a CPU feature set in, a variant out) that fails when a v2 feature set gets the v3 variant, and the install test on a host without AVX2 or with the CPU probe injected | slice 2a | the CPU variants |
| 7 | **The engine's closure, published**: the 57 libraries left of it, in the waves of §5, then `sdk_exec` | the 57 libraries and `sdk_exec` published | slices 2a and 6 | a pull request per wave or less (§5) |
| 9 | **`komira_direct`**: `Engine`, `PhysicalPlan`, `parquet`, `filter`, `project`, `limit`, `hash_aggregate`, collect, the expressions and aggregates, the checks at submit, `run` and its README example. The `mojo_plan` tree and its first task examples land with task_examples_languages.md's slice 6, which owns the tree | the install test runs its README example; the same query through `komira` and `komira_direct` gives the same rows | slices 7 and 8 | the `komira_direct` design, [komira_direct.md](komira_direct.md), and the slices it sets |
| 10 | `sort`, `top_n`, `output_of` and `hash_join` in `komira_direct` | a two-pipeline join plan run as written | slice 9 | as slice 9 |

Slice 2 has two parts because a stranger's first install (2a) and the first task page that runs on
it (2b) are separate changes. Nothing waits on an answer about order:
- 2a needs 1 and slice 3's SDK-removal step; 2b needs 2a and slice 3's joins;
- 3 needs 1, and its removal step comes first;
- 4 and 5 need 2a;
- 6 and 8 need only this design;
- 7 needs 2a and 6;
- 9 needs 7 and 8;
- 10 needs 9.

[komira_direct.md](komira_direct.md) designs `komira_direct` itself, with compile-time schemas from
its first slice. Slices 9 and 10 here follow its slices, and the engine closure of §5 is what
they publish.

## Decisions for the owner

**Decided by the owner:**
- The untyped Mojo SDK is named `komira`, and it looks like polars: its slice 1 is a polars-shaped
  `LazyFrame` (`scan_parquet`, `filter`, `group_by`, `agg`, `collect`) over the C interface's
  logical-plan entry (§1). That set the order of §11: the frame first, then credentials and
  cancel, the CPU variants, and the `komira_direct` chain.
- SQL text is not a Mojo SDK surface: it belongs to the separate SQL process design
  (komira-ai/komira#2635), and the `sql` and `add_sql_binding` (removed 2026-12-08) of slice 1 left `komira` (slice 3's
  SDK-removal step).
- Mojo 1.2 only: every Mojo package is built and published with the tree's one pinned compiler,
  Mojo 1.2.0, and with no second version (§7).
- The physical-plan package is named `komira_direct`. The name is the owner's ("I think that's a
  better name"). Its form's tab reads "Mojo direct"; its key stays `mojo_plan`.
- `komira_direct` is the typed Mojo SDK ("the typed mojo SDK is komira_direct"). There is no third
  Mojo SDK.
- Errors live in one package, `komira_error`, which `komira` and `komira_direct` both import (§1,
  Errors).
- Names are in the registry's `komira-ai` namespace, and no name is claimed first. The
  owner created `komira-ai/komira` and `komira-ai/komira_error` on beta and on prod; every later
  package is created by its first publish (§5, "Names").

No question is open for the owner in this design.

The gate question, what the gate means for a task a language cannot show, is asked once, in
[task_examples_languages.md](task_examples_languages.md), with its table of ranks per language. The
gate counts four languages, SQL, Python, TypeScript and Mojo, where Mojo is the untyped SDK
`komira`, and the Mojo direct tab is outside it. For `komira` the answer decides whether ranks 22,
89, 90 (and 31 and 93 until their Mojo examples are written) and its missing linux-arm64 build are listed exceptions or
must be done first.

## What the design decides, and why

These are engineering choices, not the owner's. Each says what the design does and why.

- **`komira` rests on the shared library, and adds no C call.** This is the owner's model. Each
  gap the Mojo package meets is listed as a gap in the C interface (§1).
- **The frame runs as a logical plan built in Mojo**, through `komira_plan_stream`, not as SQL text
  the package writes. The plan entry is the owner's "logical-plan entry", and the library checks
  each node's schema against its own, so a schema the frame derives differently is refused by
  name, not answered differently.
- **The shared library reaches a Mojo user as a shared native of the package, not through a
  download.** A download at install or run time is what the TypeScript design refused for the same
  reason: binaries somewhere no test of the package ran
  ([typescript_package.md](typescript_package.md), section 3).
- **The package carries no Mojo runtime.** The user's Mojo at the same pin already holds one, and a
  second copy would not be mapped anyway (§2).
- **Errors name the owner's stages**, in one `KomiraError` type from `komira_error`, raised by type.
  It keeps Python's code and step (§1).
- **The printer is a copy of `format_table`'s layout inside `komira`**, so `komira` prints without
  depending on `sdk`. Moving it into `arrow` for every package to share is a change to `arrow` of
  its own (§1).
- **What is copied from Python as it ships:**
  - the frame's names and rules from `komira.pl` (output names, `sum` of nothing, NULL placement,
    refusals by name);
  - `files` making a local path absolute;
  - the result printed as a table.

  Each is the behaviour of `python/komira` on `main`, over the same C calls.
- **Slice 4, status: credentials and `scan_parquet(Files)` exist; cancel and progress were done
  earlier.** `files` takes a `Credential`, `scan_parquet`, `scan_csv` and `scan_ndjson` take a
  `Files` value, and a Parquet frame over one binds it on its own `Session` as
  `#frame-source-<n>` through `komira_bind_source` and reads its source with
  `komira_bound_source` (ABI 1.15). Every library the loader opens (2.0) has
  them. CSV and JSON take a local source only. `aws_profile` is a Mojo value as Python's `AwsProfile`
  is, and libkomira refuses it by name when the source is bound (it reads no profile files).
  The reads are tested against loopback fakes of S3 and Azure Blob
  (`src/tests/e2e/komira_objectstore_e2e`). Not done: a Google service account and the catalog
  credentials (`BearerToken`, OAuth) as Mojo values, and a `gs://` read in a test (it needs a TLS
  store).
- **The SDK-removal step also made `Session` private, and `files` stays for slice 4.** Without
  `sql` and `add_sql_binding` (removed 2026-12-08) a user has nothing to call on a `Session`; `collect` opens its own.
  Engine options on a frame wait for a change that needs them (B20).
- **The SDK-removal step comes first in slice 3, before slice 2a publishes.** A published name is
  an interface; publishing `sql` only to remove it would be a breaking change to a released
  package.
- **README examples and tests write their input as CSV text** and turn it into Parquet with
  `scan_csv(...).sink_parquet(...)`, instead of SQL's `COPY`. The frame has no constructor from
  Mojo values (komira.pl has none to copy), and the frame's own writers make every file an
  example reads, so the install test, which runs each example in an empty working directory,
  needs no staged data.
- **A Mojo task example uses the frame only (§9).** A task whose verbs the frame lacks stays
  `not-shown`, naming the part of slice 3 that brings them.
- **The physical-plan surface is its own package, `komira_direct`, with its own `Engine`.** It is
  the only surface that links the engine, and a user of `komira` must not compile the engine.
- **The physical-plan builder fills in the low-level plan fields.** The plan structures change
  about weekly: 12, 25 and 23 commits since 2026-10-01 in `physical_plan`, `lowering` and
  `pipeline_exec` (§5). So a user's program written against the builder's words does not break each
  time they change.
- **Iceberg catalogs leave the engine's first package (slice 6).** That takes `http_core` and its
  s2n-tls build off the road to the first physical plan. The untyped SDK reads Iceberg tables
  through the shared library meanwhile.
- **Brotli ships as a static archive in `parquet_codec`, as snappy does.** It keeps "neither library
  is needed at run time".
- **The plan builder reads lowering_and_pipeline.md's exit condition as allowing a second producer
  in the same build** (§5).

## What this design does not change

- No C call, no wire format, and no Python or TypeScript behaviour. The shared library's Linux build
  becomes one file (slice 2a); the wheel and the npm package take that file with their behaviour
  unchanged.
- No published package changes. Publishing goes on as it does today: every push to main publishes
  each member of `PACKAGES` ([docs/releases.md](../releases.md)).
- Two documents disagree with the code they describe, and this design leaves them as they are:
  - [native_packaging.md](native_packaging.md) plans one shared library per native owner, while the
    published natives are static archives;
  - [mojo_runtime_pypi_vs_conda.md](mojo_runtime_pypi_vs_conda.md) names an older toolchain than
    the pin.

  Each is for its own document's owner to settle.

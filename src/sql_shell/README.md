# `sql_shell`

The SQL shell's library: what the SQL process holds for one session
([docs/design/sql_frontend.md](https://github.com/komira-ai/komira/blob/main/docs/design/sql_frontend.md),
sections 2.1 and 2.4). SQL text is parsed, bound and encoded as plan bytes in this process, and
the plan bytes run in libkomira through its plan door, the same C call every frame uses. libkomira
never sees SQL text and holds no table name: each scan of a plan carries its own source. The
package also builds the `komira-sql` program, whose `main` forwards to `run_cli`.

```text
SQL text
  -> parse, bind   (sql: the parser and binder, against this session's SqlCatalog;
                    parquet_footers reads the footers a statement needs)
  -> plan bytes    (plan_wire: a komira.plan.v1 WirePlanEnvelope, with a write target for COPY)
  -> komira_plan_stream in libkomira, opened at run time: optimize, lower, execute
  -> an arrow Table
```

| module | does |
|---|---|
| `_input` | the input a line at a time, waiting with a poll so that a SIGINT is seen between waits (C in `native/komira_sql_input.c`) |
| `shell` | `SqlShell`: a table catalog (`catalog`, sql's `SqlCatalog`), the footer reader the binder reads, and one context of libkomira. `register_parquet(name, path)` registers a file, a glob or a directory; `plan_bytes(sql)` is a statement's `ShellPlan`; `run_plan(plan)` runs one; `run(sql)` does both; `run_plan` and `run` take an optional `SigintMark`, and a SIGINT after it cancels the run through komira_plan_stream_run's run handle (libkomira 1.12 or later). `use_table_dir(dir)` lets `CREATE TABLE AS` run: its answer is written to a Parquet file in `dir` and registered as the table |
| `statement` | `plan_statement(sql, catalog, footers, table_file="")`: one statement to a `ShellPlan` (its bytes, whether they carry a write target, and for `CREATE TABLE AS` with a `table_file` the table it creates), or its refusal |
| `refusal` | `ShellRefusal` (`step`, `message`, `position`, and `code()`, the error code libkomira's rule reads off the message) and the step names `STEP_PARSE`, `STEP_BIND`, `STEP_OPTIMIZE`, `STEP_LOWER`, `STEP_EXECUTE` |
| `script` | `split_script(text)`: SQL text split at each `;` outside quotes and comments, each statement with the line and column it starts at; `parser_text()` writes each `/* ... */` comment as blanks, since the SQL parser reads only `--` comments |
| `_libkomira` | the one module that holds a foreign pointer: libkomira opened by path or by its file name from the loader's search path, its ABI version (1.8 or a later 1.x) and calls checked, a context made and freed, plan bytes run, and a refusal's step and message read |
| `cli` | `run_cli(args, streams, latch)`: the `komira-sql` program, its flags, the REPL, `-c`, `-f`, the exit status |
| `interrupt` | `SigintLatch`, which holds the process's SIGINT latch while it lives, and `SigintMark`, the count at one moment and `since()` |
| `output` | `format_table`, `format_csv` and `arrow_stream`: how the program writes an answer |

## Refusals

Every refusal is a `ShellRefusal`, whose `message` is the text libkomira's SQL call gives today,
`<step>: <reason>`, with today's step names:

- `parse`: the tokenizer's or parser's message, then ` at line <L>, column <C>` (also in
  `position`);
- `bind`: the binder's message. Also at `bind`, because the plan door cannot run what they name:
  `STATEMENT_NOT_A_QUERY` for `CREATE TABLE AS` with no table directory (word for word the
  engine's text), `TABLE_ALREADY_EXISTS` for `CREATE TABLE` of a table the session holds,
  and the plan codec's `PLAN_WIRE_UNSUPPORTED_*` refusal for a plan it cannot carry (a scan of a table registered
  from memory, whose rows are live data, is one; a FROM-less `SELECT` is not, its one row being
  a source the plan describes). A `COPY` destination the engine refuses (a URL, CSV or
  JSON with lz4) is refused at `bind` by libkomira, with the engine's text;
- `optimize`, `lower`, `execute`: libkomira's message, unchanged.

A refusal that libkomira's message cannot be read for names `komira_plan_stream` and its status;
an Arrow stream that cannot be read is `RESULT_NOT_READ`. Opening the shell raises
`LIBKOMIRA_NOT_LOADED` (no library at the path), `LIBKOMIRA_VERSION_UNSUPPORTED` (not libkomira,
an older ABI, or a call missing) or `LIBKOMIRA_CONTEXT_NOT_CREATED` (the engine did not start).
No pointer type appears in the public surface.

## The program

```text
komira-sql [--format table|csv|arrow] [--libkomira PATH] [-c SQL | -f FILE]
```

`-c` runs the statements of SQL and `-f` those of a file, then the program exits: 0 when each
answered, 1 at the first refusal (nothing after it runs), 130 when Ctrl-C stopped one. With
neither it reads statements from its input; a refusal is written and reading goes on, a Ctrl-C
cancels the running statement and reading goes on, and the end of the input exits 0. Each answer
is written in the format `--format` names (`arrow` is an Arrow IPC stream, one per answer). A
refusal is written to stderr as `Error: <message>` and a line `  step <s>, code <c>, line <l>,
column <n>` with the parts it has. `CREATE TABLE AS` writes its table as a Parquet file in a
directory under the system's temporary directory, which the program removes at exit. A command
line it does not take exits 2, naming what it refused. Configuration is flags only; the table
directory goes where the platform's temporary directory is (TMPDIR on POSIX). On a libkomira older
than ABI 1.12 a Ctrl-C does not stop a running query: it is counted, and stops the statements after it.

The SQL task examples of `python/docs/sql_tasks` run with this program, each example's output held
to its page's `expected_output.txt` (`task_examples.bzl`).

## Examples

Every example below runs as a test when the package is built, against libkomira.

A CSV file written to Parquet, registered, and queried:

```mojo
from sql_shell import SqlShell
from std.os.path import exists
from std.testing import assert_equal, assert_true

with open("trips.csv", "w") as f:
    f.write("zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\n")

var shell = SqlShell(workers=2)
var written = shell.run("COPY (SELECT * FROM read_csv('trips.csv')) TO 'trips.parquet'")
assert_equal(written.value_i64(0, 0), 3)
shell.register_parquet("trips", "trips.parquet")
var fares = shell.run("SELECT zone, sum(fare) AS fare FROM trips GROUP BY zone ORDER BY zone")
assert_equal(fares.num_rows(), 2)
assert_equal(fares.value_str(0, 0), "north")
assert_equal(fares.value_f64(1, 0), 17.0)
assert_equal(fares.value_f64(1, 1), 8.0)
var tree = shell.run(
    "COPY (SELECT * FROM read_csv('trips.csv')) TO 'trips_by_zone' (FORMAT csv, DELIMITER ';', HEADER false, PARTITION_BY (zone))"
)
assert_equal(tree.value_i64(0, 0), 3)
assert_true(exists("trips_by_zone/zone=north/data_0.csv"))
assert_true(exists("trips_by_zone/zone=south/data_0.csv"))
var plan = shell.plan_bytes("SELECT count(*) AS n FROM trips")
assert_equal(plan.writes, False)
var counted = shell.run_plan(plan)
assert_equal(counted.num_rows(), 1)
assert_equal(counted.value_i64(0, 0), 3)
```

Refusals, with today's steps and text:

```mojo
from sql_shell import STEP_PARSE, SqlShell
from std.testing import assert_equal, assert_true

with open("rides.csv", "w") as f:
    f.write("zone,fare\nnorth,3.0\n")

var shell = SqlShell()
var step = String("")
var message = String("")
try:
    _ = shell.run("SELEC zone FROM read_csv('rides.csv')")
except e:
    step = e.step
    message = e.message
assert_equal(step, String(STEP_PARSE))
assert_true(message.startswith("parse: SQL "))
assert_true(" at line 1, column " in message)

try:
    _ = shell.run("CREATE TABLE rides AS SELECT * FROM read_csv('rides.csv')")
except e:
    message = e.message
assert_equal(
    message,
    "bind: STATEMENT_NOT_A_QUERY: CREATE TABLE AS writes into a catalog table, and no catalog is"
    " bound; write COPY (<query>) TO '<file>.parquet' to write a file",
)

try:
    _ = shell.run("COPY (SELECT * FROM read_csv('rides.csv')) TO 'rides_out.csv' (FORCE_QUOTE (zone))")
except e:
    step = e.step
    message = e.message
assert_equal(step, String(STEP_PARSE))
assert_true(message.startswith("parse: "))
```

Plan bytes without a library, and a library that is not there:

```mojo
from parquet_footers.parquet_footers import ParquetFooters
from plan_wire import plan_envelope_from_bytes
from sql.sql_catalog import SqlCatalog
from sql_shell import LIBKOMIRA_NOT_LOADED, STEP_BIND, ShellPlan, SqlShell, plan_statement
from std.testing import assert_equal, assert_true

with open("stops.csv", "w") as f:
    f.write("stop,riders\na,4\nb,9\n")

var plan: ShellPlan = plan_statement(
    "COPY (SELECT * FROM read_csv('stops.csv')) TO 'stops.json'", SqlCatalog(), ParquetFooters()
)
assert_equal(plan.writes, True)
assert_equal(plan_envelope_from_bytes(plan.bytes.copy()).write_target.value().path, "stops.json")

var literal: ShellPlan = plan_statement("SELECT 42 AS n", SqlCatalog(), ParquetFooters())
assert_equal(literal.writes, False)
var decoded = plan_envelope_from_bytes(literal.bytes.copy())
assert_equal(decoded.take_plan().output_schema.field_name(0), "n")

var why = String("")
try:
    _ = plan_statement("SELECT *", SqlCatalog(), ParquetFooters())
except e:
    assert_equal(e.step, String(STEP_BIND))
    why = e.message
assert_true(why.startswith("bind: SQL bind error: * expression without FROM clause"))

try:
    _ = SqlShell("no/such/libkomira.so")
except e:
    why = String(e)
assert_true(why.startswith(String(LIBKOMIRA_NOT_LOADED) + ": cannot open libkomira at no/such/libkomira.so: "))
```

An answer written in each format the program writes, with `format_table`, `format_csv` and
`arrow_stream`:

```mojo
from sql_shell import SqlShell, arrow_stream, format_csv, format_table
from std.testing import assert_equal

with open("cars.csv", "w") as f:
    f.write("car,seats\nvan,8\ncab,4\n")

var shell = SqlShell()
var cars = shell.run("SELECT car, seats FROM read_csv('cars.csv') ORDER BY seats")
assert_equal(
    format_table(cars),
    "+-----+-------+\n| car | seats |\n+-----+-------+\n"
    + "| cab |     4 |\n| van |     8 |\n+-----+-------+\n(2 rows)\n",
)
assert_equal(format_csv(cars), "car,seats\ncab,4\nvan,8\n")
# One Arrow IPC stream: it opens with a message's continuation marker
# (0xFFFFFFFF) and closes with the end-of-stream marker (0xFFFFFFFF, then 0).
var stream = arrow_stream(cars^)
var n = len(stream)
for i in range(4):
    assert_equal(stream[i], UInt8(0xFF))
    assert_equal(stream[n - 8 + i], UInt8(0xFF))
    assert_equal(stream[n - 4 + i], UInt8(0))
```

`run_cli`, what `komira-sql` does, with its output kept in memory:

```mojo
from sql_shell import EXIT_OK, ShellStreams, SigintLatch, run_cli, split_script
from std.testing import assert_equal

with open("legs.csv", "w") as f:
    f.write("leg,km\na,4\nb,9\n")

var latch = SigintLatch()
var streams = ShellStreams(0, -1, -1)
var sql = String(
    "CREATE TABLE legs AS SELECT * FROM read_csv('legs.csv');"
    " SELECT sum(km) AS km FROM legs"
)
assert_equal(len(split_script(sql).all_statements()), 2)
var status = run_cli(["--format", "csv", "-c", sql], streams, latch)
assert_equal(status, EXIT_OK)
assert_equal(String(from_utf8_lossy=Span(streams.out)), "Count\n2\nkm\n13\n")
```

## The corpus runner

`//src/sql_shell:corpus_runner` runs the SQL conformance corpus
([src/tests/conformance/komira_sql_conformance](../tests/conformance/komira_sql_conformance/README.md))
through this package alone, as `komira-sql` runs a statement. It is test-only: a second library of
this package with no conda package and no README of its own, whose welded tests are the run. Its
modules are in `corpus_runner/`:

| module | does |
|---|---|
| `corpus` | `read_corpus(name, cases_dir, tables_dir)`: a corpus's cases (`<case>.sql` beside its committed `<case>.tsv`) in byte order and its tables (`<table>.parquet`); `parse_case`, a case's row order line and its query (every other line but comments, trimmed and joined with a space); `parse_list`, a list's `<corpus>/<case>` TAB text lines. Anything misplaced or malformed is refused, every problem of one directory or list at once |
| `run` | `run_corpus(corpus, lists, report, workers)`: a new `SqlShell` per corpus with its tables registered, each case bound, encoded and run through libkomira's plan door, its answer written as the corpus writes DuckDB's (`komira_corpus_answer`, the corpus's answer spelling, the rows sorted for `-- order: rows`) and compared with the committed one byte for byte, header included |
| `judge` | `judge(report, key, outcome, lists)`: a case is held to exactly one of DuckDB's answer, its line in the corpus's `refusals.tsv`, its line in `differences.tsv`, or, for a case `tests/corpus_gaps.tsv` names, the shell's refusal in that list (a gap case the shell does as the corpus's lists say is a closed gap, its line to remove); anything else is a problem with the lines to add to or remove from the lists. `stray_lines` and `lines_of_no_case` hold the lists to the corpus; `assert_held` fails with every problem, then every change |

Every `ShellRefusal` is a refusal, held by its whole message (libkomira names no step number for
some of its own refusals, so the `step` field cannot tell them apart); an answer the corpus spelling
cannot write is a run that failed, never a line for a list. The lists are read as
committed and never written: after a change to the shell or the engine, apply the changes the
failure ends with and review the diff.

| test of `:corpus_runner` | what it proves |
|---|---|
| `test_corpus_judge` | every outcome (answered as DuckDB, refused, differing, failed) against every state of the lists (unlisted, listed as such, listed otherwise, listed in the other list, listed as a gap), with its problem and its changes; lines naming no case or no corpus; the failure's exact text |
| `test_corpus_read` | a case's order line and query, a corpus in name order with its tables, a list's lines; a case with no order line or no query, every misplaced file of a corpus and every malformed list line refused, together, by name |
| `test_corpus_run` | a corpus written in the test's scratch directory, its table written by the shell's own `COPY`: cases answered as committed (in query order and sorted), a listed refusal and a listed difference held; the same unlisted, each a problem with its exact line to add; a table that cannot be registered stops its corpus; an answer that cannot be written is a failed run, and one that can is answered or differs |
| `test_corpus_shell` | every case of the corpus through the shell, held to its committed answer, `refusals.tsv`, `differences.tsv` and `tests/corpus_gaps.tsv`; no list line names a case or corpus that is not there; every corpus the corpus package builds tables for ran, every case was held once and every gap met |
| `test_wrong_answer` | a scratch copy of two cases of the corpus `cross_float64`, held as committed; with one committed cell changed, the run fails with exactly one problem, naming that case, its differing line and the one line `differences.tsv` would need; with that line listed, the run is held |

## The SQL end-to-end suite

`//src/sql_shell:sql_e2e` (`sql_e2e/`) and its two doors hold komira's SQL surface to the pinned
DuckDB, case by case. They are test-only: libraries of this package with no conda package and no
README of their own. A case is `sql_e2e/cases/<case>.sql`, one SELECT whose outermost `ORDER BY` is
total, over `komira_test_oracle`'s datasets or the library's regression tables (`lj_customer` and
`lj_orders` also as `lj_customer_mem` and `lj_orders_mem`, the same rows added to the catalog from
memory). Its answer is a `sql_oracle` build action: the pinned DuckDB reads the same Parquet files
and writes `expected.tsv`, which both doors read. Each door is a library of
its own, so that no target holds libkomira's directory and links the engine:

| library | does |
|---|---|
| `//src/sql_shell:sql_e2e` | what neither door needs, with no engine and no `lib_dirs`: `corpus` (`load_corpus(root)`: the cases of `cases/` paired with their answers of `answers/`, the refusal list `refusals.tsv` (`<case> TAB <step>: <reason>`) and the gap list `shell_gaps.tsv` (`<case> TAB <refusal>`); every misplaced file, case with no answer, answer with no case, malformed or repeated line and refusal for no case is a named problem), `compare` (an answer held to DuckDB's by value and in row order, a refusal to the list's text word for word) and `capability` (the flags and the staging of one capability's cases) |
| `//src/sql_shell:sql_e2e_shell` | the shell door, which depends on `:sql_shell` (libkomira reaches its tests through `lib_dirs`) and links no engine: `open_shell(tables_dir)`, a `SqlShell` with every table registered, resident twins included (`with_tables` does it for a shell the caller opened, on another library for instance); `check_corpus_shell` runs each case through the shell and holds its answer to DuckDB's, or its refusal to `refusals.tsv`, and a case of `shell_gaps.tsv` to the refusal that list holds; `check_capability` runs one capability's cases |
| `//src/sql_shell:sql_e2e_run_sql` | the run_sql door, which links the engine and does not depend on `:sql_shell`: `open_session(tables_dir)`, a `sql_run.SqlEngine` with the same tables; `check_corpus_run_sql` runs the cases through `sql_result`, `sql_run`'s `run_sql` read through `arrow_result` (with `gaps_only`, the ones the shell does not answer yet) and holds its answer to DuckDB's or its refusal to `refusals.tsv`; `check_capability` runs one capability's cases |

The shell does not answer every case yet. A case it refuses is listed in `sql_e2e/shell_gaps.tsv`
with the shell's refusal, word for word (the in-memory twins are refused `PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY`,
since a plan cannot carry live rows). The shell door must refuse a listed case with exactly that
text, and the run_sql door holds it, and no other case, to DuckDB's answer or to its line of `refusals.tsv`, so
every case keeps its DuckDB check. A listed case the shell answers, a different refusal, a refusal
the list does not hold and a line naming no case each fail, so closing a gap shows as a line to
remove.

| test | what it proves |
|---|---|
| `test_sql_e2e_core_checks` (`:sql_e2e`) | the reader and the lists fed broken input: malformed or repeated lines, a refusal or gap for no case, a case with no answer, an answer with no case, a file that is no case; a refusal unlisted, listed but answered or worded otherwise |
| `test_sql_capability_core_checks` (`:sql_e2e`) | the flags and the staging of one capability's cases: a flag absent, empty or given twice, a case named but not staged, staged but not named, named twice or empty, a staged refusal list |
| `test_sql_e2e_shell` (`:sql_e2e_shell`) | every case equals DuckDB's answer or is refused as listed through the shell, or is a gap refused as `shell_gaps.tsv` lists; the staged corpus holds as many cases as `cases/` does; every gap line names a case; one DuckDB answer changed in one cell fails that case alone; through a stand-in library that answers every plan with the same wrong rows, every case that reaches the library fails |
| `test_sql_e2e_shell_checks` (`:sql_e2e_shell`) | the shell runner fed wrong answers and lists: a wrong cell, row, row order or column name; a refusal unlisted, listed but answered or worded otherwise; a gap case the shell answers or words otherwise, a shell refusal no gap lists, a gap line naming no case; a shell with no table; resident twins held in memory |
| `test_sql_capability_shell_checks` (`:sql_e2e_shell`) | the check of one capability's cases through the shell fed wrong stagings, a refused or wrong case, and a gap case with the gap lines of other capabilities left alone |
| `test_sql_e2e_run_sql` (`:run_sql_tests`) | every gap of the shell equals DuckDB's answer through `sql_run`'s `run_sql` or is refused as `refusals.tsv` lists, and no other case runs; the staged corpus holds as many cases as `cases/` does; the run_sql runner and its check of one capability fed a wrong answer, an unlisted refusal and a case not staged; a case over a resident twin held to DuckDB; a session with no table; resident twins registered from memory |
| `test_sql_<capability>` | one capability's cases alone, through the shell, each equal to DuckDB's answer, a case the shell does not answer yet refused as `shell_gaps.tsv` lists; `test_sql_scan_in_memory` runs through run_sql, each case equal to DuckDB's answer. The target the capability's `sql` cell of the [surface capability matrix](https://github.com/komira-ai/komira/blob/main/docs/surface_capability_matrix.md) names (`mojo_test`, run by `buck2 test`) |

## The benchmark runner, its Q6 probe and the stored plans

More libraries of this package serve the benchmarks. None has a conda package or a README
that the build runs; each README below is read as text, and the examples of each are run by a
welded test (`tests/test_readme_examples.mojo`).

| library | what it is |
|---|---|
| `//src/sql_shell:bench_runner` ([README](bench_runner/README.md)) | the benchmark runner: one query on the pinned DuckDB and the komira arm, the answers compared before anything is timed. The program's komira arm is `StoredPlanArm`, which runs the plan the SQL library made for the query before the run (`--plans DIR`); `KomiraArm` hands the text to `sql_run`'s `run_sql`. The program is `komira_bench_runner_main` |
| `//src/sql_shell:bench_plan_index` | the layout of a directory of stored plans (the index, the placeholder path of each table, the binding of real paths over it), `TableBinding` and the tables of the benchmark datasets, with no SQL library and no engine behind it: the planner (`bench_plans`) and the runner (`bench_runner`) both import it, and its welded test is `test_plan_paths` |
| `//src/sql_shell:bench_q6_phases` ([README](bench_q6_phases/README.md)) | a profiling probe of TPC-H Q6 on the engine, per phase and thread count, run through `sql_run`'s `run_sql` because its subject is the engine's per-phase timers including parse and bind. The programs are `komira_bench_q6_phases_main` and `komira_bench_q6_stage_main`; `q6_phase_probe` runs both on the farm |
| `//src/sql_shell:bench_plans` | test-only: the plan writer. For every query of `bench_corpus` it binds and encodes the text with this package's `plan_statement` over tables registered at placeholder paths, with no engine and no libkomira, and writes the plans and an index that also lists each query the SQL library refuses, with its refusal. `bench_plan_files` builds them on the farm over the staged TPC-H scale factor 1 files and the tiny h2o files the writer generates, and records DuckDB's answers to the h2o queries over those files; the writer also makes three small plans of their own (`arm_plans`) for the stored-plan arm's test. It depends on `bench_plan_index`, not on `bench_runner`, so no program made from it links the engine |
| `//src/sql_shell:bench_plan_answers` | test-only: every stored plan run by `StoredPlanArm` and held to DuckDB's recorded answers, TPC-H over scale factor 1 and h2o over the tiny files; a query the arm does not answer is listed in `bench_plan_answers/tests/stored_plan_gaps.tsv` with its refusal word for word. It depends on neither `bench_plans` nor `sql_shell`: its test data comes from programs built from `bench_plans`, and its tests open no libkomira directory |

| test of `:bench_plans` | what it proves |
|---|---|
| `test_plan_writer` | a corpus subset planned over tiny h2o files: the index lines in byte order with each query's digest and the tables its plan reads, a refused query listed with its refusal and given no plan, a plan holding the placeholder path and nothing of the machine that made it, the check of a plan's paths and its messages, the footers answering a placeholder from its file and no other path, a directory of plans made once, and the program's flags |

| test of `:bench_plan_answers` | what it proves |
|---|---|
| `test_stored_plan_arm` | the stored-plan arm over the three small plans the writer made at build time, run on the real engine over a tiny h2o file: the answer of a plan equals the expected rows, a key with no plan, a query whose text changed and a recorded refusal are refused as their tokens say, a plan that cannot be bound is an execution failure naming the query, a path too long for its placeholder ends `prepare` naming the table, and cold reps prepare again |
| `test_stored_plan_answers` | q1 to q22 of TPC-H run from their stored plans over scale factor 1, and the h2o queries over the tiny files, equal the answers DuckDB recorded (signature with the runner's float tolerance, and `ORDER BY` order), or are the refusals the gap list holds word for word |

## SQL run in process

`//src/sql_shell:sql_run` is for the tests and benchmarks that run SQL text in their own process:
`SqlEngine` holds a table catalog and the Parquet footers its binder reads, as `SqlShell` does,
beside an engine context of `sdk_exec` that holds no table. `run_sql` parses the text, binds it
against that catalog, checks a `COPY`'s destination at `bind`, runs the plan with sdk_exec's
`run_plan_with` and writes a `COPY`'s file or partitioned directory at `execute`; each refusal
names its step with the step's own message. `register_parquet` and `register_iceberg_table` add a
table to the catalog. It links the engine, so no target whose runs load libkomira names it but
the three tests listed in `tools/build/selftest/graph/libkomira_engine_allowed.tsv`. Each of its
welded tests (`sql_run/tests/`) says in its header what it proves.

## Tests

| test | what it proves |
|---|---|
| `test_cli` | `run_cli` in process against libkomira: each format's exact output, a script with `COPY`, `CREATE TABLE AS` and `CREATE OR REPLACE`, the REPL from a pipe, the REPL's prompts on a terminal, refusals with their step, code and position, the command lines it refuses, a library and a file that do not open, and Ctrl-C before a statement |
| `test_corpus_slice` | the first 200 cases of the SQL conformance corpus, in byte order of `<corpus>/<case>`, run in process through `sql_run`'s `run_sql` (bound against its own catalog, the plan run by sdk_exec's `run_plan_with`) and through the shell and the plan door, answer the same canonical text or are refused with the same text, and the shell's refusals are exactly the slice's lines of the corpus's `refusals.tsv` |
| `test_corpus_whole` | every case of the SQL conformance corpus runs through `sql_run`'s `run_sql` in process and through the shell and the plan door: the two answer the same canonical text (column types included) or refuse with the same text, and each path's line of the corpus's `refusals.tsv` and `differences.tsv` (its answer written as the corpus writes DuckDB's and compared with the committed one) is exactly the line the lists hold; the cases the shell does not yet answer as `run_sql` does are listed in `tests/corpus_gaps.tsv`, each with the shell's refusal word for word, and a gap that closes fails the test until its line is removed; on linux-x86_64, where the corpus's answers were written, every cell is held byte for byte, and on another host a NaN is alike a NaN of either sign and a transcendental case's DOUBLE is alike within 4 ulp (komira_corpus_answer's `difference.mojo`) |
| `test_input` | lines of a pipe one at a time, a last line with no LF, the end of the input, a SIGINT while waiting, and a descriptor that cannot be read |
| `test_interrupt` | the SIGINT latch counts each SIGINT and a mark sees those after it; a run the stand-in of ABI 1.12 holds is cancelled by a SIGINT after the mark, and one with no SIGINT is not |
| `test_library` | the checks before libkomira is used (no file, not libkomira, a call missing, the ABI versions taken and refused, a context that does not start) and every way a plan door refusal is read, against komira's stand-in libraries |
| `test_output` | the exact table and CSV text of answers built in process, every printed type, a type they do not print refused, and Arrow streams that read back |
| `test_script` | SQL text split at `;` outside quotes and comments, the text after the last `;`, each statement's line and column, and block comments blanked in the parser text |
| `test_shell` | queries, a `read_csv` relation and `COPY` files answer what `sql_run`'s `run_sql` answers and write the bytes it writes; refusals at `parse`, `bind` and `execute` are `run_sql`'s text; a removed file is refused and the shell runs on; a missing file is not registered |
| `test_shell_copy_csv_options` | `COPY ... TO` a CSV file with DuckDB's CSV options through the plan door: the bytes `run_sql` writes for each option, compressed and partitioned files in the same dialect, the refusals `run_sql` gives, and task examples 43 and 100 unchanged |
| `test_shell_copy_partitioned` | `COPY ... (PARTITION_BY ...)` through the plan door: the Hive trees `run_sql` writes, escaped and NULL values, an empty result, the refusals `run_sql` gives with nothing touched, and task examples 97 and 98 unchanged |
| `test_statement` | SQL text to plan bytes with no library: a query, a `COPY`'s write target with its partition columns and CSV options, and each refusal with its step and exact text |

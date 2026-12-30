# bench_runner

The program that runs one benchmark query on both engines and writes the result. For each query it:

1. starts the pinned DuckDB (`bench_duckdb`) with the thread count and memory limit of the run, and registers the dataset as one view per Parquet file;
2. prepares the komira arm with the same tables, thread count and memory limit;
3. runs the query on DuckDB in JSON mode (the reference rows) and on the arm with its rows materialized;
4. compares the two by signature (exact for integers and text, a relative tolerance for floats) and, when the query has `ORDER BY` keys, checks the arm's row order;
5. times the query only if the answers match: warm (sweeps of reps) and, if asked and possible, cold (the file cache dropped before every rep of either engine). Every run is kept: nothing is run to be thrown away and no run is dropped from the result, the first of each sweep included. The run that checks the answer (step 3) is the first execution of the query on each engine, so it is timed and counted too and recorded as that engine's first run, including for a query that is refused or answered wrongly (its check runs are kept in the cell's `check_runs`, and the cell stays unverified). The engine whose check run goes first alternates by the query's position: DuckDB's first for the first, third, ... query, the arm's first for the second, ..., so neither always pays the reads of a cold page cache. This balances the order effect only across queries: a single query's first-run ratio still carries it (whichever engine ran first read the cold file pages). Each run is recorded with its time and the minor and major page faults its engine's process took during it;
6. fills a `BenchResult` (`bench_report`) per temperature and writes it.

It implements these parts of `docs/design/lowering_and_pipeline.md` section 7.4: both engines at the same thread count and memory limit, cold and warm reported separately, results checked before timing under a stated float tolerance, refusals listed. It does not implement the disclosure rule: shortcuts both engines take (a `COUNT(*)` from the footer) and options that cost throughput for reproducibility (grain state) are not marked.

**Derived from TPC-H; not comparable to published TPC-H results.** Where a run reads the `tpch` suite, the console report says so once (`suite tpch-derived: ...`); no number this program writes is a TPC-H result. The suite id in data stays `tpch`. ClickBench query text is not shipped or assumed here: the program takes the query text as a file.

## The komira arm

`EngineArm` is the whole interface of the engine under test:

```text
label() -> String
prepare(tables, threads, memory_limit_bytes) raises
run(query, materialize) raises -> ArmAnswer
close() raises
```

`run` ends one of four ways, which are the stages of the result: rows (`ARM_ROWS`; `ArmAnswer.with_rows` for the check run, `ArmAnswer.counted` for a timed run that consumes the result as the engine's own sink would), a refusal (`ARM_REFUSED`, with the construct as a token: `UNSUPPORTED:<construct>` in the result), a bind failure or an execution failure. A raise is a fault of the arm and ends the run.

The query is passed whole (`QuerySpec`: suite, id, dataset, text, `ORDER BY` keys, and `sha256()` of the text), so an arm can serve a query from the text (`run_sql`) or from a plan it holds for `query.key()`. `RefusalArm` refuses every query with one construct (`no_engine_arm` by default); it is for the tests of the runner. The line that builds the arm in `entrypoint.mojo` is the seam, and it builds `StoredPlanArm` over the directory `--plans` names (the stored plans, below); `KomiraArm` is the arm that hands the text to sql_run's `run_sql` and stays for its tests.

`KomiraArm` (`komira_arm.mojo`) is the komira engine through `sdk_exec`:

- `prepare` builds a `SqlEngine` (sql_run) with `EngineOptions(worker_count = threads, memory_budget_bytes = memory_limit_bytes)` and registers every table as a Parquet table in its catalog. A table the engine cannot register is a raise that names it (the run ends). Preparing again first closes the context it holds.
- `run` hands `query.text` to sql_run's `run_sql`. Batches are the answer: the typed rows when `materialize`, the row count alone otherwise (the result is still executed in full). A refusal is `UNSUPPORTED:<step>.<CODE>` in the result, for example `UNSUPPORTED:lower.LOWERING_JOIN_UNSERVED` (a join whose ON has a predicate over both sides today): the step that refused and the code that starts the engine's message; a message with no code gives the step alone (`parse`). The token never holds the engine's text because the result refuses a token with a path in it; the whole message is in the arm's `last_refusal`. A result column type the conversion does not map is a refusal `UNSUPPORTED:result_type_unsupported`, never a wrong value.
- A refusal from `run_sql` is recorded by what it means (`outcome_of_refusal`), because the engine reports every failure as a refusal naming a step:

| the engine's refusal | recorded as |
|---|---|
| any `parse` refusal; a lowering refusal (`LOWERING_*`, a join whose ON has a predicate over both sides today); `EXECUTE_UNSUPPORTED_*`; `OPTIMIZE_UNRESOLVED_SCALAR`; `STATEMENT_NOT_A_QUERY`; a binder message starting `SQL not supported` | `UNSUPPORTED:<token>`: unserved, not a failure |
| any other refusal at `bind` (unknown column or table, a type error) | `BIND_FAIL` |
| any other refusal at `optimize`, `lower` or `execute` (an INT64 sum out of range, a memory budget denied, a pool not whole) | `EXEC_FAIL` |

  The engine's message of a `BIND_FAIL` or `EXEC_FAIL` is on the console (the failed list), never in the result.
- `close` drops the context. A cold rep closes and prepares again.

The rows are the cells `bench_duckdb` makes from DuckDB's JSON output, so the two signatures are built from the same kinds of cell (`convert.mojo`). DuckDB's shell quotes DECIMAL, HUGEINT, UHUGEINT and UBIGINT values; the session reads them by the column types of `DESCRIBE <query>` (the query itself is never rewritten or cast):

| engine column | DuckDB JSON | cell |
|---|---|---|
| DECIMAL(p, s) | `"123.4567"` (quoted) | exact decimal: the canonical text of the exact value, at any scale, scale 0 included (never a float division, never a double) |
| DOUBLE / FLOAT | `1.5` | real (a FLOAT from its shortest text) |
| TINYINT to BIGINT, UTINYINT to UINTEGER | `7` | integer |
| UBIGINT | `"7"` (quoted) | integer inside 63 bits, else exact decimal (scale 0) |
| VARCHAR | `"abc"` | text |
| DATE | `"1994-01-01"` | text `YYYY-MM-DD` (years 0001 to 9999) |
| NULL | `null` | null |

A HUGEINT is read as an exact decimal whatever its size, the representation of the engine's DECIMAL(38,0), the only column type Arrow has for it. DuckDB's HUGEINT against the arm's DECIMAL(38,0) with exactly equal values is the one allowed departure (the table in the README of `bench_duckdb`, "Allowed departures"): the cell is timed and keeps its ratio, its value is `DEPARTURE:Arrow has no 128-bit integer: HUGEINT as DECIMAL(38,0)` and its verdict `DEPARTURE`, never `PASS`; the summary line says `DEPARTURE n/m` and `comparison.txt` lists the allowed departures. Unequal values, HUGEINT against INT64 and every other pair of declared types are wrong answers.

A decimal column is compared exactly (count, sum, minimum, maximum and a hash of every value), and against a double column it is a difference of kinds. Which types DuckDB's JSON quotes is taken from the quoting rule of the shell's JSON renderer in DuckDB's source, and what it prints for NaN from its documented output; neither is checked against a fixture of the real binary here; the first real run checks it (a mismatch shows as a wrong answer, not a silent pass).

Each column also carries a declared type from its Arrow type (`arrow_declared_type`, `ResultSet.types`): `DECIMAL128(p,s)` is `DECIMAL(p,s)`, `INT64` is `BIGINT`, `INT32` is `INTEGER`, `FLOAT64` is `DOUBLE`, `STRING` is `VARCHAR`, `DATE32` is `DATE`, and so on; the whole table, with DuckDB's names, is in the README of `bench_duckdb` (Declared column types). The comparison fails by name when the two declared types differ even if every value is equal (`column 0 declared type differs: INTEGER against BIGINT`), and a type outside the table is reported as not in the mapping. The declared type is not the cell kind: an `INT32` and an `INT64` column both give integer cells and still differ.

Not mapped yet, and so refused: dictionary-encoded strings, booleans, timestamps, times, intervals and nested types.

## Stored plans: the komira arm of the program

The program's komira arm is `StoredPlanArm` (`stored_plan_arm.mojo`): it runs the plan the SQL library made for each query before the run, so what it times is the plan door, the optimizer, lowering and the run, and not the parser or the binder. The runner still hands the query text to DuckDB.

The plans are a directory (`bench_plan_index`'s `plan_paths.mojo` says its layout), built by `//src/sql_shell:bench_plan_files` on the farm from `bench_corpus` (TPC-H q1 to q22 and the h2o queries) by the plan writer of the `bench_plans` library, which binds and encodes each text with the SQL library alone:

```text
plans.tsv             one line per query key, in byte order: key, the sha256 of the query's text,
                      and the tables its plan reads; or, for a query the SQL library refuses,
                      key, sha256, an empty column and the refusal text
<suite>/<id>.plan     the plan bytes of a query the SQL library planned
```

```text
./buck2 build komira//src/sql_shell:bench_plan_files[plans] --show-output
```

A plan is made once and the files are known only when the benchmark runs, so a plan holds each table at a placeholder path, a fixed absolute path of more than 1024 bytes that names no file. `prepare` builds an `EngineContext` as `KomiraArm` does and keeps each table's real path (no table is registered: a plan's scans carry their own sources); a real path too long for its placeholder ends `prepare`, naming the table. `run` finds the plan by `query.key()` and:

| the query | answered as |
|---|---|
| has no entry in the index | refused, `UNSUPPORTED:no_stored_plan` |
| has a text whose sha256 is not the one the plan was made from | refused, `UNSUPPORTED:stored_plan_text_changed` |
| was refused by the SQL library | as `KomiraArm` answers the same refusal (`outcome_of_refusal`, `refusal_token`) |
| has a plan | the plan's bytes get each table's real path in place of its placeholder, padded to the placeholder's length with `/` before the last component (repeated slashes name the same file, so no length in the plan changes), are decoded with `plan_wire.plan_from_bytes` and run with `run_plan`; the batches become the answer as `KomiraArm` makes it (`answer_of_outcome`) |

A plan whose paths cannot be bound or which does not decode is an execution failure whose message, on the console, names the query. The bytes of a plan with its paths bound are kept until `close`, so a timed run reads no file.

`--plans DIR` is required for the in-process komira arm; without it the program exits 2. A run with `--worker` uses no plans and ignores `--plans`.

## Lanes: a library in a worker process

With `--worker PATH` (and `--worker-arg WORD` for each of its arguments, in order; a word may start with `--`), the arm is `WorkerArm` (`worker_arm.mojo`): the program, started with no shell and nothing from the runner's environment, serves one library of a lane, and the runner speaks to it over its stdin and stdout, one line of JSON each way. The lanes are:

- the Python lane (`python/bench_lane` in the repository): pandas, polars and the komira Python SDK;
- the TypeScript lane (`node/bench_lane` in the repository): nodejs-polars and the komira TypeScript SDK.

The protocol, in `worker_arm.mojo`'s header:

| request | reply |
|---|---|
| `{"op":"prepare","threads":N,"memory_limit_bytes":N,"tables":[{"name","path","rows"}]}` | `{"reply":"prepared","lane","library","version","threads","memory_limit","compare"}` |
| `{"op":"run","key","suite","id","sql","materialize":B}` | `{"reply":"rows","row_count":N,"types":[...]}`, then with `materialize` one line of rows in the form of DuckDB's JSON mode; or `{"reply":"refused","construct":T}`, `{"reply":"bind_fail","message":M}`, `{"reply":"exec_fail","message":M}` |
| `{"op":"close"}` | `{"reply":"closed"}` (the process stays up for a cold rep's `prepare`) |
| any | `{"reply":"fault","message":M}`: a fault of the run |

The rows are read by `parse_json_rows`, the reader of DuckDB's own answer, with the declared types the worker names, so both sides of the comparison are cells of the same kinds. A refusal token is letters, digits, `_` and `.` only. A fault, a reply that is not JSON or not one of these, an end of output and a silence past `--max-silence-ms` end the run; so does an exit status other than 0 when the runner closes the worker's stdin at the end. The runner times `run` on its own clock around the request and the reply (a timed run asks for no rows, so its reply is one short line), and the page faults of a run are those of the worker process.

The worker states what its library was given, and the run writes it to `arm.json`: the lane, the library and its version, the threads (pandas runs on one thread, and says so) and the memory limit (pandas and polars have none, and say so). The result's `komira` side holds the times of the arm, whichever library it is, so a run of a lane's library is a result of that library against DuckDB; arm.json names it.

A worker says how its answers are compared (`compare`):

- `typed`: as the in-process arm's, every value exactly as its kind says and the declared column types too (the komira SDKs);
- `values`: the library holds decimal columns as floats (pandas, polars), so both sides are compared by value alone (`values_only_rows`): every decimal, DuckDB's and the arm's, is the double of its value under the float tolerance, and declared types are not compared. comparison.txt and the console say so.

## What a run leaves

| file | holds |
|---|---|
| `warm/result.json` | the warm result: `komira-bench-result/2`, with every run of every sweep and its page faults |
| `cold/result.json` | the cold result, only when cold was measured |
| `arm.json` | who the arm was: `lane` (`in_process`, `python`, `typescript`), `library`, `version`, `threads`, `memory_limit` (what it was given, in words) and `compare` (`typed` or `values`) |
| `comparison.txt` | the tolerance the answers were compared under: floats within the larger of `float_rel_tol` times the larger magnitude and `float_abs_floor`, everything else (declared column types included) exact, or, for a values-only arm, decimals as floats and declared types not compared; then one `allowed departure <reason>` line per entry of the table of allowed departures; it is also printed |
| `queries.sha256` | `<suite>/<id> <sha256 of the text>` per query in run order, then `listing_sha256` of those lines |

## First run, steady state, and page faults

A cell reports its first run (the run that checks the answer, executed before the sweeps on each engine, which is what a user's first query pays), its steady-state time and the spread of its sweep medians in separate columns (the steady-state time is the median of all the reps of each sweep, then the least over the sweeps; nothing is excluded), and the headline states the steady-state ratio with the first-run ratio beside it. `bench_report` defines the words once (`STEADY_STATE_DEFINITION`): the steady-state time is the median of all the reps of each sweep, and the least of those medians over the sweeps. The first run is not hidden by a warm-up and not discarded by the harness (it differs from a timed run in materializing its rows, and each engine's first run includes something different: DuckDB's is marker to marker in its child process, the query plus the JSON rendering of every row to stdout; komira's is the host clock around `arm.run` with rows, the execution plus the Arrow-to-rows conversion; the harness's own parsing of the answer is in neither, and the two overheads differ, so a large result set skews the first-run ratio; in the cold result, where every rep starts from a dropped cache and a fresh context, the first run is the first cold rep instead): a wide run's first runs take many more page faults than later ones, and that cost is the engine's to remove.

The page faults of a run come from the process counters, read just before the run and just after it:

- komira: `getrusage(RUSAGE_SELF)` of the runner process, through `EngineArm.faults` (the engine runs inside the runner, on its own worker threads). An arm that cannot read it reports none.
- Faults are all or nothing per side: if any run of a side, its first run included, had no reading, the faults of the whole side are `null`.
- DuckDB: the DuckDB process is a child of the runner, so its counters are the minor and major fault fields of `/proc/<pid>/stat` of that child, read by `ProcessTransport.child_faults` around each timed query (before it is sent and after its end marker is read). On a platform without `/proc` the reading is absent, and the result records the faults of that side as not measured (null), never as zero.

Warm and cold are two results because the result model holds one number of reps per run and has no temperature field. The schema has no field for the digest of a query either, hence `queries.sha256`.

A query the arm answers wrongly is a cell with stage `EXEC_FAIL` and value `UNVERIFIED:answer differs from duckdb` (or `rows not in ORDER BY order`), and no time on either side: the model cannot hold a `DIVERGENT` cell without a komira time, and a wrong answer is not timed. The first difference is on the console, in the "failed" list.

The console report lists the shared settings as DuckDB read them back, the warm table and its PASS line, the cold table or why there is none, the queries the arm refused ("unserved", with the token) and the ones that failed.

## Cold runs

Cold means the operating system's file cache is dropped, and the komira arm is closed and prepared again before each of its cold reps, so what it caches in its process (footers, metadata) is gone. Limits: the drop writes to the control file without a `sync` first (the inputs are read-only files, so they hold no dirty pages; a sync would need a foreign call this package does not make), and DuckDB's session is not restarted, so what DuckDB caches in its own process survives a cold rep. A cold number is the cache-dropped one, not a fresh-process one.

A cold rep drops the file cache first. The runner asks a `CacheDropper`; `ProcDropCaches` writes `3` to the kernel's drop-caches control file (`--drop-caches-file`), which needs the privilege to do so. If the host cannot drop (or the first drop fails), cold is not measured and the report says why; warm is unaffected. A drop that fails later, in the middle of a cold measurement, is a fault of the run: the program exits 2 and writes no result. `--cold-reps` is ignored when `--cold-sweeps` is 0.

## The program

```text
komira_bench_runner_main
  --duckdb PATH --cache-dir DIR --out-dir DIR
  --dataset NAME --scale SCALE --suite NAME --query ID --sql-file PATH
  [--order-key COLUMN[:desc][:nulls_first]]...
  --hostclass LABEL --cpu-model TEXT --os TEXT --komira-version TEXT --cores N --mem-bytes N
  [--threads N] [--memory-limit-bytes N] [--duckdb-version V]
  [--warm-sweeps N] [--warm-reps N] [--cold-sweeps N --cold-reps N --drop-caches-file PATH]
  [--pass-max X] [--max-silence-ms N]
  [--js-measure-result]
  --plans DIR
  [--worker PATH [--worker-arg WORD]...]
```

Every value is a flag; nothing is read from the environment. The DuckDB binary is checked against the pin before it is started. The dataset is verified against its manifest, and its lock (`<cache-dir>/locks/`) is read and verified or, if there is none, written from that verification; the lock's fingerprint is in the result. The query text is the file with its trailing newlines and spaces removed. The host class is an opaque label you choose, never the output of `hostname`. `--cores` and `--mem-bytes` are asserted by the caller and written to the result as given; the program does not detect them (the default thread count is `--cores`).

`--plans DIR` is the directory of stored plans the komira arm runs (see above); `--js-measure-result` (no value) adds an optional machine-readable summary: after `warm/result.json` is written and the report is printed, the program prints one last line, `js-measure-result ` and a single line of compact JSON with the four members `steady_ms`, `first_run_ms`, `duckdb_steady_ms` and `verdict`. They are fields of the warm result's cell, in milliseconds: komira's `ms`, komira's `first_run.ms`, DuckDB's `ms`, and the cell's `verdict`. A value the run did not produce is `null`, never 0; a cell that was not timed (refused or answered wrongly) has no first run, and its check runs are not given in its place. If the line cannot be built, the report is still printed, followed by one line `error: js-measure-result: <reason>` instead, and the exit status is the run's. The line is under 8 KiB and nothing is printed after it. Without the flag the output is as it was. `--scale` is the manifest's spelling (`sf1`), not a bare number.

Exit status: 0 only when every query ran and its values matched, 1 otherwise (a refused query is 1), 2 for a bad argument or a fault of the run.

## Limits

- It drives the arm and DuckDB one query at a time. The komira arm is timed on the host clock around `run`; DuckDB from marker to marker in its session. A time the clock cannot resolve ends the run: use a dataset where the query is long next to one pipe read.
- Every timed komira run must return the row count of its verified run, or the run ends. A timed DuckDB run renders nothing, so its row count is not seen; DuckDB's answer is checked by the run that fetched it.
- DuckDB is not timed for a query the arm refused or answered wrongly.
- The corpus (`bench_corpus`) is not a dependency; the query text is a file. A corpus query maps to `QuerySpec` field for field.

## Tests

`tests/test_inputs.mojo` (digests, tables and scale, flags, the refusal arm, settings), the layout of stored plans (placeholder paths, the index, padded paths, binding paths into a plan's bytes) in `bench_plan_index`'s `tests/test_plan_paths.mojo`, the stored-plan arm over small plans made at build time (`tests/test_stored_plan_arm.mojo`) and the answers of every stored plan against DuckDB's in `bench_plan_answers`, `tests/test_js_measure.mojo` (the summary line and the flag), `tests/test_runner.mojo` (the run over a DuckDB transport, an arm and a cache dropper that live in the test, with a manual clock) and `tests/test_worker_arm.mojo` (a lane's worker as the arm, over a worker that lives in the test: the protocol, every broken reply a fault by name, a values-only arm against DuckDB's decimals in a whole run, and arm.json), `tests/test_komira_arm.mojo` (the real engine arm over a lineitem-shaped Parquet file and a DuckDB stand-in whose Q6 answer is computed in the test, and the conversion of result batches). No test asserts a duration the machine produced: every time is a number the fakes add to the clock. Each test file's header says what each test proves.

## Example: flags, a query and the refusal arm

`parse_flags` reads the program's flags and fills the defaults: the thread count is the core count and the memory limit is 80 percent of the memory, rounded down to a whole KiB. `QuerySpec` names one query and hashes its text. `RefusalArm` is an arm that refuses every query with one named construct.

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from bench_plan_index import TableBinding
from bench_runner import ARM_REFUSED, QuerySpec, RefusalArm, parse_flags


def main() raises:
    var words = List[String]()
    var text = String(
        "--duckdb d --cache-dir c --out-dir o --dataset tpch --scale sf1 --suite tpch --query q6"
        " --sql-file q.sql --hostclass test-class --cpu-model cpu --os linux --komira-version v"
        " --cores 8 --mem-bytes 1000000 --order-key 0 --order-key 2:desc:nulls_first"
    )
    for p in text.split(" "):
        words.append(String(p))
    var flags = parse_flags(words)
    assert_equal(flags.threads, 8)
    assert_equal(flags.memory_limit_bytes, 800_000 // 1024 * 1024)
    assert_equal(len(flags.order_keys), 2)
    assert_true(flags.order_keys[1].descending)
    assert_true(flags.order_keys[1].nulls_first)

    words.append(String("--bogus"))
    words.append(String("1"))
    with assert_raises(contains="unknown flag"):
        _ = parse_flags(words)

    var query = QuerySpec(String("tpch"), String("q6"), String("tpch"), String("abc"))
    assert_equal(query.key(), String("tpch/q6"))
    assert_equal(query.sha256(), String("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))

    var arm = RefusalArm()
    arm.prepare(List[TableBinding](), 4, 4096)
    var answer = arm.run(query, True)
    assert_equal(answer.kind, ARM_REFUSED)
    assert_equal(answer.detail, String("no_engine_arm"))
    assert_false(answer.completed())
```

## Example: the layout of stored plans

```mojo
from std.testing import assert_equal, assert_false, assert_true
from bench_plan_index import (
    PlanIndexEntry,
    TableBinding,
    bind_plan_paths,
    format_plan_index,
    holds_placeholder,
    padded_path,
    parse_plan_index,
    placeholder_path,
    plan_file_of,
)
from bench_runner import StoredPlanArm

# An index line: the key, the digest of the text, the tables the plan reads.
var read = List[String]()
read.append(String("x"))
var entries = List[PlanIndexEntry]()
entries.append(PlanIndexEntry(String("h2o/q1"), String("abc"), read^))
var text = format_plan_index(entries)
assert_equal(text, String("h2o/q1\tabc\tx\n"))
assert_equal(parse_plan_index(text)[0].key, String("h2o/q1"))
assert_equal(plan_file_of(String("plans"), String("h2o/q1")), String("plans/h2o/q1.plan"))

# A real path padded with slashes to a given length names the same file.
assert_equal(padded_path(String("/data/x.parquet"), 20, String("x")), String("/data//////x.parquet"))

# A plan holds its table at the placeholder; binding writes the real path over
# it and the length stays the same.
var holder = placeholder_path(String("x"))
assert_true(holder.byte_length() > 1024)
var plan = List[UInt8]()
for b in holder.as_bytes():
    plan.append(b)
assert_true(holds_placeholder(plan, String("x")))
var tables = List[TableBinding]()
tables.append(TableBinding(String("x"), String("/data/x.parquet"), -1))
var names = List[String]()
names.append(String("x"))
var bound = bind_plan_paths(plan, names, tables)
assert_equal(len(bound), len(plan))
assert_false(holds_placeholder(bound, String("x")))

# The arm of the program runs a directory of plans; nothing is read until prepare.
var arm = StoredPlanArm(String("plans"))
assert_equal(arm.label(), String("stored_plan"))
assert_false(arm.is_prepared())
```

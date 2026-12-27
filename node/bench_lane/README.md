# node/bench_lane: the TypeScript lane of the benchmark runner

The runner (`src/bench_runner`) times one query on DuckDB and on one arm. A lane adds arms that
run in a worker process the runner starts. This is the TypeScript lane: a worker run by the
pinned Node.js 24, for two libraries:

| library | what it is | what it runs |
|---|---|---|
| `polars` | [nodejs-polars](../../third_party/node/README.md) 0.26.2, with its native package for linux x64 | one lazy query per corpus key ([`queries_polars.ts`](queries_polars.ts)), collected |
| `komira` | the komira TypeScript package ([`node/`](../README.md)) | one lazy-frame program per corpus key ([`queries_komira.ts`](queries_komira.ts)), collected |

The contract with the runner (the protocol, the answer's JSON and declared types, the rules the
queries follow) is the lane contract shared with the Python lane (`python/bench_lane`). This file
says how this lane meets it.

## Starting the worker

```
node node/bench_lane/lane_worker.ts --library <polars|komira> --threads <N>
```

Node 24 runs the TypeScript file by stripping its types, so there is no build step. The libraries
are imported by bare name (`nodejs-polars`, `@komira-ai/komira`), so the worker must be started
where Node finds them: in a directory tree with a `node_modules` holding the packages (the tests
stage it so; `//third_party/node` pins nodejs-polars and its native package).

`--threads` is given at start because polars sizes its pool when it is imported: the worker sets
`POLARS_MAX_THREADS` in its own process environment from that flag, then imports nodejs-polars
(dynamic `import()`, [`cli.ts`](cli.ts)). A `prepare` for another thread count is a fault. The
komira library takes the count at `prepare`, as `Session({ threads })`.

A start the worker cannot make (a flag missing, `--threads` not a positive integer, an unknown
library) writes its reason to standard error and exits with 1. The protocol never has a reply to
give for it.

## What each library is given

| | threads | memory limit | `compare` |
|---|---|---|---|
| `polars` | `POLARS_MAX_THREADS` set to `--threads`. nodejs-polars does not report its pool size, so the reply says what was set, not what the library measured | none: nodejs-polars has no memory limit. The reply says so; a `memory_limit_bytes` in `prepare` is not applied, and the reply says that too | `values`: decimal columns are read as Float64 |
| `komira` | `new Session({ threads })` | `new Session({ memoryLimit })` when `prepare` gives one above 0, else the Session's default | `values`: decimal columns are read as Float64 |

The `prepared` reply carries `lane: "typescript"`, the library, its own version string (`pl.version`
for polars, the package's `version` for komira) and these two texts.

## The queries

`queries_polars.ts` and `queries_komira.ts` have one implementation per corpus key (`tpch/q1` to
`q22`, `h2o/q1` to `q10`, `h2o/j1` to `j5`; the SQL is in `src/bench_corpus`). Each is written once,
the way a polars user writes it: `scanParquet` per table, the operators of the query, a lazy frame
that the worker collects. The komira frame has nodejs-polars's names, so the two files are the same
programs. Where the komira frame has no verb, the program says the same with the operators it has:
a rename is an `alias` in the scan, a groupby key or a select; the two largest values of a group
(h2o q8) are the first two rows of a `cumCount` window ordered by value; a correlation (h2o q9) is
computed from the sums of the rows that have both values; the suppliers of an order's late lines
(TPC-H Q21) are counted over the late lines in a frame of their own; the mean of a filtered column
(Q22) is the mean of a `when`. The rules:

- Every table is read from its Parquet file inside the run, and only the columns the query names
  (`parquetScan`). The files are the paths `prepare` gave; nothing is kept between runs. The komira
  library reads each file's schema at `prepare` (an empty read of the file), so that a file it cannot
  open is a fault of `prepare`; polars reads nothing at `prepare`.
- A DECIMAL column is cast to Float64 when it is read. TPC-H decimals are `DECIMAL(15,2)`, so
  the answer's decimal columns are floats, which is what `compare: values` declares.
- The answer has the SQL's columns, names and order of columns; for a query with a top-level ORDER BY
  its row order; the same LIMIT. Sums and counts of integers are integers, averages floats.
- SQL's NULL rules where polars differs: `sum` over no non-NULL value is NULL, not 0 (`sqlSum`: global
  aggregates, and every sum of a nullable h2o column); `corr` over no row with both values is NULL,
  not NaN; a groupby over a column with NULLs has a group for them, as in SQL.
- Correlated subqueries are written as the polars operators that mean the same: Q2's minimum cost
  per part is a grouped minimum joined back; Q17's average per part is a window (`over`); Q18's
  `having` is a filter after the group; Q20's `in` and the aggregate over `lineitem` are a semi join
  and a grouped join; Q21's `exists` and `not exists` are two distinct counts per order (suppliers,
  and late suppliers) read against the line's own supplier; Q22's average is the mean of a filtered
  column in a filter.
- Q18's sixth column is named `sum(l_quantity)`, as DuckDB names it.

The TPC-H queries are derived from TPC-H; not comparable to published TPC-H results.

Every key has a program in both libraries; none is refused for a missing operator. A key the lane
does not know (any other key) is `refused` with the token `no_query`. What the komira engine itself
refuses or fails while running (a `median` or `std` of a group, for one) is the engine's answer,
recorded as below.

## The answer

A library's answer becomes the protocol's JSON in [`convert.ts`](convert.ts) (values),
[`convert_polars.ts`](convert_polars.ts) and [`convert_arrow.ts`](convert_arrow.ts) (declared types).

- integers as JSON integers (an int64 beyond 2**53 from Arrow is a bigint and is written whole);
  floats in the shortest form that reads back (`String(x)`; a single-precision FLOAT is shortened as a
  single); `NaN`, `Infinity` and `-Infinity` as bare words; DECIMAL as a quoted exact string with its
  scale's digits (read from the 128-bit value, never through a double); DATE as `"YYYY-MM-DD"` (UTC),
  text as a JSON string, NULL as `null`, booleans as `true` and `false`.
- the declared types come from the Arrow type (komira) or the polars type (polars): int8 to int64
  are TINYINT to BIGINT, uint8 to uint64 UTINYINT to UBIGINT, float32 FLOAT, float64 DOUBLE,
  decimal128(p,s) `DECIMAL(p,s)`, string and large string VARCHAR, date32 DATE, bool BOOLEAN. A
  dictionary column is declared by the type it decodes to. Any other type (timestamp, list, date64,
  float16, decimal256, polars Datetime, List, Categorical, Decimal) is refused as
  `result_type_unsupported`.
- two columns of one name are an error of the run (`exec_fail`): the rows are objects.
- a timed run (`materialize` false) replies with the row count and the types; it never reads the
  cells, let alone writes them.

## Refusals and failures

- `refused`: the query cannot run in this library. polars: `no_query`, and `result_type_unsupported`.
  komira: `no_query`, and the SDK's refusal named `<step>.<CODE>` (`bind.BIND_SOURCE_UNSUPPORTED`; the
  step alone when there is no code, the code alone for an `UnsupportedOperation` without a step), for
  an error of the `parse`, `bind`, `optimize` or `lower` step or an `UnsupportedOperation`, whether
  the program raised it while it was built or `collect()` rejected with it; tokens are lower-cased
  for the reply. An error of the `execute` step (out of memory, say) is not a refusal.
- `exec_fail`: the library raised while running the query. The message goes to the console.
- `fault`: a request the worker cannot serve (not JSON, not an object, an unknown op, a missing or
  mistyped field, a `prepare` for another thread count, a `run` before `prepare`, a `prepare` whose
  files the library cannot open). A `run` request carries the corpus' SQL text in `sql`, which the
  runner sends and neither library reads. The worker replies and exits with 1. A second `prepare` without a
  `close` drops the first session first.

## The comparison policy

The tests compare a worker's answer with DuckDB's (`answers.json` of the tiny reference) by the
runner's tolerances, row by row, which is stricter than the runner (it compares per-column
signatures): as a multiset of rows; in the order of the query's ORDER BY when it has one (ties in
any order); integers and text exact; floats within max(1e-9 of the larger magnitude, 1e-6); for
`compare: values`, decimals as floats and declared types not compared; for `compare: typed`, the
declared types equal as well, DuckDB's HUGEINT being DECIMAL(38,0) (the runner's one allowed
departure, values exact; no library of this lane declares `typed` now, and `reference.test.ts` holds
the rule). A key komira refuses or fails to run is printed (`komira refuses
<key>: <token>`, `komira fails <key> while running: <message>`) and recorded, as the runner records
UNSUPPORTED and EXEC_FAIL; a wrong answer fails the test.

## Files

| file | holds |
|---|---|
| [`lane_worker.ts`](lane_worker.ts) | the entry: forwards the process's streams to `cli.ts` |
| [`cli.ts`](cli.ts) | the flags, the library's import (after `POLARS_MAX_THREADS` is set) |
| [`worker.ts`](worker.ts) | the protocol: requests, replies, faults, the `Backend` a library implements |
| [`backend_polars.ts`](backend_polars.ts), [`backend_komira.ts`](backend_komira.ts) | the two libraries behind it |
| [`queries_polars.ts`](queries_polars.ts), [`queries_komira.ts`](queries_komira.ts) | the queries of each library, one per corpus key, and its Parquet scan |
| [`convert.ts`](convert.ts), [`convert_polars.ts`](convert_polars.ts), [`convert_arrow.ts`](convert_arrow.ts) | the answer's JSON and declared types |

## Tests

Run with the pinned Node.js (`node --test`) by `node_binding_test`, from the staged directory, over
the tiny reference (`//python/bench_lane:tiny_reference_golden`: tiny datasets and DuckDB's answers,
checked in and held to the Python lane's oracle by its `golden_test`, so these tests hold no Python
rule). The
modules are measured: at least 99% of their lines and branches together covered.

`//node/bench_lane:polars_test` (no komira engine):

| test file | proves |
|---|---|
| `tests/protocol.test.ts` | against a stand-in backend: `prepare` records the tables and is answered with what the library was given; a run with `materialize` is answered with the row count, the declared types and the rows on the next line; a timed run sends the row count alone and never reads a cell; a refusal is a `refused` token of `[a-z0-9_.]`; a failed run is an `exec_fail` and the worker serves on; rows that cannot be written are an `exec_fail`; close, then prepare again, works; the end of the input ends the worker with 0; every malformed or unserved request (not JSON, not an object, unknown op, each field missing or mistyped, another thread count, run before prepare or after close) is a fault with a message and an exit of 1, and nothing is served after it |
| `tests/convert.test.ts` | floats shortest with NaN and the infinities bare, single-precision floats shortest, decimals exact (signs, zero padding, scale 0, 128 bits), dates, NULL for every kind, the rows' JSON and key order, duplicate column names refused; the declared type of every Arrow and polars type of the table, an Arrow table's and a polars frame's rows written exactly; every other type (timestamp, list, date64, float16, decimal256, a dictionary of timestamps; polars Datetime, List, Categorical, Decimal) refused as `result_type_unsupported` |
| `tests/polars_queries.test.ts` | every corpus key over the tiny reference through nodejs-polars in this process equals DuckDB's answer; the lane has exactly the corpus' keys; any other key is refused `no_query`; `prepare` says what polars was given and that it has no memory limit; an unregistered table fails by name; a sum over no rows and over only NULLs is NULL; a correlation is NULL without a pair and NaN for a constant column; the scan reads decimals as Float64 and only the named columns |
| `tests/polars_worker.test.ts` | the worker as a child process of the pinned node: every corpus key through the protocol equals DuckDB's answer; a timed run has no rows line; no-query key refused and the worker serves on; a failed run is an `exec_fail`; close, prepare, run again; closing the input ends it with 0; each fault ends it with 1; each bad command line exits 1 with its reason on standard error; standard output holds only protocol lines |
| `tests/cli.test.ts` | `--library polars` sets `POLARS_MAX_THREADS` from `--threads` and serves; another thread count at `prepare` is a fault; each usage error is thrown |
| `tests/reference.test.ts` | the checks the other tests rest on: the reader reads NaN, Infinity and bigints and refuses non-JSON; the comparison accepts DuckDB's answer and refuses a wrong integer, text, date, NULL, float beyond tolerance, a missing, extra or repeated row, rows out of the ORDER BY (descending, NULLs first or last), a column renamed or reordered, and, for `typed`, other declared types |

`//node/bench_lane:komira_test` (the komira package, addon and libkomira staged as npm lays them out):

| test file | proves |
|---|---|
| `tests/komira_backend.test.ts` | which engine errors are a refusal named `<step>.<CODE>` and which a failed run, whether raised while the program is built or by `collect()`; the session gets the threads and the memory limit and `prepare` reads each file's schema, and rejects for a file it cannot read; close and a second prepare drop the session; a key with no program is refused `no_query`; a program over a table that was not registered fails by naming it; every corpus key through the real engine is DuckDB's answer by `compare: values`, or is refused or fails while running and is printed (the engine's coverage, which the runner records as UNSUPPORTED or EXEC_FAIL); a program the engine refuses by name is a refusal |
| `tests/komira_queries.test.ts` | the komira lane has a program for exactly the corpus' keys, which are the polars lane's keys; the scan reads decimals as Float64, only the named columns, under their new names; a sum over no rows and over only NULLs is NULL; a correlation is NULL without a pair and NaN for a constant column; the two largest values of a group are two rows, ties counted as rows |
| `tests/komira_worker.test.ts` | the komira worker as a child process: every corpus key through the protocol, as in the backend test; a timed run has no rows line and the declared types; a key with no program is a `refused` reply and the worker serves on; close, prepare, run again; another thread count is a fault; a file that does not exist is a fault with the engine's message |
| `tests/komira_cli.test.ts` | `--library komira` starts a Session with `--threads` and serves |
| `tests/cli.test.ts` | the same file as above, here so that `cli.ts` is covered on both libraries |

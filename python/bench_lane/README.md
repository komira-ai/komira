# The Python lane of the benchmark runner

The benchmark runner (`src/sql_shell/bench_runner`) times one corpus query on DuckDB and
on one arm. A lane adds arms that run in a worker process the runner starts.
This directory is the Python lane: a worker that runs the corpus queries on
**pandas**, **polars** or **komira's Python SDK**, the same queries as the
SQL of `src/bench_corpus` (TPC-H q1 to q22, h2o groupby q1 to q10 and join j1
to j5). The TPC-H queries are derived from TPC-H; not comparable to published
TPC-H results.

## Starting a worker

```
<python> -I python/bench_lane/lane_worker.py --library <pandas|polars|komira> --threads <N>
```

The runner starts it once with `--worker <binary>` and repeated
`--worker-arg <word>` flags, writes one line of JSON per request to its stdin
and reads one line per reply from its stdout (a `rows` reply with rows is
followed by one more line, the rows). One worker serves one library for one
whole run. The interpreter needs the library it is started for, and pyarrow
(the answer of every library is turned into an Arrow table, which gives the
declared types and the rows line). The protocol, in the order a run uses it:

| request | reply |
| --- | --- |
| `{"op":"prepare","threads":N,"memory_limit_bytes":B,"tables":[{"name":..,"path":..,"rows":..}]}` | `{"reply":"prepared","lane":"python","library":..,"version":..,"threads":..,"memory_limit":..,"compare":"values"\|"typed"}` |
| `{"op":"run","key":"tpch/q1","suite":..,"id":..,"sql":..,"materialize":bool}` | `{"reply":"rows","row_count":N,"types":[..]}`, then, only when `materialize` is true, the rows as one JSON array of objects; or `{"reply":"refused","construct":"<token>"}`; or `{"reply":"exec_fail","message":".."}` |
| `{"op":"close"}` | `{"reply":"closed"}` |

A request the worker cannot serve is answered `{"reply":"fault","message":".."}`
and the worker exits with status 1; the end of stdin ends it with status 0.
`prepare` may be sent again after `close`. A timed run (`materialize` false)
replies the row count and the types and renders no rows. The worker moves its
file descriptor 1 to stderr, so nothing a library prints reaches the runner.

## What each library is given

| library | threads | memory limit | `compare` |
| --- | --- | --- | --- |
| pandas | one: pandas computes on one thread, and the Parquet reader's pools are set to one | none | `values` |
| polars | `POLARS_MAX_THREADS` is set to `--threads` in the worker's own process before polars is imported; the reply reports the pool's size | none | `values` |
| komira | `Session(threads=N, memory_limit=B)`, the numbers of `prepare`; each table is the Parquet file its frame program reads | `memory_limit_bytes`, when given | `values` |

`prepare` reads no data. pandas, polars and komira read the columns a query
needs from the Parquet files inside each `run`, with every DECIMAL column cast
to float64 at the read, which is what `compare: values` declares: the runner
compares their decimals as floats and does not compare declared types. No
library reads the `sql` field of a `run` request.

A query is written once per library, in the library's own API: eager pandas
(`queries_pandas.py`), polars' lazy API over `scan_parquet`, collected
(`queries_polars.py`), and komira's polars-shaped lazy frame (`komira.pl`) over
`scan_parquet`, collected (`queries_komira.py`; where `komira.pl` has no verb a
program says the same with the operators it has). Each returns the SQL's columns, names and column order,
the SQL's row order when it has an ORDER BY, and its LIMIT. Dates stay dates,
counts and sums of integers are 64-bit integers, a sum over no rows is NULL.
A key the lane has no implementation for is `refused` with `no_query`.

A komira error is `refused` when the engine would not take the frame (the step
`parse`, `bind`, `optimize` or `lower`), named `<step>.<code>` in lower case
(`lower.lowering_window_unserved`), or when the frame refused a construct by
name without a step or code (`unsupported_operation`), and `exec_fail` when it
failed while running it (out of memory, a failed read).

## The tiny reference and the comparison policy

`//python/bench_lane:tiny_reference` is a build action that writes a
directory: tiny datasets of the corpus' shapes from a fixed seed
(`tiny_data.py`), as Parquet written by DuckDB, and `answers.json`, the answers
of the pinned `duckdb` wheel to every corpus query over them
(`tiny_reference.py` says the layout). Its output is also checked in, as
`tiny_reference/` (`:tiny_reference_golden`), for the TypeScript lane's tests,
whose closure may hold no Python rule; `:golden_test` holds the checked-in copy
to the action's output, and when the output changes the copy is replaced by
it. `answers.json` holds each query's text too: the h2o query text is under
the Mozilla Public License 2.0, as in src/bench_corpus. Every query answers at least one row and
no query with ORDER BY and LIMIT has a tie at its limit; the action fails
otherwise. `corpus_keys.py` holds `ORDER_KEYS`, the keys of each query's
top-level ORDER BY as `(column, descending, nulls_first)`, and the action holds
them to the text of the queries.

A worker's answer is equal to the reference's by the runner's rules
(`lane_compare.py`): the rows as a multiset, and in the ORDER BY's order when
the query has one (tied rows in any order); integers and text exact; floats
within max(1e-9 times the larger magnitude, 1e-6), NaN equal to NaN; for
`values`, decimals as floats; for `typed`, exact decimals and the declared
types too (a HUGEINT is DECIMAL(38,0)).

## The tests

Each test is a build target (`wheel_install_test`): the wheels are installed
into an empty prefix of the pinned CPython 3.13, as a user would install them,
and the test script runs there; the target exists only if it passed. They
start the worker as a child interpreter in isolated mode, as the runner does.

| target | what it proves |
| --- | --- |
| `:arrow_test` | the types of every Arrow type the contract names, and the refusal `result_type_unsupported` for any other (timestamp, list, decimal256, ...); a dictionary column decoded first; every value form (shortest round-trip floats, `NaN`, `Infinity`, decimals as exact text, dates as text, NULL); one array of objects in column order; duplicate column names refused; the ORDER BY keys read from a query's text, and `ORDER_KEYS` equal to them for every corpus query |
| `:compare_test` | the comparison policy accepts a multiset in any order, ties in any order and floats within tolerance, and refuses a wrong row, a wrong row count or column name, an order against the ORDER BY, an integer where a float is, NULL for NaN, a decimal off by a cent, and (typed) another declared type |
| `:protocol_test` | a line that is not JSON, a request that is not an object, an unknown op, a malformed `prepare`, other threads than started, a `run` before `prepare`, a missing key and a bad command line are faults with exit status 1; the end of input is status 0; an unknown key is `refused` `no_query`; `prepare` says what each library was given; a timed run replies the row count only and a materialized one one more line; `close` then `prepare` again works; a library that raises is `exec_fail` and the worker goes on; a run needs no `sql` text; komira refusals are named by step and code, and a frame's refusal with none is `unsupported_operation`; stdout holds replies only |
| `:komira_queries_test` | komira's programs in one process: exactly the corpus keys have one; the scan reads only the named columns under their new names and refuses an unregistered table; the calendar year is right on leap days and year ends; the country code is the first two characters when listed; a sum over no rows is NULL; a sum of all-NULL values is NULL while a count of the rows is not; a correlation is NULL with no pair, NaN for a constant column and 1 for equal ones; the two largest of a group are two rows with ties counted as rows and NULLs none; a key with no program is `no_query`; a frame's refusal is `refused` and a memory failure is raised; the frame refuses a decimal column's cast to float64 by name |
| `:answers_pandas_test`, `:answers_polars_test`, `:answers_komira_test` | the library's worker, driven through the protocol over the tiny reference, answers every corpus key equal to `answers.json` by the policy above; komira may refuse a frame (the cast of a decimal column to float64 and a regular expression in `str.contains` are refused by the frame today) or fail while running it (each printed: the engine's coverage, which the runner records as UNSUPPORTED or EXEC_FAIL); a wrong answer, and any refusal or failure of pandas or polars, fails |
| `:golden_test` | the checked-in `tiny_reference/` is the oracle's output, file for file and byte for byte; a missing, an extra and a changed file are each named |
| `:tiny_reference` | (an action, not a test) two runs write the same tree, every answer has a row, and no ORDER BY with LIMIT is tied at its limit |

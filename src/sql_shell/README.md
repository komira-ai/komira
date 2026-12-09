# `sql_shell`

The SQL shell's library: what the SQL process holds for one session
([docs/design/sql_frontend.md](https://github.com/komira-ai/komira/blob/main/docs/design/sql_frontend.md),
sections 2.1 and 2.4). SQL text is parsed, bound and encoded as plan bytes in this process, and
the plan bytes run in libkomira through its plan door, the same C call every frame uses. libkomira
never sees SQL text and holds no table name: each scan of a plan carries its own source.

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
| `shell` | `SqlShell`: a table catalog (`catalog`, sql's `SqlCatalog`), the footer reader the binder reads, and one context of libkomira. `register_parquet(name, path)` registers a file, a glob or a directory; `plan_bytes(sql)` is a statement's `ShellPlan`; `run_plan(plan)` runs one; `run(sql)` does both |
| `statement` | `plan_statement(sql, catalog, footers)`: one statement to a `ShellPlan` (its bytes, and whether they carry a write target), or its refusal |
| `refusal` | `ShellRefusal` (`step`, `message`, `position`) and the step names `STEP_PARSE`, `STEP_BIND`, `STEP_OPTIMIZE`, `STEP_LOWER`, `STEP_EXECUTE` |
| `_libkomira` | the one module that holds a foreign pointer: libkomira opened by path or by its file name from the loader's search path, its ABI version (1.8 or a later 1.x) and calls checked, a context made and freed, plan bytes run, and a refusal's step and message read |

## Refusals

Every refusal is a `ShellRefusal`, whose `message` is the text libkomira's SQL call gives today,
`<step>: <reason>`, with today's step names:

- `parse`: the tokenizer's or parser's message, then ` at line <L>, column <C>` (also in
  `position`);
- `bind`: the binder's message. Also at `bind`, because the plan door cannot run what they name:
  `STATEMENT_NOT_A_QUERY` for `CREATE TABLE AS` (word for word the engine's text),
  `COPY_PARTITION_BY_UNSERVED` for a `COPY` with `PARTITION_BY`, `COPY_CSV_OPTIONS_UNSERVED`
  for a `COPY` to CSV with options other than DuckDB's defaults, and the plan codec's
  `PLAN_WIRE_UNSUPPORTED_*` refusal for a plan it cannot carry (a FROM-less `SELECT`, whose
  relation is an in-memory row, is one). A `COPY` destination the engine refuses (a URL, CSV or
  JSON with lz4) is refused at `bind` by libkomira, with the engine's text;
- `optimize`, `lower`, `execute`: libkomira's message, unchanged.

A refusal that libkomira's message cannot be read for names `komira_plan_stream` and its status;
an Arrow stream that cannot be read is `RESULT_NOT_READ`. Opening the shell raises
`LIBKOMIRA_NOT_LOADED` (no library at the path), `LIBKOMIRA_VERSION_UNSUPPORTED` (not libkomira,
an older ABI, or a call missing) or `LIBKOMIRA_CONTEXT_NOT_CREATED` (the engine did not start).
No pointer type appears in the public surface.

## Examples

Every example below runs as a test when the package is built, against libkomira.

A CSV file written to Parquet, registered, and queried:

```mojo
from sql_shell import SqlShell
from std.testing import assert_equal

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
var plan = shell.plan_bytes("SELECT count(*) AS n FROM trips")
assert_equal(plan.writes, False)
var counted = shell.run_plan(plan)
assert_equal(counted.num_rows(), 1)
assert_equal(counted.value_i64(0, 0), 3)
```

Refusals, with today's steps and text:

```mojo
from sql_shell import COPY_PARTITION_BY_UNSERVED, STEP_BIND, STEP_PARSE, SqlShell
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
    _ = shell.run("COPY (SELECT * FROM read_csv('rides.csv')) TO 'by_zone' (FORMAT parquet, PARTITION_BY (zone))")
except e:
    step = e.step
    message = e.message
assert_equal(step, String(STEP_BIND))
assert_true(message.startswith("bind: " + String(COPY_PARTITION_BY_UNSERVED) + ": "))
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

var why = String("")
try:
    _ = plan_statement("SELECT 42", SqlCatalog(), ParquetFooters())
except e:
    assert_equal(e.step, String(STEP_BIND))
    why = e.message
assert_true(why.startswith("bind: PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY: "))

try:
    _ = SqlShell("no/such/libkomira.so")
except e:
    why = String(e)
assert_true(why.startswith(String(LIBKOMIRA_NOT_LOADED) + ": cannot open libkomira at no/such/libkomira.so: "))
```

## Tests

| test | what it proves |
|---|---|
| `test_corpus_slice` | the first 200 cases of the SQL conformance corpus, in byte order of `<corpus>/<case>`, run through the engine's `run_sql` in process and through the shell and the plan door, answer the same canonical text or are refused with the same text, and the shell's refusals are exactly the slice's lines of the corpus's `refusals.tsv` |
| `test_corpus_whole` | every case of the SQL conformance corpus runs through `run_sql` and through the shell and the plan door: the two answer the same canonical text (column types included) or refuse with the same text, and each path's line of the corpus's `refusals.tsv` and `differences.tsv` (its answer written as the corpus writes DuckDB's and compared with the committed one) is exactly the line the lists hold; the cases the shell does not yet answer as `run_sql` does are listed in `tests/corpus_gaps.tsv`, each with the shell's refusal word for word, and a gap that closes fails the test until its line is removed |
| `test_library` | the checks before libkomira is used (no file, not libkomira, a call missing, the ABI versions taken and refused, a context that does not start) and every way a plan door refusal is read, against komira's stand-in libraries |
| `test_shell` | queries, a `read_csv` relation and `COPY` files answer what `run_sql` answers and write the bytes it writes; refusals at `parse`, `bind` and `execute` are `run_sql`'s text; a removed file is refused and the shell runs on; a missing file is not registered |
| `test_statement` | SQL text to plan bytes with no library: a query, a `COPY`'s write target, and each refusal with its step and exact text |

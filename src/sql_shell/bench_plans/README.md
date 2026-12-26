# bench_plans

The stored plans of the benchmark corpus, and the two programs that make the data the plans are checked against. For each query of the corpus (`bench_corpus`: TPC-H q1 to q22 and the h2o queries) the SQL library binds and encodes the text as plan bytes, with no engine and no libkomira, over tables registered at placeholder paths (`bench_runner.placeholder_path`). The plan is written under a directory beside an index (`plans.tsv`); a query the SQL library refuses is listed in the index with the refusal instead of a plan. `bench_runner.StoredPlanArm` runs such a directory.

Test-only: no package. Its examples run as `tests/test_readme_examples.mojo`; each test there is the body of one block below.

| name | what it is |
|---|---|
| `PlannedQuery`, `plan_queries`, `write_plans`, `verify_plan_paths` | a corpus query as its plan and its index line; the planning of a list of queries over tables; the files of a directory of plans; the check that a plan holds placeholder paths and nothing of the machine that made it |
| `PlaceholderFooters`, `catalog_over` | the footer reader that answers for a placeholder path from the real file, and the catalog of tables registered at placeholders |
| `H2O_ROWS`, `H2O_GROUPS`, `H2O_SEED`, `h2o_bindings`, `tpch_bindings` | the tiny h2o data the writer generates, and the tables of the two datasets over a directory |
| `run_plan_writer`, `plan_writer_usage` | the plan writer program: the flags and the run |
| `h2o_answers_text`, `run_h2o_answers` | DuckDB's recorded answers to the h2o queries over the tiny h2o data, and the program that writes them |

## Example: plan queries, write the plans and check their paths

`plan_queries` plans each query over the tables at their placeholder paths and keeps a refused query as an entry with its refusal. `write_plans` writes `<suite>/<id>.plan` and `plans.tsv` (lines in byte order of the key) and never writes a directory twice. `verify_plan_paths` raises unless a plan holds the placeholder of each named table and none of the paths of the machine that made it. `PlaceholderFooters` answers the binder's footer reads for a placeholder from the real file and refuses every other path by name; `catalog_over` is the catalog that uses it.

```mojo
from std.os import makedirs
from std.pathlib import Path
from std.testing import assert_equal, assert_raises, assert_true
from bench_corpus import Query, find_query
from bench_data import generate_h2o_groupby_files, h2o_groupby_manifest
from bench_plans import PlaceholderFooters, catalog_over, plan_queries, verify_plan_paths, write_plans
from bench_runner import placeholder_path, tables_of
from runtime_paths import test_tmpdir

# Tiny h2o files in a scratch directory: 200 rows, 10 groups, seed 1.
var dir = test_tmpdir() + "/readme_plan_queries"
makedirs(dir, exist_ok=True)
_ = generate_h2o_groupby_files(dir + "/data", 200, 10, UInt64(1))
var tables = tables_of(h2o_groupby_manifest(200, 10, UInt64(1)), dir + "/data")

# The footers answer the placeholder of `x` from its file; the catalog holds it.
var footers = PlaceholderFooters(tables)
var catalog = catalog_over(tables, footers)
assert_true(catalog.has(String("x")))
with assert_raises(contains="a stored plan reads only its tables, and " + tables[0].path + " is not one"):
    _ = footers.footer_schema(tables[0].path)

# One query of the corpus and one the SQL library refuses.
var queries = List[Query]()
queries.append(find_query(String("h2o/q1")))
queries.append(Query(String("h2o"), String("bad"), String("h2o_groupby"), String("select no_such_column from x")))
var planned = plan_queries(queries, tables)
assert_equal(len(planned), 2)
assert_equal(planned[0].entry.key, String("h2o/q1"))
assert_true(len(planned[0].bytes) > 0)
assert_true(Bool(planned[1].entry.refusal))
assert_equal(len(planned[1].bytes), 0)

# The plan holds the placeholder of `x` and no path of this machine.
var read = List[String]()
read.append(String("x"))
var machine = List[String]()
machine.append(tables[0].path.copy())
verify_plan_paths(planned[0].bytes, read, machine)
var leaked = planned[0].bytes.copy()
for b in tables[0].path.as_bytes():
    leaked.append(b)
with assert_raises(contains="of the machine that made it"):
    verify_plan_paths(leaked, read, machine)

# The directory: the index in byte order of the key, the refused query with no plan file.
var plans = dir + "/plans"
write_plans(plans, planned^)
assert_true(Path(plans + "/h2o/q1.plan").exists())
assert_true(not Path(plans + "/h2o/bad.plan").exists())
var index = Path(plans + "/plans.tsv").read_text()
assert_true(index.startswith("h2o/bad\t"))
with assert_raises(contains="a directory of plans is made once"):
    write_plans(plans, plan_queries(queries, tables))
```

## Example: the tables of the datasets and the two programs

`h2o_bindings` and `tpch_bindings` name the tables of a dataset over a directory (the h2o data is `H2O_ROWS` rows, `H2O_GROUPS` groups, seed `H2O_SEED`). `run_plan_writer` (`bench_plan_writer --tpch-data DIR --out DIR`) writes the plans and the h2o files, and `run_h2o_answers` (`bench_h2o_answers --duckdb FILE --data-dir DIR --out FILE`) records the pinned DuckDB's answers to the h2o queries; both refuse a bad command line by name before they do anything. `h2o_answers_text` is the recording itself over an open DuckDB session, so it runs only where the pinned DuckDB does: `bench_plan_answers` holds its answers against the stored plans'.

```mojo
from std.pathlib import Path
from std.testing import assert_equal, assert_raises, assert_true
from bench_plans import (
    H2O_GROUPS,
    H2O_ROWS,
    H2O_SEED,
    h2o_bindings,
    plan_writer_usage,
    run_h2o_answers,
    run_plan_writer,
    tpch_bindings,
)
from runtime_paths import test_tmpdir

# The tables of the datasets over a directory.
assert_equal(H2O_ROWS, 20_000)
assert_equal(H2O_GROUPS, 100)
assert_equal(H2O_SEED, UInt64(1))
var groupby = h2o_bindings(String("data"), String("h2o_groupby"))
assert_equal(len(groupby), 1)
assert_equal(groupby[0].name, String("x"))
assert_equal(len(tpch_bindings(String("data"))), 8)
with assert_raises(contains="no h2o dataset nope"):
    _ = h2o_bindings(String("data"), String("nope"))

# The plan writer refuses a bad command line with the usage.
var bogus = List[String]()
bogus.append(String("--bogus"))
bogus.append(String("1"))
with assert_raises(contains="unknown flag --bogus\n" + plan_writer_usage()):
    _ = run_plan_writer(bogus)
with assert_raises(contains="--tpch-data and --out are required\n" + plan_writer_usage()):
    _ = run_plan_writer(List[String]())

# The answers program refuses a missing flag, and never replaces a file.
with assert_raises(contains="usage: bench_h2o_answers --duckdb FILE --data-dir DIR --out FILE"):
    _ = run_h2o_answers(List[String]())
var out = test_tmpdir() + "/readme_answers.txt"
Path(out).write_text(String("kept"))
var args = List[String]()
for word in ["--duckdb", "d", "--data-dir", "e", "--out", out]:
    args.append(String(word))
with assert_raises(contains=out + " exists; it is never overwritten"):
    _ = run_h2o_answers(args)
assert_equal(Path(out).read_text(), String("kept"))
```

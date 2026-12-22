"""The stored plans of the benchmark corpus, and the programs that make them.

For each query of the corpus (`bench_corpus`: TPC-H q1 to q22 and the h2o
queries) the SQL library binds and encodes the text as plan bytes, with no
engine and no libkomira, over tables registered at placeholder paths
(`bench_runner.placeholder_path`), and the plan is written under a directory
beside an index (`bench_runner.PLAN_INDEX_FILE`). A query the SQL library
refuses is listed in the index with the refusal text instead of a plan.
`bench_runner.StoredPlanArm` runs such a directory.

| name | what it is |
|---|---|
| `PlannedQuery`, `plan_queries`, `write_plans`, `verify_plan_paths` | a corpus query as its plan and its index line; the planning of a list of queries over tables; the files of a directory of plans; the check that a plan holds placeholder paths and nothing of the machine that made it |
| `PlaceholderFooters`, `catalog_over` | the footer reader that answers for a placeholder path from the real file, and the catalog of tables registered at placeholders |
| `H2O_ROWS`, `H2O_GROUPS`, `H2O_SEED`, `h2o_bindings`, `tpch_bindings` | the tiny h2o data the writer generates, and the tables of the two datasets over a directory |
| `run_plan_writer`, `plan_writer_usage` | the plan writer program: the flags and the run |
| `h2o_answers_text`, `run_h2o_answers` | DuckDB's recorded answers to the h2o queries over the tiny h2o data, and the program that writes them |
"""

from .answers import h2o_answers_text, run_h2o_answers
from .plan_corpus import (
    H2O_GROUPS,
    H2O_ROWS,
    H2O_SEED,
    PlaceholderFooters,
    PlannedQuery,
    catalog_over,
    h2o_bindings,
    plan_queries,
    tpch_bindings,
    verify_plan_paths,
    write_plans,
)
from .writer import plan_writer_usage, run_plan_writer

"""What a stored plan, the planner that makes it and the runner that runs it
agree on, with no engine and no SQL library behind it: the layout of a
directory of stored plans, the tables a plan reads, and the tables of the
benchmark datasets.

A directory of plans holds `plans.tsv`, the index (one line per query key), and
`<suite>/<id>.plan`, the plan bytes of each query the SQL library planned. A
plan holds each table at a placeholder path, and the runner writes the real
path over it. `bench_plans` writes such a directory, `bench_runner` runs one.

| name | what it is |
|---|---|
| `PlanIndexEntry`, `PLAN_INDEX_FILE`, `PLAN_FILE_SUFFIX`, `PLACEHOLDER_MIN_BYTES`, `format_plan_index`, `holds_placeholder`, `parse_plan_index`, `placeholder_path`, `placeholder_root`, `plan_file_of`, `padded_path`, `bind_plan_paths` | the layout of a directory of stored plans: its index, the placeholder path a plan holds for each table and the binding of real paths over them |
| `TableBinding`, `Scale`, `tables_of`, `scale_of`, `table_name_of` | a dataset manifest as named tables and a stated scale |
| `H2O_ROWS`, `H2O_GROUPS`, `H2O_SEED`, `h2o_bindings`, `tpch_bindings` | the tiny h2o data the plan writer generates, and the tables of the two datasets over a directory |
"""

from .bindings import H2O_GROUPS, H2O_ROWS, H2O_SEED, h2o_bindings, tpch_bindings
from .plan_paths import (
    PLACEHOLDER_MIN_BYTES,
    PLAN_FILE_SUFFIX,
    PLAN_INDEX_FILE,
    PlanIndexEntry,
    bind_plan_paths,
    format_plan_index,
    holds_placeholder,
    padded_path,
    parse_plan_index,
    placeholder_path,
    placeholder_root,
    plan_file_of,
)
from .tables import Scale, TableBinding, scale_of, table_name_of, tables_of

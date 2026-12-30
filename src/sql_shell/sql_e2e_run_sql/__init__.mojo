# sql_e2e_run_sql: the run_sql door of the end-to-end corpus (sql_e2e).
#
# Each case runs through `sql_result` over a `sql_run.SqlEngine` (SQL bound
# against the engine's own catalog, its plan run by sdk_exec's run_plan_with,
# with the resident twins registered from memory). An answer is held to DuckDB's by value and in row order and a
# refusal to refusals.tsv word for word (runner.mojo). It runs what no plan
# can carry to libkomira, rows held in memory: the cases the SQL shell does not
# answer yet (shell_gaps.tsv) and the capability scan_in_memory
# (capability.mojo). Every other case is sql_e2e_shell's. The library does not
# depend on the SQL shell, so it never gets libkomira's directory. Test-only;
# nothing ships.
from .capability import check_capability
from .runner import check_case, check_corpus_run_sql, open_session, sql_result

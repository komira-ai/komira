# sql_e2e_run_sql: the run_sql door of the end-to-end corpus (sql_e2e).
#
# Each case runs through `so.sql_result` over a `so.Session` (what libkomira's
# komira_sql_stream wraps: run_sql, with the resident twins registered from
# memory). An answer is held to DuckDB's by value and in row order and a
# refusal to refusals.tsv word for word (runner.mojo), for every case, the
# ones the SQL shell does not answer yet included. One capability's cases run
# as a test of their own (capability.mojo). The library does not depend on
# the SQL shell, so it never gets libkomira's directory; the same cases
# through the shell are sql_e2e_shell's. Test-only; nothing ships.
from .capability import check_capability
from .runner import check_case, check_corpus_run_sql, open_session

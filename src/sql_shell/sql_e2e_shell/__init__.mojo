# sql_e2e_shell: the SQL shell door of the end-to-end corpus (sql_e2e).
#
# Each case runs through `sql_shell.SqlShell`: the SQL library binds and
# encodes it, libkomira's plan door runs it. An answer is held to DuckDB's by
# value and in row order, a refusal to refusals.tsv word for word, and a case
# listed in shell_gaps.tsv to the refusal that list holds (runner.mojo). One
# capability's cases run as a test of their own (capability.mojo). The
# library links no engine: it reaches libkomira through `:sql_shell`'s
# `lib_dirs`. The gap cases' answers are held to DuckDB's by sql_e2e_run_sql.
# Test-only; nothing ships.
from .capability import check_capability
from .runner import (
    check_case_shell,
    check_corpus_shell,
    check_gap_case_shell,
    open_shell,
    with_tables,
)

# sql_e2e: what the two doors of komira's SQL surface share when it is held end
# to end to the pinned DuckDB.
#
# Each case of cases/ is one SELECT over komira_test_oracle's datasets or the
# package's regression tables (sql/regression_tables.sql). Its answer from
# DuckDB is a sql_oracle build action (BUCK). Its answer from komira comes
# through either of two doors, each a library of its own so that neither pulls
# in the other: the SQL shell (sql_e2e_shell: `sql_shell.SqlShell`, which binds
# and encodes the case and runs it through libkomira's plan door) and run_sql
# (sql_e2e_run_sql: `sql_run`'s `run_sql` over a `sql_run.SqlEngine`, the SQL
# bound in process and its plan run by sdk_exec's plan door). This library holds what needs neither: reading the
# corpus and its two lists (corpus.mojo), holding an answer to DuckDB's by
# value and in row order and a refusal to the list's text (compare.mojo), and
# the flags and staging of one capability's cases (capability.mojo). A case
# the shell does not answer yet is listed in shell_gaps.tsv with the shell's
# refusal; the shell's tests hold it to that text and run_sql's tests hold it
# to DuckDB's answer or to refusals.tsv. run_sql runs no other case of the
# corpus. Test-only; nothing ships.
from .capability import check_staging, flag_value, split_cases
from .compare import (
    E2eReport,
    compare_answer,
    gap_lines_for_no_case,
    has_resident_twin,
    judge_case,
)
from .corpus import (
    GAPS_FILE,
    REFUSALS_FILE,
    Corpus,
    Gap,
    Refusal,
    SqlCase,
    load_corpus,
    parse_gaps,
    parse_refusals,
    query_text,
    run_sql_steps,
)

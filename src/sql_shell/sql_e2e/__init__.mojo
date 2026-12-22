# sql_e2e: komira's SQL surface held end to end to the pinned DuckDB.
#
# Each case of cases/ is one SELECT over komira_test_oracle's datasets or the
# package's regression tables (sql/regression_tables.sql). Its answer from
# DuckDB is a sql_oracle build action (BUCK); its answer from
# komira is the SQL shell's (`sql_shell.SqlShell`: the SQL library binds and
# encodes the case, libkomira's plan door runs it). The two must be equal by
# value and in row order (runner.mojo), or komira must refuse the case with
# the text refusals.tsv lists for it (corpus.mojo). A case the shell does not
# answer yet is listed in shell_gaps.tsv with the shell's refusal, and still
# runs through `so.sql_result` (what libkomira's komira_sql_stream runs), held
# to DuckDB's answer or to refusals.tsv. One
# capability's cases also run as a test of their own, one per cell of the
# surface capability matrix (capability.mojo). Test-only; nothing ships.
from .capability import check_capability, flag_value, split_cases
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
from .runner import (
    Doors,
    E2eReport,
    check_case,
    check_case_shell,
    check_corpus,
    check_gap_case,
    compare_answer,
    has_resident_twin,
    open_doors,
    open_session,
    open_shell,
)

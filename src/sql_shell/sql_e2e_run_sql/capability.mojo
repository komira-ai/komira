# =============================================================================
# sql_e2e_run_sql/capability.mojo -- one capability's cases through run_sql.
# =============================================================================
#
# The test_sql_scan_in_memory test of BUCK, whose cases read tables registered
# from memory, which no plan carries to libkomira: the staging of the cases is checked (sql_e2e/capability.mojo),
# then each case is run through run_sql (`check_corpus_run_sql`). No refusal
# list is staged, so a case komira refuses is a problem, and every case must be
# answered and equal DuckDB's answer. The other capabilities run through the
# SQL shell (sql_e2e_shell/capability.mojo).
# =============================================================================

from sql_e2e import Corpus, check_staging
from sql_run.sql_run import SqlEngine

from .runner import check_corpus_run_sql


def check_capability(
    mut session: SqlEngine, corpus: Corpus, capability: String, want: List[String]
) -> List[String]:
    """Every problem of running the cases `want` of `capability` through
    `session`, each line naming the capability: the staging problems
    (`check_staging`) and every problem check_corpus_run_sql reports. No
    problem means each named case was answered and equal to DuckDB's
    answer."""
    var problems = check_staging(corpus, capability, want)
    var report = check_corpus_run_sql(session, corpus)
    for p in report.problems:
        problems.append(capability + ": " + p)
    return problems^

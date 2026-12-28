# =============================================================================
# sql_e2e_run_sql/capability.mojo -- one capability's cases through run_sql.
# =============================================================================
#
# The test_sql_<capability> tests of BUCK, the ones the surface capability
# matrix names: the staging of the cases is checked (sql_e2e/capability.mojo),
# then each case is run through run_sql (`check_corpus_run_sql`). No refusal
# list is staged, so a case komira refuses is a problem, and every case must be
# answered and equal DuckDB's answer. The same cases through the SQL shell are
# sql_e2e_shell's test_sql_<capability>_shell.
# =============================================================================

from so import Session

from sql_e2e import Corpus, check_staging

from .runner import check_corpus_run_sql


def check_capability(
    mut session: Session, corpus: Corpus, capability: String, want: List[String]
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

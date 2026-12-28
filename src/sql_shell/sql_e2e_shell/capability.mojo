# =============================================================================
# sql_e2e_shell/capability.mojo -- one capability's cases through the shell.
# =============================================================================
#
# The test_sql_<capability>_shell tests of BUCK: the staging of the cases is
# checked (sql_e2e/capability.mojo), then each case is run through the shell
# (`check_corpus_shell`). A case the shell answers must equal DuckDB's answer;
# a case the shell does not answer yet (shell_gaps.tsv) must be refused with
# the text that list holds. No refusal list is staged, so a case komira
# refuses is a problem. The same cases through run_sql are
# sql_e2e_run_sql's test_sql_<capability>.
# =============================================================================

from sql_shell import SqlShell

from sql_e2e import Corpus, check_staging

from .runner import check_corpus_shell


def check_capability(
    mut shell: SqlShell, corpus: Corpus, capability: String, want: List[String]
) -> List[String]:
    """Every problem of running the cases `want` of `capability` through
    `shell`, each line naming the capability: the staging problems
    (`check_staging`) and every problem check_corpus_shell reports. No problem
    means each named case was answered and equal to DuckDB's answer, or was a
    gap refused as listed."""
    var problems = check_staging(corpus, capability, want)
    var report = check_corpus_shell(shell, corpus, False)
    for p in report.problems:
        problems.append(capability + ": " + p)
    return problems^

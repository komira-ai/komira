# =============================================================================
# corpus_runner -- the SQL conformance corpus run through the SQL shell
# =============================================================================
#
# The runner of src/tests/conformance/komira_sql_conformance through the SQL
# shell: corpus.mojo reads a corpus directory and the lists, run.mojo runs a
# corpus's cases on a `SqlShell` and writes each answer as the corpus writes
# DuckDB's, and judge.mojo holds each outcome to the lists and states the
# problems and the changes to the lists. Test-only: the welded tests of
# //src/sql_shell:corpus_runner run it.
"""The SQL conformance corpus run through the SQL shell, each case held to
DuckDB's committed answer or to its line in the corpus's lists."""

from .corpus import (
    CaseText,
    Corpus,
    CorpusTable,
    SqlCase,
    parse_case,
    parse_list,
    read_corpus,
)
from .judge import (
    DIFFERENCES,
    GAPS,
    OUTCOME_ANSWERED,
    OUTCOME_DIFFERS,
    OUTCOME_FAILED,
    OUTCOME_REFUSED,
    REFUSALS,
    Change,
    Lists,
    Outcome,
    Report,
    assert_held,
    judge,
    lines_of_no_case,
    stray_lines,
)
from .run import answer_outcome, run_corpus

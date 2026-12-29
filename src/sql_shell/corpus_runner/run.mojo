# =============================================================================
# corpus_runner/run.mojo -- a corpus run through the SQL shell
# =============================================================================
#
# `run_corpus` runs every case of one corpus on a new `SqlShell`, the
# corpus's tables registered first: each case's query is bound and encoded
# in this process and run through libkomira's plan door, as `komira-sql`
# runs a statement. Its answer is written as the corpus writes DuckDB's
# (komira_corpus_answer's `answer_text`, the TypeScript runner's spelling,
# its rows sorted for `-- order: rows`) and compared with the committed one
# (`answer_difference`, the line differences.tsv holds); a refusal is its
# message. `judge` then holds the outcome to the lists. Every case runs, so
# one wrong answer is one problem.
#
# Every `ShellRefusal` is a refusal, held by its whole message, whatever its
# `step` field holds: libkomira names no step number for some of its own
# refusals (its plan decoder's, `decode: ...`), so the field cannot tell a
# refusal from anything else. An answer the corpus spelling cannot write is
# a failed run: a problem that changes no list.
# =============================================================================

from arrow.table import Table
from komira_corpus_answer import answer_difference, answer_text
from sql_shell import SqlShell

from .corpus import Corpus, SqlCase
from .judge import Lists, Outcome, Report, judge, lines_of_no_case


def answer_outcome(table: Table, sql_case: SqlCase) -> Outcome:
    """The answer `table` of `sql_case` as an outcome: answered when written
    as the corpus writes DuckDB's it equals the committed answer, else how it
    differs; a failed run when it cannot be written so."""
    var got: String
    try:
        got = answer_text(table, sql_case.rows_order)
    except e:
        return Outcome.failed("the answer cannot be written: " + String(e))
    var difference = answer_difference(got, sql_case.answer)
    if difference:
        return Outcome.differs(difference.value())
    return Outcome.answered()


def _case_outcome(mut shell: SqlShell, sql_case: SqlCase) -> Outcome:
    var table: Table
    try:
        table = shell.run(sql_case.query)
    except refusal:
        return Outcome.refused(refusal.message)
    return answer_outcome(table, sql_case)


def run_corpus(corpus: Corpus, lists: Lists, mut report: Report, workers: Int = 0) raises:
    """Run every case of `corpus`, in its order, on a new shell whose engine
    runs `workers` workers (0 for the host's own count), its tables
    registered first, and hold each to `lists`, into `report`. A line of the
    lists naming a case of this corpus that it does not hold is a problem
    too. A table that cannot be registered is one problem, and then no case
    of the corpus runs.

    Raises:
        The shell's error when libkomira cannot be opened or its context not
        made (`SqlShell`): no case of any corpus could run.
    """
    var shell = SqlShell(workers=workers)
    for t in corpus.tables:
        try:
            shell.register_parquet(t.name, t.file)
        except e:
            report.problems.append(
                corpus.name + ": the table " + t.name + " cannot be registered, so no case of the corpus ran: "
                + String(e)
            )
            return
    lines_of_no_case(corpus, lists, report)
    for c in corpus.cases:
        judge(report, corpus.name + "/" + c.name, _case_outcome(shell, c), lists)

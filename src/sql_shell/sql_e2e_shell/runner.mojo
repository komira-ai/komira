# =============================================================================
# sql_e2e_shell/runner.mojo -- each case run through the SQL shell.
# =============================================================================
#
# A case's SELECT runs through the SQL shell (`sql_shell.SqlShell`): bound and
# encoded in this process by the SQL library, then run through libkomira's
# plan door, over the tables registered on the shell. Its answer is held to
# DuckDB's by value and in row order (sql_e2e/compare.mojo), or its refusal to
# refusals.tsv word for word.
#
# The shell does not answer every case yet. Each case it refuses is listed in
# shell_gaps.tsv with the text of its refusal, and is held to that text: the
# shell must refuse it with exactly that. A listed case the shell answers, one
# it refuses with other text, and a refusal the list does not hold are
# problems, as is a gap line naming no case (when the whole corpus is run).
# That case's answer is held to DuckDB's through run_sql by sql_e2e_run_sql.
#
# Every problem names its case and is reported, not only the first.
# =============================================================================

from std.os import listdir

from arrow.table import Table
from sql_shell import SqlShell

from sql_e2e import (
    GAPS_FILE,
    Corpus,
    E2eReport,
    SqlCase,
    gap_lines_for_no_case,
    has_resident_twin,
    judge_case,
    query_text,
)


def open_shell(tables_dir: String) raises -> SqlShell:
    """A shell on the libkomira the build made, over the tables of
    `tables_dir` (`with_tables`)."""
    return with_tables(SqlShell(), tables_dir)


def with_tables(var shell: SqlShell, tables_dir: String) raises -> SqlShell:
    """`shell` with every `<table>.parquet` of `tables_dir` registered as
    `<table>` (`SqlShell.register_parquet`), and each table with a resident
    twin (`has_resident_twin`) registered a second time as `<table>_mem`: its
    rows read through the shell and added to its catalog from memory. Raises
    when the directory holds no Parquet file."""
    var registered = 0
    for entry in listdir(tables_dir):
        var f = String(entry)
        if f.endswith(".parquet") and f.byte_length() > 8:
            var name = String(f[byte = 0 : f.byte_length() - 8])
            shell.register_parquet(name, tables_dir + "/" + f)
            registered += 1
            if has_resident_twin(name):
                var rows = Table()
                try:
                    rows = shell.run("SELECT * FROM " + name)
                except refusal:
                    raise Error("sql_e2e: the rows of " + name + " cannot be read: " + refusal.message)
                shell.catalog.add_in_memory(name + "_mem", rows^)
    if registered == 0:
        raise Error("sql_e2e: no .parquet table in " + tables_dir)
    return shell^


def _shell_refusal(mut shell: SqlShell, sql_case: SqlCase, mut table: Table) -> Optional[String]:
    """The shell's refusal of `sql_case`, or None when it answered (the
    answer is put in `table`)."""
    try:
        table = shell.run(query_text(sql_case.sql))
    except refusal:
        return refusal.message
    return None


def check_case_shell(mut shell: SqlShell, sql_case: SqlCase, listed: Optional[String]) -> Optional[String]:
    """The problem of one case run through the shell, or None when the shell
    answers it as DuckDB does (`listed` None) or refuses it with exactly
    `listed`."""
    var table = Table()
    var refusal = _shell_refusal(shell, sql_case, table)
    if refusal:
        return judge_case(sql_case, False, Table(), refusal.value(), listed)
    return judge_case(sql_case, True, table^, String(), listed)


def check_gap_case_shell(mut shell: SqlShell, sql_case: SqlCase, gap: String) -> Optional[String]:
    """The problem of one case the gap list names, or None when the shell
    refuses it with exactly `gap`."""
    var table = Table()
    var refusal = _shell_refusal(shell, sql_case, table)
    if not refusal:
        return (
            sql_case.name + ": listed in " + String(GAPS_FILE) + " as refused by the shell (" + gap
            + "), but the shell answered"
        )
    if refusal.value() != gap:
        return (
            sql_case.name + ": the shell refused with \"" + refusal.value() + "\", " + String(GAPS_FILE)
            + " lists \"" + gap + "\""
        )
    return None


def check_corpus_shell(mut shell: SqlShell, corpus: Corpus, whole: Bool = True) -> E2eReport:
    """Every case of `corpus` run through `shell`, after the corpus's own
    problems: a case the gap list names must be refused with its text
    (`check_gap_case_shell`, counted in `gaps`), any other answered as DuckDB
    does or refused as refusals.tsv lists. With `whole`, a gap line that names
    no case is a problem; one capability's run stages only its own cases and
    leaves those lines alone."""
    var report = E2eReport()
    for p in corpus.problems:
        report.problems.append(p)
    if whole:
        for p in gap_lines_for_no_case(corpus):
            report.problems.append(p)
    for c in corpus.cases:
        var listed = corpus.refusal_of(c.name)
        var gap = corpus.gap_of(c.name)
        var problem: Optional[String]
        if gap:
            problem = check_gap_case_shell(shell, c, gap.value())
            report.gaps += 1
        else:
            problem = check_case_shell(shell, c, listed)
        if problem:
            report.problems.append(problem.value())
        elif not gap:
            if listed:
                report.refused += 1
            else:
                report.answered += 1
    return report^

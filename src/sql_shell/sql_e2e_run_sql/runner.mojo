# =============================================================================
# sql_e2e_run_sql/runner.mojo -- each case run through run_sql.
# =============================================================================
#
# A case's SELECT runs through `so.sql_result` on a `so.Session` (what
# libkomira's komira_sql_stream wraps: run_sql over the session's tables, the
# resident twins registered from memory). Its answer is held to DuckDB's by
# value and in row order (sql_e2e/compare.mojo), or its refusal to
# refusals.tsv word for word. The cases the SQL shell answers are held to
# DuckDB there (sql_e2e_shell); of the whole corpus only the shell's gaps
# (shell_gaps.tsv) run here, because a plan cannot carry the in-memory rows
# they read.
#
# Every problem names its case and is reported, not only the first.
# =============================================================================

from std.os import listdir

from arrow.table import Table
from so import Session, register_arrow, register_parquet, sql_result

from sql_e2e import Corpus, E2eReport, SqlCase, has_resident_twin, judge_case, query_text


def open_session(tables_dir: String) raises -> Session:
    """A session with every `<table>.parquet` of `tables_dir` registered as
    `<table>`, and each table with a resident twin (`has_resident_twin`)
    registered a second time as `<table>_mem`: its rows read from the file
    through the session and registered with `register_arrow`, the table a
    host's Arrow stream becomes. Raises when the directory holds no Parquet
    file."""
    var session = Session()
    var registered = 0
    for entry in listdir(tables_dir):
        var f = String(entry)
        if f.endswith(".parquet") and f.byte_length() > 8:
            var name = String(f[byte = 0 : f.byte_length() - 8])
            register_parquet(session, name, tables_dir + "/" + f)
            registered += 1
            if has_resident_twin(name):
                var rows = sql_result(session, "SELECT * FROM " + name)
                register_arrow(
                    session,
                    name + "_mem",
                    Table.from_chunks(rows.take_batches(), rows.take_schema()),
                )
    if registered == 0:
        raise Error("sql_e2e: no .parquet table in " + tables_dir)
    return session^


def check_case(mut session: Session, sql_case: SqlCase, listed: Optional[String]) -> Optional[String]:
    """The problem of one case run through `so.sql_result`, or None when
    komira answers it as DuckDB does (`listed` None) or refuses it with
    exactly `listed`."""
    var refusal = String()
    var table = Table()
    var answered = False
    try:
        var answer = sql_result(session, query_text(sql_case.sql))
        table = Table.from_chunks(answer.take_batches(), answer.take_schema())
        answered = True
    except e:
        refusal = String(e)
    return judge_case(sql_case, answered, table^, refusal, listed)


def check_corpus_run_sql(mut session: Session, corpus: Corpus, gaps_only: Bool = False) -> E2eReport:
    """Every case of `corpus` run through `session`, after the corpus's own
    problems: answered as DuckDB does, or refused as refusals.tsv lists. With
    `gaps_only`, only the cases its gap list names."""
    var report = E2eReport()
    for p in corpus.problems:
        report.problems.append(p)
    for c in corpus.cases:
        if gaps_only and not corpus.gap_of(c.name):
            continue
        var listed = corpus.refusal_of(c.name)
        var problem = check_case(session, c, listed)
        if problem:
            report.problems.append(problem.value())
        elif listed:
            report.refused += 1
        else:
            report.answered += 1
    return report^

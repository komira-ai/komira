# =============================================================================
# sql_e2e_run_sql/runner.mojo -- each case run through run_sql.
# =============================================================================
#
# A case's SELECT runs through `sql_result` on a `sql_run.SqlEngine`: the SQL
# is bound against the engine's own catalog (sql_run) and its plan is run by
# sdk_exec's run_plan_with, the resident twins registered from memory. Its
# answer is held to DuckDB's by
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
from sdk_exec.arrow_result import ArrowResult, arrow_result
from sql_run.sql_run import SqlEngine, register_parquet, run_sql

from sql_e2e import Corpus, E2eReport, SqlCase, has_resident_twin, judge_case, query_text


def sql_result(mut sql: SqlEngine, text: String) raises -> ArrowResult:
    """The answer of the statement `text` run on `sql`, every batch checked to
    cross the Arrow C Stream Interface whole (`arrow_result`).

    Raises:
        Error `<step>: <reason>` when the run refuses, `<step>` being the step
        that refused (`parse`, `bind`, `optimize`, `lower` or `execute`) and
        `<reason>` its own message, followed by ` at line <L>, column <C>` for
        a refusal of the parse step; and `arrow_result`'s error when a column
        cannot cross the stream.
    """
    var outcome = run_sql(sql, text)
    if outcome.refusal:
        ref refusal = outcome.refusal.value()
        var reason = refusal.reason.copy()
        if sql.parse_position:
            reason += " at " + String(sql.parse_position.value())
        raise Error(refusal.step + ": " + reason)
    return arrow_result(outcome^)


def open_session(tables_dir: String) raises -> SqlEngine:
    """An engine with every `<table>.parquet` of `tables_dir` registered as
    `<table>`, and each table with a resident twin (`has_resident_twin`)
    registered a second time as `<table>_mem`: its rows read from the file
    through the engine and added to its catalog with `add_in_memory`, the table a
    host's Arrow stream becomes. Raises when the directory holds no Parquet
    file."""
    var session = SqlEngine()
    var registered = 0
    for entry in listdir(tables_dir):
        var f = String(entry)
        if f.endswith(".parquet") and f.byte_length() > 8:
            var name = String(f[byte = 0 : f.byte_length() - 8])
            register_parquet(session, name, tables_dir + "/" + f)
            registered += 1
            if has_resident_twin(name):
                var rows = sql_result(session, "SELECT * FROM " + name)
                session.catalog.add_in_memory(
                    name + "_mem",
                    Table.from_chunks(rows.take_batches(), rows.take_schema()),
                )
    if registered == 0:
        raise Error("sql_e2e: no .parquet table in " + tables_dir)
    return session^


def check_case(mut session: SqlEngine, sql_case: SqlCase, listed: Optional[String]) -> Optional[String]:
    """The problem of one case run through `sql_result`, or None when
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


def check_corpus_run_sql(mut session: SqlEngine, corpus: Corpus, gaps_only: Bool = False) -> E2eReport:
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

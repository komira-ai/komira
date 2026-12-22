# =============================================================================
# sql_e2e/runner.mojo -- each case run through komira, held to DuckDB.
# =============================================================================
#
# A case's SELECT runs through the SQL shell (`sql_shell.SqlShell`): bound and
# encoded in this process by the SQL library, then run through libkomira's
# plan door, over the tables registered on the shell. Its answer is held to
# DuckDB's BY VALUE and IN ROW ORDER: rendered with komira_plan_harness's
# render_table, DuckDB's TSV read under that schema with duckdb_tsv_canon, the
# two compared with compare_canon under CanonPolicy.total(). Every case's
# outermost ORDER BY is total (it orders by a unique key, or by every column),
# so row order is part of the claim. A refusal is held to refusals.tsv word
# for word.
#
# The shell does not answer every case yet. Each case it refuses, with the
# text shell_gaps.tsv lists for it, is held to that text, and still runs
# through `so.sql_result` (what libkomira's komira_sql_stream wraps: run_sql
# over a `so.Session`, the resident twins registered from memory) and is held
# there to DuckDB's answer or to refusals.tsv, so every case keeps its DuckDB
# check. A listed case the shell answers, one it refuses with other text, and
# a refusal the list does not hold are problems, as is a gap line naming no
# case (when the whole corpus is run).
#
# Every problem names its case and is reported, not only the first; one wrong
# answer is one problem.
# =============================================================================

from std.os import listdir

from arrow.table import Table
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_table,
)
from so import Session, register_arrow, register_parquet, sql_result
from sql_shell import SqlShell

from .corpus import GAPS_FILE, Corpus, SqlCase, query_text


struct E2eReport(Movable):
    """What a run did: cases answered and equal to DuckDB, cases refused as
    listed, how many of those the shell does not answer (its gaps), and every
    problem, one line each, naming its case."""

    var answered: Int
    var refused: Int
    var gaps: Int
    var problems: List[String]

    def __init__(out self):
        self.answered = 0
        self.refused = 0
        self.gaps = 0
        self.problems = List[String]()


def has_resident_twin(name: String) -> Bool:
    """Whether the table `name` is also registered from memory, as
    `<name>_mem`: lj_customer and lj_orders, the LEFT JOIN pair of
    sql/regression_tables.sql. sql/tables.sql names the same twins for
    DuckDB, as views of the same files."""
    return name == "lj_customer" or name == "lj_orders"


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


def open_shell(tables_dir: String) raises -> SqlShell:
    """A shell with every `<table>.parquet` of `tables_dir` registered as
    `<table>` (`SqlShell.register_parquet`), and each table with a resident
    twin (`has_resident_twin`) registered a second time as `<table>_mem`: its
    rows read through the shell and added to its catalog from memory. Raises
    when the directory holds no Parquet file."""
    var shell = SqlShell()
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


struct Doors(Movable):
    """The two ways a case is run over the same tables: the SQL shell, and
    `so.sql_result` on a session."""

    var shell: SqlShell
    var session: Session

    def __init__(out self, var shell: SqlShell, var session: Session):
        self.shell = shell^
        self.session = session^


def open_doors(tables_dir: String) raises -> Doors:
    """The shell (`open_shell`) and the session (`open_session`) over the
    tables of `tables_dir`."""
    return Doors(open_shell(tables_dir), open_session(tables_dir))


def compare_answer(var result: Table, answer_tsv: String) -> String:
    """"" when `result` equals DuckDB's answer by value and in row order,
    else what differs (or why DuckDB's answer does not read under the
    result's schema)."""
    try:
        var actual = render_table(result, CanonPolicy.total())
        var expected = duckdb_tsv_canon(parse_duckdb_tsv(answer_tsv), actual)
        var report = compare_canon(expected, actual)
        if not report.ok():
            return String(report)
        return String()
    except e:
        return String(e)


def _judge(
    sql_case: SqlCase,
    answered: Bool,
    var table: Table,
    refusal: String,
    listed: Optional[String],
) -> Optional[String]:
    """The problem of one case run, given its answer `table` or its
    `refusal`, or None when it is answered as DuckDB does (`listed` None) or
    refused with exactly `listed`."""
    if answered:
        if listed:
            return sql_case.name + ": listed as refused (" + listed.value() + "), but komira answered"
        var diff = compare_answer(table^, sql_case.answer)
        if diff.byte_length() > 0:
            return sql_case.name + ": komira's answer differs from DuckDB's: " + diff
        return None
    if not listed:
        return sql_case.name + ": refused, and not listed in refusals.tsv: " + refusal
    if refusal != listed.value():
        return sql_case.name + ": refused with \"" + refusal + "\", refusals.tsv lists \"" + listed.value() + "\""
    return None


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
    return _judge(sql_case, answered, table^, refusal, listed)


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
        return _judge(sql_case, False, Table(), refusal.value(), listed)
    return _judge(sql_case, True, table^, String(), listed)


def check_gap_case(
    mut doors: Doors, sql_case: SqlCase, gap: String, listed: Optional[String]
) -> List[String]:
    """The problems of one case the gap list names: the shell must refuse it
    with exactly `gap`, and `so.sql_result` must answer it as DuckDB does or
    refuse it with exactly `listed`."""
    var problems = List[String]()
    var table = Table()
    var refusal = _shell_refusal(doors.shell, sql_case, table)
    if not refusal:
        problems.append(
            sql_case.name + ": listed in " + String(GAPS_FILE) + " as refused by the shell (" + gap + "), but the shell answered"
        )
    elif refusal.value() != gap:
        problems.append(
            sql_case.name + ": the shell refused with \"" + refusal.value() + "\", " + String(GAPS_FILE)
            + " lists \"" + gap + "\""
        )
    var old = check_case(doors.session, sql_case, listed)
    if old:
        problems.append(old.value())
    return problems^


def check_corpus(mut doors: Doors, corpus: Corpus, whole: Bool = True) -> E2eReport:
    """Every case of `corpus` run on `doors`, after the corpus's own
    problems: through the shell, or, for a case the gap list names, through
    both doors (`check_gap_case`). With `whole`, a gap line that names no case
    is a problem; one capability's run stages only its own cases and leaves
    those lines alone."""
    var report = E2eReport()
    for p in corpus.problems:
        report.problems.append(p)
    if whole:
        for g in corpus.gaps:
            var named = False
            for c in corpus.cases:
                if c.name == g.name:
                    named = True
            if not named:
                report.problems.append(
                    String(GAPS_FILE) + " line " + String(g.line) + ": " + g.name + ": a shell gap for no case"
                )
    for c in corpus.cases:
        var listed = corpus.refusal_of(c.name)
        var gap = corpus.gap_of(c.name)
        var problems = List[String]()
        if gap:
            problems = check_gap_case(doors, c, gap.value(), listed)
            report.gaps += 1
        else:
            var problem = check_case_shell(doors.shell, c, listed)
            if problem:
                problems.append(problem.value())
        for p in problems:
            report.problems.append(p)
        if len(problems) > 0:
            continue
        if listed:
            report.refused += 1
        else:
            report.answered += 1
    return report^

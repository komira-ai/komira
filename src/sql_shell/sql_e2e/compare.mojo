# =============================================================================
# sql_e2e/compare.mojo -- one case's answer held to DuckDB's, and the report.
# =============================================================================
#
# What the two doors share (sql_e2e_shell/runner.mojo, sql_e2e_run_sql/runner.mojo)
# and which needs no engine and no shell: komira's answer held to DuckDB's BY
# VALUE and IN ROW ORDER (rendered with komira_plan_harness's render_table,
# DuckDB's TSV read under that schema with duckdb_tsv_canon, the two compared
# with compare_canon under CanonPolicy.total(); every case's outermost ORDER BY
# is total, so row order is part of the claim), a refusal held to the text the
# list holds for it word for word, the report of a run, and the gap lines that
# name no case.
#
# Every problem names its case and is reported, not only the first; one wrong
# answer is one problem.
# =============================================================================

from arrow.table import Table
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_table,
)

from .corpus import GAPS_FILE, Corpus, SqlCase


struct E2eReport(Movable):
    """What a run did: cases answered and equal to DuckDB, cases refused as
    listed, how many cases the shell does not answer (its gaps: only the shell
    door counts them) and every problem, one line each, naming its case."""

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


def judge_case(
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


def gap_lines_for_no_case(corpus: Corpus) -> List[String]:
    """A problem for each gap line of `corpus` that names no case. A run of
    the whole corpus reports them; one capability's run stages only its own
    cases and leaves those lines alone."""
    var problems = List[String]()
    for g in corpus.gaps:
        var named = False
        for c in corpus.cases:
            if c.name == g.name:
                named = True
        if not named:
            problems.append(
                String(GAPS_FILE) + " line " + String(g.line) + ": " + g.name + ": a shell gap for no case"
            )
    return problems^

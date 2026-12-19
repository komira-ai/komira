# =============================================================================
# The corpus runner's run: cases through the shell and libkomira's plan door
# =============================================================================
#
# `run_corpus` over a small corpus this test writes in its scratch directory:
# its table T, three rows written as Parquet by the shell's own COPY, and
# cases over it. Each case runs on a `SqlShell` (bind and encode in this
# process, then libkomira's plan door, found on the loader's search path the
# build gives the test), its answer is written as the corpus writes DuckDB's
# and held to its committed text or to the lists. `answer_outcome` is also
# run on its own, on Tables built here.
#
# What each test proves:
#   * test_each_case_is_held_to_its_answer_or_its_line: over one shell, a
#     case answered as committed (query order), one answered as committed
#     only once its rows are sorted (`-- order: rows`), a listed refusal and a
#     listed difference are each held, in name order.
#   * test_cases_no_list_holds_are_problems_with_the_lines_to_add: the same
#     corpus with lists that hold none of its cases: the refusal and the
#     difference each give the line to add, word for word as the shell refused
#     and as the answers differ; a list line naming a case the corpus does not
#     hold is a problem with its line to remove, reported before the cases
#     run, and a line of another corpus is left to `stray_lines`.
#   * test_a_table_that_cannot_be_registered_stops_its_corpus: a table whose
#     file does not exist is one problem naming the corpus and the table, and
#     no case of the corpus runs.
#   * test_an_answer_the_corpus_spelling_cannot_write_is_a_failed_run: a
#     column of a type no answer holds is a failed run naming the column and
#     its type, never a difference; an answer equal to the committed text is
#     answered, and one that is not differs by the corpus's difference line.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field
from arrow.table import Table
from corpus_runner import (
    OUTCOME_ANSWERED,
    OUTCOME_DIFFERS,
    OUTCOME_FAILED,
    Corpus,
    CorpusTable,
    Lists,
    Report,
    SqlCase,
    answer_outcome,
    read_corpus,
    run_corpus,
)
from komira_plan_harness.fixtures import BatchBuilder, all_valid, fixed_column, ints
from runtime_paths import test_tmpdir
from sql_shell import SqlShell

comptime _WORKERS = 2
comptime _DIFFERENCE = 'line 4: got "3", want "4"'


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _assert_lines(got: List[String], want: List[String]) raises:
    var shown = String("")
    for line in got:
        shown += "\n  " + line
    assert_equal(len(got), len(want), "the lines are:" + shown)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _changes(report: Report) -> List[String]:
    var out = List[String]()
    for c in report.changes:
        out.append(String(c))
    return out^


def _corpus_dir(name: String) raises -> String:
    """The corpus `c` in the new scratch directory `name`: `cases/` with its
    four cases and `tables/T.parquet`, three rows (k, s) written by the
    shell. Each test writes its own."""
    var root = test_tmpdir() + "/" + name
    makedirs(root + "/cases")
    makedirs(root + "/tables")
    _write(root + "/T.csv", "k,s\n1,a\n2,b\n3,c\n")
    var shell = SqlShell(workers=_WORKERS)
    _ = shell.run(
        "COPY (SELECT * FROM read_csv('" + root + "/T.csv')) TO '" + root + "/tables/T.parquet'"
    )
    var cases = root + "/cases/"
    # Answered as committed, in the query's order.
    _write(cases + "a_ordered.sql", "-- order: query\n-- every row in k order\nSELECT k, s FROM T ORDER BY k\n")
    _write(cases + "a_ordered.tsv", "k\ts\n1\ta\n2\tb\n3\tc\n")
    # Answered in the reverse order; committed sorted, as DuckDB's runner sorts.
    _write(cases + "b_rows.sql", "-- order: rows\nSELECT s FROM T ORDER BY s DESC\n")
    _write(cases + "b_rows.tsv", "s\na\nb\nc\n")
    # Refused at bind: no column nope.
    _write(cases + "c_refused.sql", "-- order: query\nSELECT nope FROM T\n")
    _write(cases + "c_refused.tsv", "nope\n")
    # Committed with a wrong last row.
    _write(cases + "d_differs.sql", "-- order: query\nSELECT k FROM T ORDER BY k\n")
    _write(cases + "d_differs.tsv", "k\n1\n2\n4\n")
    _write(cases + "tables.sql", "CREATE TABLE T (k BIGINT, s VARCHAR);\n")
    return root^


def _refusal_text(root: String) raises -> String:
    """What the shell refuses c_refused with, read from a shell of its own."""
    var shell = SqlShell(workers=_WORKERS)
    shell.register_parquet("T", root + "/tables/T.parquet")
    try:
        _ = shell.run("SELECT nope FROM T")
    except e:
        return e.message
    raise Error("SELECT nope FROM T was answered")


def test_each_case_is_held_to_its_answer_or_its_line() raises:
    var root = _corpus_dir("held")
    var refused = _refusal_text(root)
    assert_true(refused.startswith("bind: "), refused)
    var lists = Lists()
    lists.refusals["c/c_refused"] = refused
    lists.differences["c/d_differs"] = String(_DIFFERENCE)
    var report = Report()
    run_corpus(read_corpus("c", root + "/cases", root + "/tables"), lists, report, _WORKERS)
    _assert_lines(report.problems, List[String]())
    _assert_lines(report.answered, ["c/a_ordered", "c/b_rows"])
    _assert_lines(report.refused, ["c/c_refused"])
    _assert_lines(report.differs, ["c/d_differs"])
    _assert_lines(_changes(report), List[String]())


def test_cases_no_list_holds_are_problems_with_the_lines_to_add() raises:
    var root = _corpus_dir("unlisted")
    var refused = _refusal_text(root)
    var lists = Lists()
    lists.refusals["c/gone"] = String("parse: no")
    lists.differences["other/x"] = String(_DIFFERENCE)
    var report = Report()
    run_corpus(read_corpus("c", root + "/cases", root + "/tables"), lists, report, _WORKERS)
    _assert_lines(report.answered, ["c/a_ordered", "c/b_rows"])
    _assert_lines(
        report.problems,
        [
            "c/gone: listed in refusals.tsv, and the corpus has no such case",
            "c/c_refused: refused: " + refused + "; no list holds it",
            "c/d_differs: the answer differs from DuckDB's: " + _DIFFERENCE + "; no list holds it",
        ],
    )
    _assert_lines(
        _changes(report),
        [
            "refusals.tsv: - c/gone\tparse: no",
            "refusals.tsv: + c/c_refused\t" + refused,
            "differences.tsv: + c/d_differs\t" + _DIFFERENCE,
        ],
    )


def test_a_table_that_cannot_be_registered_stops_its_corpus() raises:
    var root = _corpus_dir("unregistered")
    var corpus = Corpus(
        "c",
        [SqlCase("a", False, "SELECT k FROM T ORDER BY k", "k\n1\n2\n3\n")],
        [
            CorpusTable("T", root + "/tables/T.parquet"),
            CorpusTable("U", root + "/tables/no_such_file.parquet"),
        ],
    )
    var report = Report()
    run_corpus(corpus, Lists(), report, _WORKERS)
    assert_equal(len(report.problems), 1)
    var head = "c: the table U cannot be registered, so no case of the corpus ran: "
    assert_true(report.problems[0].startswith(head), report.problems[0])
    assert_true(
        "no_such_file.parquet" in report.problems[0], "the problem names the file: " + report.problems[0]
    )
    _assert_lines(report.answered, List[String]())
    _assert_lines(_changes(report), List[String]())


def test_an_answer_the_corpus_spelling_cannot_write_is_a_failed_run() raises:
    var bb = BatchBuilder()
    var halves: List[UInt64] = [0x3C00]
    bb.add(Field("h", ArrowType.FLOAT16, True), fixed_column(ArrowType.FLOAT16, 2, halves, all_valid(1)))
    var table = Table.from_batch(bb.build())
    var failed = answer_outcome(table, SqlCase("h", False, "SELECT h", "h\n1.0\n"))
    assert_equal(failed.kind, OUTCOME_FAILED)
    assert_equal(
        failed.text,
        'the answer cannot be written: column "h": no spelling for the Arrow type float16',
    )
    var ints_bb = BatchBuilder()
    ints_bb.add(Field("k", ArrowType.INT64, True), fixed_column(ArrowType.INT64, 8, ints([1]), all_valid(1)))
    var k = Table.from_batch(ints_bb.build())
    var answered = answer_outcome(k, SqlCase("k", False, "SELECT k", "k\n1\n"))
    assert_equal(answered.kind, OUTCOME_ANSWERED)
    assert_equal(answered.text, "")
    var differs = answer_outcome(k, SqlCase("k", False, "SELECT k", "k\n2\n"))
    assert_equal(differs.kind, OUTCOME_DIFFERS)
    assert_equal(differs.text, 'line 2: got "1", want "2"')


def main() raises:
    var suite = TestSuite()
    suite.test[test_each_case_is_held_to_its_answer_or_its_line]()
    suite.test[test_cases_no_list_holds_are_problems_with_the_lines_to_add]()
    suite.test[test_a_table_that_cannot_be_registered_stops_its_corpus]()
    suite.test[test_an_answer_the_corpus_spelling_cannot_write_is_a_failed_run]()
    suite^.run()

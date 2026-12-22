# =============================================================================
# The whole SQL conformance corpus through the shell, held to its answers
# =============================================================================
#
# Every case of src/tests/conformance/komira_sql_conformance through the SQL
# shell's path alone: a `SqlShell` per corpus with the corpus's tables (the
# Parquet the pinned DuckDB wrote) registered, each case bound and encoded in
# this process and run through libkomira's plan door, its answer written as
# the corpus writes DuckDB's (komira_corpus_answer) and compared with the
# committed `<case>.tsv` byte for byte, header included.
#
# A case is held to exactly one of: DuckDB's answer; its line in the corpus's
# refusals.tsv (the shell's refusal word for word); its line in the corpus's
# differences.tsv (how its answer differs); or, for a case the shell's gap
# list names (src/sql_shell/tests/corpus_gaps.tsv: the cases the shell does
# not yet answer as the engine's run_sql does, for which the corpus's lists
# hold run_sql's outcome), the shell's refusal in that list. The lists are
# read as committed, never written: a failure names every problem and ends
# with the lines to add to or remove from them.
#
# What the test proves:
#   * test_every_case_answers_as_duckdb_or_as_the_lists_say: every case of
#     every corpus answers as DuckDB, or is refused or differs exactly as the
#     lists say, or is refused as the gap list says; no line of the three
#     lists names a case or a corpus that is not there; every corpus the
#     corpus package builds tables for ran (their number is the build's,
#     `SQL_CORPORA`), every case it read was held once, and every gap was
#     met; and the run holds cases answered as DuckDB, refused and
#     differing. Catches a wrong answer, a new or changed refusal or
#     difference, a fixed case still listed, a closed gap still listed, and a
#     corpus or case left out of the run.
from std.os import listdir
from std.sys.defines import get_defined_int
from std.testing import TestSuite, assert_equal, assert_true

from corpus_runner import (
    DIFFERENCES,
    GAPS,
    REFUSALS,
    Lists,
    Report,
    assert_held,
    parse_list,
    read_corpus,
    run_corpus,
    stray_lines,
)
from runtime_paths import data_path, read_data

comptime _WORKERS = 2
comptime _CORPORA = get_defined_int["SQL_CORPORA"]()


def _corpora() raises -> List[String]:
    """The corpora staged under `cases/`, in byte order."""
    var out = List[String]()
    for entry in listdir(data_path("cases")):
        out.append(String(entry))
    sort(out)
    return out^


def test_every_case_answers_as_duckdb_or_as_the_lists_say() raises:
    var lists = Lists(
        parse_list(REFUSALS, read_data(REFUSALS)),
        parse_list(DIFFERENCES, read_data(DIFFERENCES)),
        parse_list(GAPS, read_data(GAPS)),
    )
    var corpora = _corpora()
    var report = Report()
    var cases = 0
    for c in corpora:
        var corpus = read_corpus(c, data_path("cases/" + c), data_path("tables/" + c))
        cases += len(corpus.cases)
        run_corpus(corpus, lists, report, _WORKERS)
    stray_lines(lists, corpora, report)
    assert_held(report)
    assert_equal(len(corpora), _CORPORA)
    assert_equal(
        len(report.answered) + len(report.refused) + len(report.differs) + len(report.gaps), cases
    )
    assert_equal(len(report.gaps), len(lists.gaps))
    assert_true(len(report.answered) > 0, "no case answered as DuckDB")
    assert_true(len(report.refused) > 0, "no case refused")
    assert_true(len(report.differs) > 0, "no case answered otherwise than DuckDB")


def main() raises:
    var suite = TestSuite()
    suite.test[test_every_case_answers_as_duckdb_or_as_the_lists_say]()
    suite^.run()

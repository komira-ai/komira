# The corpus reader, the two lists and the judgement of a run, which need neither
# door: each breach must be reported, named, word for word.
#
# Catches: a refusal list that accepts a line with no step, an empty reason, a
# case it names twice or a name with no case; a reader that pairs a case with
# no answer or an answer with no case, or reads a file that is not `.sql` as a
# case; a comment or blank line kept in a case's query; a gap list that accepts
# a line with no refusal, a case it names twice or a name with no case; a
# refusal not listed, listed but answered, or worded otherwise taken for a
# pass; a gap line naming no case missed; and a resident twin named for a
# table that has none.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.table import Table
from sql_e2e import (
    Corpus,
    Gap,
    Refusal,
    SqlCase,
    gap_lines_for_no_case,
    has_resident_twin,
    judge_case,
    load_corpus,
    parse_gaps,
    parse_refusals,
    query_text,
    run_sql_steps,
)

comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def test_query_text_drops_comment_and_blank_lines() raises:
    assert_equal(query_text("-- a\n\nSELECT 1\n-- b\nFROM t\n"), "SELECT 1 FROM t")


def test_the_steps_of_run_sql() raises:
    var steps = run_sql_steps()
    assert_equal(len(steps), 5)
    assert_equal(steps[0], "parse")
    assert_equal(steps[4], "execute")


def test_a_refusal_is_held_to_the_list_word_for_word() raises:
    var refused = SqlCase("x", _NO_TABLE, "n\n")
    var message = String("bind: a reason")
    # Refused as listed.
    assert_false(Bool(judge_case(refused, False, Table(), message, message)))
    # Refused and not listed.
    var unlisted = judge_case(refused, False, Table(), message, None)
    assert_true(Bool(unlisted))
    assert_equal(unlisted.value(), "x: refused, and not listed in refusals.tsv: " + message)
    # Refused with other words than the list's.
    var other = judge_case(refused, False, Table(), message, String("bind: another reason"))
    assert_true(Bool(other))
    assert_equal(
        other.value(),
        "x: refused with \"" + message + "\", refusals.tsv lists \"bind: another reason\"",
    )
    # Listed, but answered.
    var answered = judge_case(refused, True, Table(), String(), message)
    assert_true(Bool(answered))
    assert_equal(answered.value(), "x: listed as refused (bind: a reason), but komira answered")


def test_the_refusal_list_is_checked() raises:
    var cases: List[String] = ["a", "b"]
    var refusals = List[Refusal]()
    var problems = List[String]()
    parse_refusals(
        "# comment\n\na\tlower: LOWERING_JOIN_UNSERVED: a reason\na\tbind: again\nb\n"
        + "b\tplan: no such step\nb\tbind: \nzz\tparse: a reason\nb\ta\tb\n",
        cases,
        refusals,
        problems,
    )
    assert_equal(len(refusals), 1)
    assert_equal(refusals[0].name, "a")
    assert_equal(refusals[0].message, "lower: LOWERING_JOIN_UNSERVED: a reason")
    assert_equal(len(problems), 6)
    assert_equal(problems[0], "a: listed in refusals.tsv twice")
    assert_equal(problems[1], "refusals.tsv line 5: not <case> TAB <step>: <reason>")
    assert_equal(
        problems[2],
        "refusals.tsv line 6: the refusal does not start with a step of run_sql and its reason: plan: no such step",
    )
    assert_equal(
        problems[3],
        "refusals.tsv line 7: the refusal does not start with a step of run_sql and its reason: bind: ",
    )
    assert_equal(problems[4], "zz: a refusal for no case")
    assert_equal(problems[5], "refusals.tsv line 9: not <case> TAB <step>: <reason>")


def test_the_corpus_pairs_cases_and_answers() raises:
    # BUCK stages tests/data/tree at tree/: case a with its answer and a
    # refusal, case b with no answer, answer c with no case and a refusal for
    # c, and cases/notes.txt, which is no case.
    var corpus = load_corpus(String("tree"))
    assert_equal(len(corpus.cases), 1)
    assert_equal(corpus.cases[0].name, "a")
    assert_equal(corpus.cases[0].answer, "n\n1\n")
    assert_equal(query_text(corpus.cases[0].sql), "SELECT 1 AS n ORDER BY n ASC NULLS LAST")
    assert_equal(corpus.refusal_of("a").value(), "bind: a listed reason")
    assert_false(Bool(corpus.refusal_of("b")))
    assert_equal(len(corpus.problems), 3)
    assert_equal(corpus.problems[0], "b: a case with no DuckDB answer")
    assert_equal(corpus.problems[1], "c: a DuckDB answer with no case")
    assert_equal(corpus.problems[2], "c: a refusal for no case")


def test_a_missing_root_is_an_empty_corpus() raises:
    var corpus = load_corpus(String("tree/absent"))
    assert_equal(len(corpus.cases), 0)
    assert_equal(len(corpus.problems), 0)


def test_the_gap_list_is_checked() raises:
    var gaps = List[Gap]()
    var problems = List[String]()
    parse_gaps(
        "# comment\n\na\tbind: a reason\na\tbind: again\nb\nc\t\n\tbind: no case\nd\tx\ty\ne\tdecode: another\n",
        gaps,
        problems,
    )
    assert_equal(len(gaps), 2)
    assert_equal(gaps[0].name, "a")
    assert_equal(gaps[0].message, "bind: a reason")
    assert_equal(gaps[0].line, 3)
    assert_equal(gaps[1].name, "e")
    assert_equal(gaps[1].message, "decode: another")
    assert_equal(gaps[1].line, 9)
    assert_equal(len(problems), 5)
    assert_equal(problems[0], "a: listed in shell_gaps.tsv twice")
    assert_equal(problems[1], "shell_gaps.tsv line 5: not <case> TAB <refusal>")
    assert_equal(problems[2], "shell_gaps.tsv line 6: not <case> TAB <refusal>")
    assert_equal(problems[3], "shell_gaps.tsv line 7: not <case> TAB <refusal>")
    assert_equal(problems[4], "shell_gaps.tsv line 8: not <case> TAB <refusal>")


def test_the_corpus_reads_its_shell_gaps() raises:
    # tests/data/tree/shell_gaps.tsv lists case a.
    var corpus = load_corpus(String("tree"))
    assert_equal(len(corpus.gaps), 1)
    assert_equal(corpus.gap_of("a").value(), "bind: a shell reason")
    assert_false(Bool(corpus.gap_of("b")))
    var absent = load_corpus(String("tree/absent"))
    assert_equal(len(absent.gaps), 0)


def test_a_gap_line_for_no_case_is_a_problem() raises:
    var corpus = Corpus()
    corpus.cases.append(SqlCase("one", "SELECT 1 AS n\n", "n\n1\n"))
    corpus.gaps.append(Gap("one", "bind: a reason", 4))
    assert_equal(len(gap_lines_for_no_case(corpus)), 0)
    corpus.gaps.append(Gap("missing", "bind: a reason", 9))
    var problems = gap_lines_for_no_case(corpus)
    assert_equal(len(problems), 1)
    assert_equal(problems[0], "shell_gaps.tsv line 9: missing: a shell gap for no case")


def test_only_the_left_join_pair_has_resident_twins() raises:
    assert_true(has_resident_twin(String("lj_customer")))
    assert_true(has_resident_twin(String("lj_orders")))
    assert_false(has_resident_twin(String("nulls")))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

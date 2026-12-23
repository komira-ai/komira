# =============================================================================
# The corpus runner's reader: a case, a corpus directory and a list
# =============================================================================
#
# `parse_case`, `read_corpus` and `parse_list` over texts and directories
# this test writes in its scratch directory. Nothing here runs a query.
#
# What each test proves:
#   * test_a_case_names_its_row_order_and_its_query_is_its_other_lines_joined:
#     the first line `-- order: query` or `-- order: rows` names the order;
#     every comment line and blank line is dropped and the others are trimmed
#     and joined with one space; `--` inside a literal is the query's.
#   * test_a_case_with_no_order_line_or_no_query_is_refused_by_name: a first
#     line that is not exactly an order line (a trailing space included), and
#     a case of comment lines only, are refused naming the case.
#   * test_a_corpus_is_its_cases_in_name_order_and_its_tables: the cases come
#     in byte order with their committed answers, `tables.sql` is no case,
#     and each `<table>.parquet` is a table by its file name.
#   * test_every_misplaced_file_of_a_corpus_is_refused_in_one_error: another
#     file, a case with no answer, an answer with no case and a tables
#     directory with no Parquet file are refused together, one line each; a
#     corpus with no case is refused naming its directory.
#   * test_a_list_is_its_case_lines_with_comments_aside: an empty list, `#`
#     comment lines, and a text that holds a TAB of its own.
#   * test_every_malformed_list_line_is_refused_in_one_error: a last line with
#     no LF, a case listed twice, a line with no TAB, an empty text, a key
#     that is not `<corpus>/<case>` and an empty line are refused together,
#     each by its line number.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from corpus_runner import parse_case, parse_list, read_corpus
from runtime_paths import test_tmpdir


def _dir(name: String, files: List[String]) raises -> String:
    """A new directory `name` in the scratch directory holding `files`,
    given as name then text, pair by pair."""
    var dir = test_tmpdir() + "/" + name
    makedirs(dir)
    var i = 0
    while i + 1 < len(files):
        with open(dir + "/" + files[i], "w") as f:
            f.write(files[i + 1])
        i += 2
    return dir


def _case_refusal(name: String, text: String) -> String:
    try:
        _ = parse_case(name, text)
    except e:
        return String(e)
    return String("nothing was refused")


def _corpus_refusal(name: String, cases_dir: String, tables_dir: String) -> String:
    try:
        _ = read_corpus(name, cases_dir, tables_dir)
    except e:
        return String(e)
    return String("nothing was refused")


def _list_refusal(file: String, text: String) -> String:
    try:
        _ = parse_list(file, text)
    except e:
        return String(e)
    return String("nothing was refused")


def test_a_case_names_its_row_order_and_its_query_is_its_other_lines_joined() raises:
    var a = parse_case(
        "c/a",
        "-- order: query\n-- a comment\nSELECT k\n  FROM t   \n\n  -- indented\nORDER BY k\n",
    )
    assert_false(a.rows_order)
    assert_equal(a.query, "SELECT k FROM t ORDER BY k")
    var b = parse_case("c/b", "-- order: rows\nSELECT 1")
    assert_true(b.rows_order)
    assert_equal(b.query, "SELECT 1")
    var literal = parse_case("c/l", "-- order: rows\nSELECT 'x -- y' AS s\n")
    assert_equal(literal.query, "SELECT 'x -- y' AS s")


def test_a_case_with_no_order_line_or_no_query_is_refused_by_name() raises:
    var no_order = 'c/a: the first line must be "-- order: query" or "-- order: rows"'
    assert_equal(_case_refusal("c/a", "SELECT 1\n"), no_order)
    assert_equal(_case_refusal("c/a", "-- order: rows \nSELECT 1\n"), no_order)
    assert_equal(_case_refusal("c/a", ""), no_order)
    assert_equal(
        _case_refusal("c/b", "-- order: query\n-- only comments\n\n"),
        "c/b: no query after the comment lines",
    )


def test_a_corpus_is_its_cases_in_name_order_and_its_tables() raises:
    var cases = _dir(
        "order_cases",
        [
            "b.sql", "-- order: rows\nSELECT 2\n",
            "b.tsv", "2\n2\n",
            "a.sql", "-- order: query\nSELECT 1\n",
            "a.tsv", "1\n1\n",
            "tables.sql", "CREATE TABLE T (k BIGINT);\n",
        ],
    )
    var tables = _dir("order_tables", ["U.parquet", "", "T.parquet", ""])
    var corpus = read_corpus("c", cases, tables)
    assert_equal(corpus.name, "c")
    assert_equal(len(corpus.cases), 2)
    assert_equal(corpus.cases[0].name, "a")
    assert_false(corpus.cases[0].rows_order)
    assert_equal(corpus.cases[0].query, "SELECT 1")
    assert_equal(corpus.cases[0].answer, "1\n1\n")
    assert_equal(corpus.cases[1].name, "b")
    assert_true(corpus.cases[1].rows_order)
    assert_equal(corpus.cases[1].query, "SELECT 2")
    assert_equal(corpus.cases[1].answer, "2\n2\n")
    assert_equal(len(corpus.tables), 2)
    assert_equal(corpus.tables[0].name, "T")
    assert_equal(corpus.tables[0].file, tables + "/T.parquet")
    assert_equal(corpus.tables[1].name, "U")
    assert_equal(corpus.tables[1].file, tables + "/U.parquet")


def test_every_misplaced_file_of_a_corpus_is_refused_in_one_error() raises:
    var cases = _dir(
        "misplaced_cases",
        ["a.sql", "-- order: rows\nSELECT 1\n", "b.tsv", "x\n", "notes.txt", ""],
    )
    var tables = _dir("misplaced_tables", ["readme.md", ""])
    assert_equal(
        _corpus_refusal("c", cases, tables),
        "c/notes.txt: not a case (<case>.sql), an answer (<case>.tsv) or tables.sql\n"
        + "c/a: a case with no answer (a.tsv)\n"
        + "c/b: an answer with no case (b.sql)\n"
        + "c: no <table>.parquet in "
        + tables,
    )
    var none = _dir("no_cases", ["tables.sql", ""])
    var one_table = _dir("one_table", ["T.parquet", ""])
    assert_equal(_corpus_refusal("c", none, one_table), "c: no case in " + none)


def test_a_list_is_its_case_lines_with_comments_aside() raises:
    assert_equal(len(parse_list("refusals.tsv", "")), 0)
    var listed = parse_list(
        "refusals.tsv", "# a comment\nc/a\tparse: no\n# another\nc2/b_1\tbind: x\ty\n"
    )
    assert_equal(len(listed), 2)
    var keys = List[String]()
    for entry in listed.items():
        keys.append(entry.key)
    assert_equal(keys[0], "c/a")
    assert_equal(keys[1], "c2/b_1")
    assert_equal(listed["c/a"], "parse: no")
    assert_equal(listed["c2/b_1"], "bind: x\ty")


def test_every_malformed_list_line_is_refused_in_one_error() raises:
    assert_equal(
        _list_refusal("differences.tsv", "c/a\tx\nc/a\ty\nno tab\nc/b\t\nc a\tx\n\nc/z\tz"),
        "differences.tsv: the last line does not end in LF\n"
        + "differences.tsv line 2: c/a is listed twice\n"
        + 'differences.tsv line 3: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'differences.tsv line 4: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'differences.tsv line 5: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'differences.tsv line 6: not "<corpus>/<case>" TAB a non-empty text',
    )
    assert_equal(
        _list_refusal("refusals.tsv", "/a\tx\nc/\tx\nc/a/b\tx\nc/a-b\tx\n"),
        'refusals.tsv line 1: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'refusals.tsv line 2: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'refusals.tsv line 3: not "<corpus>/<case>" TAB a non-empty text\n'
        + 'refusals.tsv line 4: not "<corpus>/<case>" TAB a non-empty text',
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_case_names_its_row_order_and_its_query_is_its_other_lines_joined]()
    suite.test[test_a_case_with_no_order_line_or_no_query_is_refused_by_name]()
    suite.test[test_a_corpus_is_its_cases_in_name_order_and_its_tables]()
    suite.test[test_every_misplaced_file_of_a_corpus_is_refused_in_one_error]()
    suite.test[test_a_list_is_its_case_lines_with_comments_aside]()
    suite.test[test_every_malformed_list_line_is_refused_in_one_error]()
    suite^.run()

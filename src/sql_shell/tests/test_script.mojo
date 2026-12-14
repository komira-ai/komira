# =============================================================================
# SQL text split into statements, each with where it starts
# =============================================================================
#
# Covers `sql_shell.script`: `split_script` and `ScriptStatement.parser_text`,
# with no library.
#
# What each test proves:
#   * test_statements_split_at_semicolons: three statements on two lines
#     split at their `;`, each keeping its text and the line and column it
#     starts at; empty statements (`;;`) are dropped.
#   * test_a_semicolon_inside_quotes_or_comments_does_not_split: a `;` inside
#     a string (with a doubled quote), a quoted name, a `--` comment and a
#     `/* */` comment does not end a statement.
#   * test_the_rest_after_the_last_semicolon: text after the last `;` is the
#     rest, blank when it holds only blanks and comments, and
#     `all_statements` runs it last only when it is not blank; an unclosed
#     string, quoted name or block comment stays in the rest and is not
#     blank, even with no word before it.
#   * test_parser_text_places_the_statement: the parser text puts the
#     statement's first character at its line and column, counting
#     characters, not bytes, after a non-ASCII text.
#   * test_parser_text_blanks_block_comments: a `/* */` comment reaches the
#     parser as one space a character with its newlines kept, so what follows
#     keeps its line and column; `/*` inside a string, a quoted name or a
#     `--` comment is left as written; an unclosed comment is blanked to the
#     end.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from sql_shell import split_script


def test_statements_split_at_semicolons() raises:
    var split = split_script("SELECT 1 AS a; SELECT 2 AS b;\n  SELECT 3 AS c;;")
    assert_equal(len(split.statements), 3)
    assert_equal(split.statements[0].text, "SELECT 1 AS a")
    assert_equal(split.statements[0].start.line, 1)
    assert_equal(split.statements[0].start.column, 1)
    assert_equal(split.statements[1].text, " SELECT 2 AS b")
    assert_equal(split.statements[1].start.column, 15)
    assert_equal(split.statements[2].text, "\n  SELECT 3 AS c")
    assert_equal(split.statements[2].start.line, 1)
    assert_equal(split.statements[2].start.column, 30)
    assert_true(split.rest_is_blank)


def test_a_semicolon_inside_quotes_or_comments_does_not_split() raises:
    var text = String(
        "SELECT 'a;b''c;' AS \"x;y\" -- not; here\nFROM t /* nor; here */ WHERE k = 1; SELECT 2"
    )
    var split = split_script(text)
    assert_equal(len(split.statements), 1)
    assert_equal(
        split.statements[0].text,
        "SELECT 'a;b''c;' AS \"x;y\" -- not; here\nFROM t /* nor; here */ WHERE k = 1",
    )
    assert_equal(split.rest.text, " SELECT 2")
    assert_false(split.rest_is_blank)


def test_the_rest_after_the_last_semicolon() raises:
    var blank = split_script("SELECT 1;  -- a comment\n /* and; another */ \n")
    assert_equal(len(blank.statements), 1)
    assert_true(blank.rest_is_blank)
    assert_equal(len(blank.all_statements()), 1)

    var unfinished = split_script("SELECT 1; SELECT\n  2")
    assert_false(unfinished.rest_is_blank)
    var all = unfinished.all_statements()
    assert_equal(len(all), 2)
    assert_equal(all[1].text, " SELECT\n  2")
    assert_equal(all[1].start.column, 10)

    var open_string = split_script("SELECT 'it; goes on")
    assert_equal(len(open_string.statements), 0)
    assert_equal(open_string.rest.text, "SELECT 'it; goes on")
    var open_comment = split_script("SELECT 1 /* ; ")
    assert_equal(len(open_comment.statements), 0)
    assert_false(open_comment.rest_is_blank)
    var open_block = split_script("SELECT 1; /* a note\n")
    assert_equal(len(open_block.statements), 1)
    assert_false(open_block.rest_is_blank)
    assert_false(split_script("'").rest_is_blank)
    assert_false(split_script('"').rest_is_blank)
    assert_true(split_script("/* closed */").rest_is_blank)
    assert_true(split_script("").rest_is_blank)
    assert_true(split_script("-- only ; a comment").rest_is_blank)


def _spaces(n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += " "
    return out^


def test_parser_text_places_the_statement() raises:
    var split = split_script("SELECT 'é';\nSELECT 'ü'; SELECT 3")
    assert_equal(split.statements[1].text, "\nSELECT 'ü'")
    assert_equal(split.statements[1].start.line, 1)
    assert_equal(split.statements[1].start.column, 12)
    assert_equal(split.statements[1].parser_text(), _spaces(11) + "\nSELECT 'ü'")
    assert_equal(split.rest.start.line, 2)
    assert_equal(split.rest.start.column, 12)
    assert_equal(split.rest.parser_text(), "\n" + _spaces(11) + " SELECT 3")


def test_parser_text_blanks_block_comments() raises:
    var split = split_script("/* a né\n over */ SELECT 1 /**/ AS x; SELECT '/*' AS \"/*\" -- /*\n; SELECT 2 /* open")
    assert_equal(split.statements[0].parser_text(), _spaces(7) + "\n" + _spaces(8) + " SELECT 1 " + _spaces(4) + " AS x")
    assert_equal(split.statements[1].text, " SELECT '/*' AS \"/*\" -- /*\n")
    assert_equal(split.statements[1].start.line, 2)
    assert_equal(split.statements[1].start.column, 29)
    assert_equal(split.statements[1].parser_text(), "\n" + _spaces(28) + " SELECT '/*' AS \"/*\" -- /*\n")
    assert_equal(split.rest.parser_text(), "\n\n" + _spaces(1) + " SELECT 2 " + _spaces(7))


def main() raises:
    var suite = TestSuite()
    suite.test[test_statements_split_at_semicolons]()
    suite.test[test_a_semicolon_inside_quotes_or_comments_does_not_split]()
    suite.test[test_the_rest_after_the_last_semicolon]()
    suite.test[test_parser_text_blanks_block_comments]()
    suite.test[test_parser_text_places_the_statement]()
    suite^.run()

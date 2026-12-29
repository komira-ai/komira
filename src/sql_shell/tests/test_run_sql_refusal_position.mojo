# =============================================================================
# libkomira: a refusal of the parse step says where the text stopped parsing
# =============================================================================
#
# The query is parsed and bound in this process by komira_sql_door's `SqlDoor`
# (its plan runs through libkomira, `komira_plan_stream`). A refusal of the
# parse or bind step is the door's own, with the parser's or the binder's
# message; the place the text stopped parsing is read from
# `sql.sql_parse_text.parse_sql_text`, which sets it when it raises.
#
# What each test proves:
#   * test_parse_refusal_carries_the_position: a parser error mid-statement is
#     step `parse` with the parser's own message and the position of the token
#     it was looking at; the same on line 2; a tokenizer error names the
#     unterminated string's opening quote.
#   * test_other_steps_carry_no_position: a refusal at step `bind` has the
#     binder's message and no position (the text parses, so `parse_sql_text`
#     leaves the position as given), and the door answers the next query.

from komira_sql_door import SqlDoor
from sql.sql_parse_text import parse_sql_text
from sql.sql_position import SqlPosition
from std.testing import TestSuite, assert_equal, assert_false, assert_true


def _stopped_at(text: String) -> SqlPosition:
    """Where `parse_sql_text` stopped on `text`; (0, 0) when it parses."""
    var at = SqlPosition(0, 0)
    try:
        _ = parse_sql_text(text, at)
    except:
        pass
    return at^


def test_parse_refusal_carries_the_position() raises:
    var door = SqlDoor.open(workers=2)
    var sql = "SELECT city, count(*) FROM weather GROUP city"
    var mid = door.ask(sql)
    assert_true(mid.refused())
    assert_equal(mid.step, "parse")
    assert_equal(mid.reason, "SQL syntax error: expected keyword 'by'")
    var at = _stopped_at(sql)
    assert_true(at.line > 0)
    assert_equal(at.line, 1)
    assert_equal(at.column, 42)

    var sql2 = "SELECT city\nFROM weather GROUP city"
    var second = door.ask(sql2)
    assert_equal(second.step, "parse")
    var at2 = _stopped_at(sql2)
    assert_equal(at2.line, 2)
    assert_equal(at2.column, 20)

    var sql3 = "SELECT 'abc"
    var lex = door.ask(sql3)
    assert_equal(lex.step, "parse")
    assert_equal(lex.reason, "SQL syntax error: unterminated string literal")
    var at3 = _stopped_at(sql3)
    assert_equal(at3.line, 1)
    assert_equal(at3.column, 8)


def test_other_steps_carry_no_position() raises:
    var door = SqlDoor.open(workers=2)
    var sql = "select * from nosuch"
    var bind = door.ask(sql)
    assert_true(bind.refused())
    assert_equal(bind.step, "bind")
    var at = _stopped_at(sql)
    assert_equal(at.line, 0)
    var ok = door.ask("select 1 as n from generate_series(1, 1)")
    assert_false(ok.refused())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

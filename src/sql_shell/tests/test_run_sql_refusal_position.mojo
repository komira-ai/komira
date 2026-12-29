# =============================================================================
# The SQL door: a refusal of the parse step says where the text stopped parsing
# =============================================================================
#
# Each query is asked of komira_sql_door's `SqlDoor`, which parses and binds it
# in this process and runs its plan through libkomira (`komira_plan_stream`): a
# refusal of the parse or bind step is the door's own, with the parser's or the
# binder's message. Where the text stopped parsing is the position of the
# refusal the SQL process reports for the same text: sql_shell's
# `plan_statement`, whose `ShellRefusal` carries the place
# `sql.sql_parse_text.parse_sql_text` stopped for a parse refusal, and no
# position for any other step.
#
# What each test proves:
#   * test_parse_refusal_carries_the_position: a parser error mid-statement is
#     step `parse` with the parser's own message and the position of the token
#     it was looking at; the same on line 2; a tokenizer error names the
#     unterminated string's opening quote.
#   * test_other_steps_carry_no_position: a refusal at step `bind` has no
#     position, and the door answers the next query.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_sql_door import SqlDoor
from parquet_footers.parquet_footers import ParquetFooters
from sql_shell import ShellRefusal, plan_statement


def _refusal(door: SqlDoor, sql: String) raises -> ShellRefusal:
    """The SQL process's refusal of `sql` over the door's tables; raises when
    the statement plans."""
    try:
        _ = plan_statement(sql, door.catalog, ParquetFooters())
    except e:
        return e^
    raise Error("planned: " + sql)


def test_parse_refusal_carries_the_position() raises:
    var door = SqlDoor.open(workers=2)
    var text = "SELECT city, count(*) FROM weather GROUP city"
    var mid = door.ask(text)
    assert_false(not mid.refused())
    var r = _refusal(door, text)
    assert_equal(mid.step, "parse")
    assert_equal(mid.reason, "SQL syntax error: expected keyword 'by'")
    assert_true(Bool(r.position))
    assert_equal(r.position.value().line, 1)
    assert_equal(r.position.value().column, 42)

    var text2 = "SELECT city\nFROM weather GROUP city"
    var second = door.ask(text2)
    var r2 = _refusal(door, text2)
    assert_equal(second.step, "parse")
    assert_equal(r2.position.value().line, 2)
    assert_equal(r2.position.value().column, 20)

    var text3 = "SELECT 'abc"
    var lex = door.ask(text3)
    var r3 = _refusal(door, text3)
    assert_equal(lex.step, "parse")
    assert_equal(lex.reason, "SQL syntax error: unterminated string literal")
    assert_equal(r3.position.value().line, 1)
    assert_equal(r3.position.value().column, 8)


def test_other_steps_carry_no_position() raises:
    var door = SqlDoor.open(workers=2)
    var text = "select * from nosuch"
    var bind = door.ask(text)
    assert_false(not bind.refused())
    var r = _refusal(door, text)
    assert_equal(bind.step, "bind")
    assert_false(Bool(r.position))
    var ok = door.ask("select 1 as n from generate_series(1, 1)")
    assert_true(not ok.refused())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

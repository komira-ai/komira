"""The checks of the column tests: each reads DuckDB's answers for one column
from compare_<col>.tsv and asks libkomira the same comparisons. The tests are
separate files so the farm runs them as separate actions."""

from std.testing import assert_equal, assert_true

from decimal_compare_linked.session import Session
from komira_decimal_compare_conformance.answers import (
    OPS,
    assert_no_problems,
    flipped_op,
    judge,
    op_text,
    rows_of,
)


def compare_problems(
    mut session: Session,
    rows: List[List[String]],
    table: String,
    col: String,
    part: Int,
    parts: Int,
) raises -> List[String]:
    """Where an answer of `session` differs from DuckDB's `rows`, the rows of
    compare_<col>.tsv: for every literal whose row number leaves `part` modulo
    `parts` and each operator, the rows `<col> <op> <literal>` keeps and the
    rows of the reversed spelling `<literal> <flipped op> <col>`, for all six
    operators. Where DuckDB raises a conversion error for the comparison, an
    answer that is not a refusal is a difference."""
    assert_true(len(rows) >= 8, "compare_" + col + ".tsv holds too few literals")
    var problems = List[String]()
    var asked = 0
    for r in range(len(rows)):
        if r % parts != part:
            continue
        ref cells = rows[r]
        # n, col, lit, then (rows, id sum, error rows) for each operator.
        assert_equal(len(cells), 3 + 3 * OPS)
        assert_equal(cells[1], col)
        ref lit = cells[2]
        for i in range(OPS):
            var want_rows = Int(atol(cells[3 + 3 * i]))
            var want_sum = Int(atol(cells[4 + 3 * i]))
            var want_errors = Int(atol(cells[5 + 3 * i]))
            var spellings: List[String] = [
                col + " " + op_text(i) + " " + lit,
                lit + " " + flipped_op(i) + " " + col,
            ]
            for s in range(len(spellings)):
                judge(
                    spellings[s],
                    session.ask(table, spellings[s]),
                    want_rows,
                    want_sum,
                    want_errors,
                    problems,
                )
                asked += 1
    assert_true(asked > 0, "no literal of compare_" + col + ".tsv was asked")
    return problems^


def check_compare_column(
    table: String, col: String, part: Int, parts: Int
) raises:
    """libkomira has no `compare_problems` for `col` of `table`."""
    var session = Session.libkomira([table])
    assert_no_problems(
        compare_problems(
            session, rows_of("compare_" + col + ".tsv"), table, col, part, parts
        )
    )

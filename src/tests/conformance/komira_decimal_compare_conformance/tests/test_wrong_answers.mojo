# =============================================================================
# The decimal compare checks over a library, and an answer, that is wrong
# =============================================================================
#
# The checks here are the ones test_column_*, test_double_sites and
# test_avg_sites run. The wrong library is komira_so_door's wrong-row stand-in,
# loaded in libkomira's place: every call to it succeeds, and it answers every
# plan with the same four rows. The wrong answers are DuckDB's with one cell
# changed, and libkomira is asked.
#
# What each test proves:
#   * test_wrong_rows_fail_every_comparison: over the stand-in, every comparison
#     of every column is reported, in both spellings, those DuckDB raises on
#     included. Only a comparison the SQL front end itself refuses, where DuckDB
#     raises too, does not depend on the library.
#   * test_wrong_rows_fail_every_double_site, test_wrong_rows_fail_every_avg:
#     over the stand-in, each query of double_sites.tsv and avg_sites.tsv fails,
#     and so do the two sums test_double_sites holds to numbers written there.
#   * test_one_changed_count_is_reported: with one row count of
#     compare_f.tsv changed, the two spellings of that comparison are reported
#     and nothing else is.
#   * test_one_changed_double_is_reported, test_one_changed_avg_is_reported: with
#     the DOUBLE of one group changed, that group's query fails and names it.

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from decimal_compare_linked.avg_checks import avg_tables, check_avg_query
from decimal_compare_linked.checks import compare_problems
from decimal_compare_linked.session import Session
from decimal_compare_linked.site_checks import (
    check_double_site,
    check_reviewer_group_sums,
    site_tables,
)
from komira_decimal_compare_conformance.answers import (
    OPS,
    flipped_op,
    op_text,
    rows_of,
    where_query,
)
from komira_so_door import SoDoor
from runtime_paths import data_path

comptime WRONG_ROW_ABI = 2000
"""The ABI version the stand-in `wrong_row` reports."""


def _stand_in(tables: List[String]) raises -> Session:
    return Session(
        SoDoor.open_at(
            data_path("standin/wrong_row.lib"), expected_abi=WRONG_ROW_ABI
        ),
        tables,
    )


def _binds(session: Session, table: String, where_text: String) -> Bool:
    try:
        _ = session.bind(where_query(table, where_text))
        return True
    except:
        return False


def _check_every_comparison_fails(table: String, cols: List[String]) raises:
    var session = _stand_in([table])
    for c in range(len(cols)):
        ref col = cols[c]
        var rows = rows_of("compare_" + col + ".tsv")
        var want = List[String]()
        for r in range(len(rows)):
            ref lit = rows[r][2]
            for i in range(OPS):
                var spellings: List[String] = [
                    col + " " + op_text(i) + " " + lit,
                    lit + " " + flipped_op(i) + " " + col,
                ]
                var duckdb_raises = Int(atol(rows[r][5 + 3 * i])) > 0
                for s in range(len(spellings)):
                    if not duckdb_raises or _binds(session, table, spellings[s]):
                        want.append(spellings[s] + ": no answer: ")
        var got = compare_problems(session, rows, table, col, 0, 1)
        assert_equal(len(got), len(want), col)
        for i in range(len(want)):
            assert_true(got[i].startswith(want[i]), got[i])
            assert_true(got[i].endswith("the answer has 4 rows, not 1"), got[i])


def test_wrong_rows_fail_every_comparison() raises:
    _check_every_comparison_fails(
        "t", ["a", "b", "c", "d", "e", "f", "g", "h", "m"]
    )
    _check_every_comparison_fails(
        "tf", ["fb", "fc", "fd", "fe", "ff", "fg", "fh"]
    )
    _check_every_comparison_fails("tx", ["xq", "xr", "xs", "xw"])


def _names(rows: List[List[String]]) -> List[String]:
    """The query names of `rows`, each once, in file order."""
    var out = List[String]()
    for r in range(len(rows)):
        if r == 0 or rows[r][0] != rows[r - 1][0]:
            out.append(rows[r][0])
    return out^


def test_wrong_rows_fail_every_double_site() raises:
    var rows = rows_of("double_sites.tsv")
    var session = _stand_in(site_tables())
    var names = _names(rows)
    assert_true(len(names) > 0, "double_sites.tsv holds no query")
    for i in range(len(names)):
        with assert_raises(contains=names[i] + ": the answer is "):
            check_double_site(session, rows, names[i])
    with assert_raises():
        check_reviewer_group_sums(session)


def test_wrong_rows_fail_every_avg() raises:
    var rows = rows_of("avg_sites.tsv")
    var session = _stand_in(avg_tables())
    var names = _names(rows)
    assert_true(len(names) > 0, "avg_sites.tsv holds no query")
    for i in range(len(names)):
        with assert_raises(contains=names[i] + ": the answer is "):
            check_avg_query(session, rows, names[i])


def test_one_changed_count_is_reported() raises:
    var rows = rows_of("compare_f.tsv")
    assert_equal(rows[0][5], "0", "DuckDB answers the first comparison")
    rows[0][3] = String(atol(rows[0][3]) + 1)
    var session = Session.libkomira(["t"])
    var problems = compare_problems(session, rows, "t", "f", 0, 1)
    assert_equal(len(problems), 2)
    var lit = rows[0][2]
    assert_true(
        problems[0].startswith("f < " + lit + ": DuckDB keeps " + rows[0][3]),
        problems[0],
    )
    assert_true(
        problems[1].startswith(lit + " > f: DuckDB keeps " + rows[0][3]),
        problems[1],
    )


def test_one_changed_double_is_reported() raises:
    var rows = rows_of("double_sites.tsv")
    rows[0][3] = "0.5"
    var session = Session.libkomira(site_tables())
    with assert_raises(
        contains="1 answers differ from DuckDB:\n  " + rows[0][0] + " group "
        + rows[0][2] + ": DuckDB gives 0.5,"
    ):
        check_double_site(session, rows, rows[0][0])


def test_one_changed_avg_is_reported() raises:
    var rows = rows_of("avg_sites.tsv")
    rows[0][3] = "0.5"
    var session = Session.libkomira(avg_tables())
    with assert_raises(
        contains="1 answers differ from DuckDB:\n  " + rows[0][0] + " group "
        + rows[0][2] + ": DuckDB gives 0.5 "
    ):
        check_avg_query(session, rows, rows[0][0])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

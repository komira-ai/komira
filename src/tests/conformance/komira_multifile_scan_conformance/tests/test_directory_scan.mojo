# =============================================================================
# A directory of three Parquet files as one table, against DuckDB
# =============================================================================
#
# The SQL text is bound in this process and its plan runs through the published
# libkomira, loaded by file name; no engine code is imported.
#
# What each test proves:
#   * test_a_directory_of_files_answers_duckdbs_rows: dir3/ (three files
#     of ten rows) registered as one table gives SELECT * the names, order and types
#     of DuckDB's read of the three files, and each d_* query of answers.tsv
#     (SELECT *, count(*), GROUP BY an integer and a string key, a filter, a
#     projection, ORDER BY) answers DuckDB's rows.
#   * test_a_library_of_wrong_rows_fails_every_check: over the wrong-row
#     stand-in, whose every call succeeds, the check of the names and types and
#     the check of each d_* query each report a difference of rows.

from std.testing import TestSuite

from komira_multifile_scan_conformance.checks import (
    Check,
    assert_every_check_differs,
    assert_no_problems,
    directory_checks,
)
from komira_sql_door import SqlDoor, open_wrong_row
from runtime_paths import data_path


def _problems(mut door: SqlDoor, checks: List[Check]) raises -> List[String]:
    """The problem of each check `door` answers wrongly or refuses, in order."""
    var out = List[String]()
    for i in range(len(checks)):
        ref check = checks[i]
        var answer = door.ask(check.text)
        var problem = check.refused(answer.step, answer.reason) if answer.refused() else check.problem(answer.table.value())
        if problem.byte_length() > 0:
            out.append(problem^)
    return out^


def test_a_directory_of_files_answers_duckdbs_rows() raises:
    var door = SqlDoor.open(workers=2)
    door.register_parquet("dir3", data_path("dir3"))
    assert_no_problems(_problems(door, directory_checks()))


def test_a_library_of_wrong_rows_fails_every_check() raises:
    var checks = directory_checks()
    var door = open_wrong_row(data_path("standin/wrong_row.lib"))
    door.register_parquet("dir3", data_path("dir3"))
    assert_every_check_differs(_problems(door, checks), checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# Globs and the Hive option in SQL text, against DuckDB
# =============================================================================
#
# The SQL text is bound in this process and its plan runs through the published
# libkomira, loaded by file name; no engine code is imported.
#
# What each test proves:
#   * test_globs_in_sql_text_answer_duckdbs_rows, with no table registered:
#     read_parquet('<dir>/*.parquet') and FROM '<dir>/*.parquet' read all three
#     files, a brace glob part-{0,2} reads two, read_parquet over the Hive tree
#     with `**` detects the partition columns with or without
#     hive_partitioning = true, and hive_partitioning = false reads the data
#     columns only; each answers the rows of DuckDB's read of the same files.
#   * test_a_library_of_wrong_rows_fails_every_check: over the wrong-row
#     stand-in, whose every call succeeds, each of these queries reports a
#     difference of rows.

from std.testing import TestSuite

from komira_multifile_scan_conformance.checks import (
    Check,
    assert_every_check_differs,
    assert_no_problems,
    glob_checks,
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


def test_globs_in_sql_text_answer_duckdbs_rows() raises:
    var door = SqlDoor.open(workers=2)
    assert_no_problems(_problems(door, glob_checks()))


def test_a_library_of_wrong_rows_fails_every_check() raises:
    var checks = glob_checks()
    var door = open_wrong_row(data_path("standin/wrong_row.lib"))
    assert_every_check_differs(_problems(door, checks), checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

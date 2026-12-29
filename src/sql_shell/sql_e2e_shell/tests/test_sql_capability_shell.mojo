# One capability of the SQL surface end to end through the SQL shell: the cases
# BUCK names for it (`--cases`), each through the shell over komira_test_oracle's
# datasets and the regression tables, held to the pinned DuckDB's answer by
# value and in row order; a case the shell does not answer yet (shell_gaps.tsv)
# must be refused with the text that list holds. BUCK declares it once per
# capability, as test_sql_<capability>, with only that capability's cases
# staged: the test the capability's cell of the surface capability matrix
# names. The one capability whose cases the shell answers none of,
# scan_in_memory, runs through run_sql instead
# (sql_e2e_run_sql/tests/test_sql_capability.mojo).
#
# Catches: the shell answering one of the capability's cases otherwise than
# DuckDB, or refusing it without the gap list holding that refusal; a case
# named for the capability but not staged, or staged but not named.

from std.sys import argv
from std.testing import assert_equal, assert_true

from sql_e2e import flag_value, load_corpus, split_cases
from sql_e2e_shell import check_capability, open_shell


def _args() -> List[String]:
    var args = argv()
    var out = List[String]()
    for i in range(len(args)):
        out.append(String(args[i]))
    return out^


def _lines(problems: List[String]) -> String:
    var out = String()
    for p in problems:
        out += "\n  " + p
    return out^


def test_the_capability_cases_equal_duckdb() raises:
    var args = _args()
    var capability = flag_value(args, "capability")
    var want = split_cases(flag_value(args, "cases"))
    var corpus = load_corpus(String("."))
    var shell = open_shell(String("tables"))
    var problems = check_capability(shell, corpus, capability, want)
    assert_equal(len(problems), 0, String("sql_e2e ") + capability + " problems:" + _lines(problems))
    assert_equal(len(corpus.cases), len(want))
    assert_true(len(want) > 0)


def main() raises:
    # Called directly, not through TestSuite, which reads the arguments as
    # its own options.
    test_the_capability_cases_equal_duckdb()
    print("test_sql_capability_shell PASS")

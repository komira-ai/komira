# One capability of the SQL surface end to end through run_sql: the cases BUCK
# names for it (`--cases`), each through sql_result (sql_run's binder, sdk_exec's run_plan_with) over komira_test_oracle's
# datasets and the regression tables, held to the pinned DuckDB's answer by
# value and in row order. BUCK declares it as test_sql_scan_in_memory, with only
# that capability's cases staged: the test its cell of the surface capability
# matrix names. Its cases read tables registered from memory, which no plan
# carries to libkomira; the other capabilities run through the SQL shell
# (sql_e2e_shell/tests/test_sql_capability_shell.mojo).
#
# Catches: run_sql answering one of the capability's cases otherwise than
# DuckDB, or refusing it; a case named for the capability but not staged, or
# staged but not named.

from std.sys import argv
from std.testing import assert_equal, assert_true

from sql_e2e import flag_value, load_corpus, split_cases
from sql_e2e_run_sql import check_capability, open_session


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
    var session = open_session(String("tables"))
    var problems = check_capability(session, corpus, capability, want)
    assert_equal(len(problems), 0, String("sql_e2e ") + capability + " problems:" + _lines(problems))
    assert_equal(len(corpus.cases), len(want))
    assert_true(len(want) > 0)


def main() raises:
    # Called directly, not through TestSuite, which reads the arguments as
    # its own options.
    test_the_capability_cases_equal_duckdb()
    print("test_sql_capability PASS")

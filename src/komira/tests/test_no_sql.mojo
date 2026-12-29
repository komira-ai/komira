"""komira is the frame and nothing else: it makes no SQL call of libkomira.

What it holds:
- no call the package makes, and none it requires of a library before using
  it (`calls()`, and `run_calls()` on ABI 1.12 or later), is a SQL call: the
  package neither runs SQL text nor binds a table name, so a library is never
  refused for lacking `komira_sql_stream` or `komira_add_sql_binding`.
"""

from std.testing import TestSuite, assert_equal

from komira._lib import calls, run_calls


def _sql_calls(names: List[String]) -> List[String]:
    var found = List[String]()
    for name in names:
        if "sql" in name:
            found.append(name)
    return found^


def test_the_package_makes_no_sql_call() raises:
    assert_equal(", ".join(_sql_calls(calls())), "")
    assert_equal(", ".join(_sql_calls(run_calls())), "")


def test_the_check_finds_a_sql_call() raises:
    var names: List[String] = ["komira_plan_stream", "komira_sql_stream", "komira_add_sql_binding"]
    assert_equal(", ".join(_sql_calls(names)), "komira_sql_stream, komira_add_sql_binding")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# Ctrl-C cancels the running query
# =============================================================================
#
# Runs the `komira-sql` program as a child process (harness.mojo) on a query
# that runs far longer than the test: a cross join of a CSV of 200000 rows
# with itself (4e10 pairs) under a filter no pair passes. The test waits
# until the statement before it has answered, sends SIGINT, and gives the
# program a bound to exit in; past the bound the harness SIGKILLs it, which
# the test sees as a signal, not an exit status.
#
# What each test proves:
#   * test_ctrl_c_ends_a_script: with `-f`, SIGINT during the long query
#     ends the program with exit 130 within the bound, the error naming
#     code QUERY_CANCELLED at step execute; the statement after it did not
#     run; the table directory under the program's TMPDIR is removed.
#   * test_ctrl_c_returns_to_the_input: reading its input, SIGINT during the
#     long query cancels it with the same error, and the program reads on:
#     the next statement runs and the end of the input exits 0.
from std.os import listdir, mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_sql_shell_e2e import ShellProcess
from runtime_paths import test_tmpdir

comptime ROWS = 200000
comptime BOUND_MS = 60000
"""How long the program has to exit after SIGINT before it is SIGKILLed."""


def _numbers() raises -> String:
    var path = test_tmpdir() + "/numbers.csv"
    var text = String("k\n")
    for i in range(ROWS):
        text += String(i) + "\n"
    with open(path, "w") as f:
        f.write(text)
    return path


def _ready(path: String) -> String:
    return "SELECT 'ready' AS r FROM read_csv('" + path + "') LIMIT 1;\n"


def _long(path: String) -> String:
    return (
        "SELECT count(*) AS n FROM read_csv('" + path + "') AS a CROSS JOIN read_csv('"
        + path + "') AS b WHERE a.k + b.k < 0;\n"
    )


def _own_tmp(name: String) raises -> String:
    var dir = test_tmpdir() + "/" + name
    mkdir(dir)
    return dir


def test_ctrl_c_ends_a_script() raises:
    var numbers = _numbers()
    var script = test_tmpdir() + "/long.sql"
    with open(script, "w") as f:
        f.write(_ready(numbers) + _long(numbers) + "SELECT 'after' AS r FROM read_csv('" + numbers + "') LIMIT 1;\n")
    var tmp = _own_tmp("script_tmp")
    var p = ShellProcess(["--format", "csv", "-f", script], tmp)
    p.read_until("ready\n")
    var info = p.interrupt(BOUND_MS)
    assert_equal(Int(info.signal), -1, "the program did not exit within the bound")
    assert_equal(Int(info.exit_code), 130)
    var ran = p.finish()
    assert_equal(ran.out, "r\nready\n")
    assert_true(ran.err.endswith("  step execute, code QUERY_CANCELLED\n"), ran.err)
    assert_true(ran.err.startswith("Error: QUERY_CANCELLED: execute: "), ran.err)
    assert_equal(len(listdir(tmp)), 0)


def test_ctrl_c_returns_to_the_input() raises:
    var numbers = _numbers()
    var tmp = _own_tmp("repl_tmp")
    var p = ShellProcess(["--format", "csv"], tmp)
    p.write(_ready(numbers) + _long(numbers))
    p.read_until("ready\n")
    var sent = p.signal_interrupt()
    assert_equal(sent, 0)
    p.write("SELECT 'after' AS r FROM read_csv('" + numbers + "') LIMIT 1;\n")
    p.read_until("after\n")
    var ran = p.finish()
    assert_equal(ran.status, 0)
    assert_equal(ran.out, "r\nready\nr\nafter\n")
    assert_true(ran.err.startswith("Error: QUERY_CANCELLED: execute: "), ran.err)
    assert_true(ran.err.endswith("  step execute, code QUERY_CANCELLED\n"), ran.err)
    assert_equal(len(listdir(tmp)), 0)


def main() raises:
    var suite = TestSuite()
    suite.test[test_ctrl_c_ends_a_script]()
    suite.test[test_ctrl_c_returns_to_the_input]()
    suite^.run()

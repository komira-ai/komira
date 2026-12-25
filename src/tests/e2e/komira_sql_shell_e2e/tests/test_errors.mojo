# =============================================================================
# komira-sql's refusals: where a statement stopped, and the command line
# =============================================================================
#
# Runs the `komira-sql` program as a child process (harness.mojo).
#
# What each test proves:
#   * test_a_syntax_error_names_its_line_and_column: a script whose third
#     statement, on line 4, holds a syntax error writes the first answers,
#     then `Error: parse: SQL syntax error: ...` and a line naming step
#     parse, code SQL_SYNTAX_ERROR, line 4 and the column, and runs nothing
#     after it; exit 1. The same statement given with `-c` names line 1.
#   * test_errors_in_the_repl_do_not_end_it: from the input, a bind error is
#     written with its step and code and the next statement still runs;
#     exit 0.
#   * test_command_line_refusals: an unknown flag, `-c` with `-f`, and an
#     unknown format each exit 2 naming what was refused; `--help` exits 0
#     with the usage; a libkomira path with no file exits 1 with
#     LIBKOMIRA_NOT_LOADED.
from std.testing import TestSuite, assert_equal, assert_true

from komira_sql_shell_e2e import komira_sql_path, run_shell
from runtime_paths import test_tmpdir
from supervisor import ChildSpec, Supervisor


def _trips() raises -> String:
    var path = test_tmpdir() + "/trips.csv"
    with open(path, "w") as f:
        f.write("zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\n")
    return path


def _column_at_line(err: String, line: Int) raises -> String:
    """The column the parser's message names after `at line <line>, column `,
    its digits."""
    var key = " at line " + String(line) + ", column "
    var at = err.find(key).or_else(-1)
    if at < 0:
        raise Error("no '" + key + "' in: " + err)
    var digits = String("")
    for c in err[byte = at + key.byte_length() :].codepoints():
        if c < Codepoint.ord("0") or c > Codepoint.ord("9"):
            break
        digits += String(c)
    if digits.byte_length() == 0:
        raise Error("no column after '" + key + "' in: " + err)
    return digits^


def test_a_syntax_error_names_its_line_and_column() raises:
    var trips = _trips()
    var script = test_tmpdir() + "/broken.sql"
    with open(script, "w") as f:
        f.write(
            "SELECT count(*) AS n FROM read_csv('" + trips + "');\n"
            + "SELECT 1 AS one FROM read_csv('" + trips + "') LIMIT 1;\n\n"
            + "SELECT zone FRM read_csv('" + trips + "');\n"
            + "SELECT 2 AS never FROM read_csv('" + trips + "') LIMIT 1;\n"
        )
    var ran = run_shell(["--format", "csv", "-f", script], "", test_tmpdir())
    assert_equal(ran.status, 1)
    assert_equal(ran.out, "n\n3\none\n1\n")
    assert_true(ran.err.startswith("Error: parse: SQL syntax error: "), ran.err)
    var column = _column_at_line(ran.err, 4)
    assert_true(
        ran.err.endswith("\n  step parse, code SQL_SYNTAX_ERROR, line 4, column " + column + "\n"),
        ran.err,
    )

    var one = run_shell(["-c", "SELECT zone FRM read_csv('" + trips + "')"], "", test_tmpdir())
    assert_equal(one.status, 1)
    assert_equal(one.out, "")
    # The same statement, alone on line 1: the same column.
    assert_equal(_column_at_line(one.err, 1), column)
    assert_true(
        one.err.endswith("\n  step parse, code SQL_SYNTAX_ERROR, line 1, column " + column + "\n"),
        one.err,
    )


def test_errors_in_the_repl_do_not_end_it() raises:
    var trips = _trips()
    var ran = run_shell(
        ["--format", "csv"],
        "SELECT nope FROM read_csv('" + trips + "');\nSELECT count(*) AS n FROM read_csv('" + trips + "');\n",
        test_tmpdir(),
    )
    assert_equal(ran.status, 0)
    assert_equal(ran.out, "n\n3\n")
    assert_true(ran.err.startswith("Error: bind: SQL bind error: "), ran.err)
    assert_true(ran.err.endswith("\n  step bind, code SQL_BIND_ERROR\n"), ran.err)


def test_command_line_refusals() raises:
    var unknown = run_shell(["--bogus"], "", test_tmpdir())
    assert_equal(unknown.status, 2)
    assert_true(unknown.err.startswith("komira-sql: unknown flag '--bogus'\nUsage: komira-sql "), unknown.err)
    var both = run_shell(["-c", "SELECT 1", "-f", "x.sql"], "", test_tmpdir())
    assert_equal(both.status, 2)
    assert_true(both.err.startswith("komira-sql: the flags '-c' and '-f' cannot be used together\n"), both.err)
    var format = run_shell(["--format", "json", "-c", "SELECT 1"], "", test_tmpdir())
    assert_equal(format.status, 2)
    assert_true(format.err.startswith("komira-sql: the flag '--format' takes table, csv or arrow, not 'json'\n"), format.err)
    var help = run_shell(["--help"], "", test_tmpdir())
    assert_equal(help.status, 0)
    assert_true(help.out.startswith("Usage: komira-sql [--format table|csv|arrow]"), help.out)

    # A libkomira path with no file (shell_spec names the staged one, so
    # this child is started without it).
    var absent = test_tmpdir() + "/absent/libkomira.so"
    var bare = ChildSpec(komira_sql_path())
    bare.with_arg("--libkomira")
    bare.with_arg(absent)
    bare.with_arg("-c")
    bare.with_arg("SELECT 1")
    bare.set_stdin_pipe()
    bare.set_default_signals()
    var sup = Supervisor()
    assert_true(sup.spawn(bare) > 0)
    sup.close_stdin()
    var outs = sup.drain_both(sup.stdout_fd(), sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    assert_equal(Int(info.exit_code), 1)
    assert_equal(outs[0], "")
    assert_true(
        outs[1].startswith("Error: LIBKOMIRA_NOT_LOADED: cannot open libkomira at " + absent + ": "),
        outs[1],
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_syntax_error_names_its_line_and_column]()
    suite.test[test_errors_in_the_repl_do_not_end_it]()
    suite.test[test_command_line_refusals]()
    suite^.run()

# =============================================================================
# The console blocks of docs/sql_shell.md, run with the installed program
# =============================================================================
#
# The shell's page (docs/sql_shell.md, staged as `sql_shell.md`) is read by
# page.mojo's parse_page and every command of its ```console blocks is run
# by run_page, in one directory of the test's own, with komira-sql the
# program installed from the archive (`archive/bin/komira-sql`, as
# test_install.mojo installs it).
#
# What the test proves:
#   * test_every_console_block_runs_as_shown: each komira-sql command of the
#     page writes exactly the text the page shows after it (its standard
#     output, then its standard error), each `echo $?` shows the status the
#     run before it exited with, a run no `echo $?` follows exits 0, and each
#     `cat NAME` shows the file as it is; the page holds komira-sql runs and
#     every one of them ran.
from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_true

from komira_sql_install_e2e import RUN, parse_page, run_page
from runtime_paths import data_path, test_tmpdir


def test_every_console_block_runs_as_shown() raises:
    var text: String
    with open(data_path("sql_shell.md"), "r") as f:
        text = f.read()
    var commands = parse_page("docs/sql_shell.md", text)
    var runs = 0
    for c in commands:
        if c.kind == RUN:
            runs += 1
    assert_true(runs > 0, "docs/sql_shell.md has no komira-sql command in a console block")
    var dir = test_tmpdir() + "/page"
    mkdir(dir)
    assert_equal(run_page("docs/sql_shell.md", commands, data_path("archive") + "/bin/komira-sql", dir), runs)


def main() raises:
    var suite = TestSuite()
    suite.test[test_every_console_block_runs_as_shown]()
    suite^.run()

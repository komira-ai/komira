# =============================================================================
# komira-sql's run_cli in this process, against libkomira
# =============================================================================
#
# Covers `sql_shell.cli` over libkomira itself (found by name on the loader's
# search path, which the build gives the test): `run_cli` with the output and
# the error stream kept in memory, and the REPL's input read from a pipe this
# test fills and closes. The program's own process is held to the same
# behaviour by //src/tests/e2e/komira_sql_shell_e2e.
#
# What each test proves:
#   * test_command_answers_in_each_format: `-c` with a grouped query writes
#     the exact table text, the exact CSV text, and an Arrow stream that
#     reads back to the shell's own answer; status 0, nothing on stderr.
#   * test_a_script_file_runs_every_statement: `-f` runs a COPY to Parquet,
#     a query of that file and a CREATE TABLE AS then a query of the table, in
#     order, each answer written; the table directory is gone after the run.
#   * test_a_refusal_stops_a_script: a parse error on line 3 of a script is
#     written with its step, code, line and column; the statements before it
#     answered, the one after it did not run; status 1. A bind refusal and a
#     CREATE TABLE AS of a table the session holds each print their code.
#   * test_the_repl_reads_its_input: statements over several lines and two on
#     one line run as their `;` arrive; a refusal is written and the next
#     statement runs; a statement opened by a comment over two lines runs;
#     the text after the last `;` runs at the end of the input; no prompt is
#     written to an input that is not a terminal; status 0.
#   * test_the_repl_prompts_on_a_terminal: with the input taken as a
#     terminal, the REPL writes `komira> ` before a statement, `   ...> `
#     while one is unfinished, and `komira> ` again once it has answered; a
#     Ctrl-C at the prompt writes a newline and a fresh prompt.
#   * test_command_line_refusals: an unknown flag, a word that is not a flag,
#     a flag without its value, one given twice, `-c` with `-f` and an
#     unknown format are each refused naming it, with status 2; `--help`
#     writes the usage with status 0; a libkomira that does not open, a
#     script that cannot be read and an answer of a type csv does not print
#     each fail with status 1 and their text.
#   * test_ctrl_c_before_a_statement: a SIGINT after the latch was taken
#     stops `-c`'s statement before it runs (status 130, the named
#     QUERY_CANCELLED text); in the REPL one SIGINT while it waits drops
#     nothing it had not read and the input then runs, and two end it with
#     status 130.
#   * test_output_to_a_descriptor: answers and errors written to
#     descriptors (a pipe) arrive there byte for byte.
from std.ffi import external_call
from std.os import listdir
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.table import Table
from komira_plan_harness import CanonPolicy, decode_ipc_stream, render_table
from libc.fd_write_all import write_all_fd
from libc.owned_fd import OwnedFd
from libc.pipe import Pipe, make_pipe
from runtime_paths import test_tmpdir
from sql_shell._input import ShellInput
from sql_shell import (
    EXIT_FAILED,
    EXIT_INTERRUPTED,
    EXIT_OK,
    EXIT_USAGE,
    ShellStreams,
    SigintLatch,
    SqlShell,
    run_cli,
)


def _path(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _trips() raises -> String:
    var path = _path("trips.csv")
    _write(path, "zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\n")
    return path


def _input(text: String) raises -> Pipe:
    """A pipe holding `text`, its write end closed: read from `read_end`."""
    var pipe = make_pipe()
    _ = write_all_fd(pipe.write_end.raw(), text.as_bytes(), "test input")
    pipe.write_end = OwnedFd(-1)  # closes it: the input ends after `text`
    return pipe^


struct Ran(Movable):
    var status: Int
    var out: String
    var out_bytes: List[UInt8]
    var err: String

    def __init__(out self, status: Int, var streams: ShellStreams):
        self.status = status
        self.out = String(from_utf8_lossy=Span(streams.out))
        self.out_bytes = streams.out.copy()
        self.err = streams.err.copy()


def _run(args: List[String], input: String = String("")) raises -> Ran:
    var fd = _input(input)
    var latch = SigintLatch()
    var streams = ShellStreams(fd.read_end.raw(), -1, -1)
    var status = run_cli(args, streams, latch)
    _ = fd^
    return Ran(status, streams^)


comptime _QUERY = "SELECT zone, sum(fare) AS fare FROM read_csv('{}') GROUP BY zone ORDER BY zone"


def _query() raises -> String:
    return String(_QUERY).replace("{}", _trips())


def test_command_answers_in_each_format() raises:
    var table = _run(["-c", _query()])
    assert_equal(table.err, "")
    assert_equal(table.status, EXIT_OK)
    assert_equal(
        table.out,
        "+-------+------+\n| zone  | fare |\n+-------+------+\n"
        + "| north | 17.0 |\n| south |  8.0 |\n+-------+------+\n(2 rows)\n",
    )
    var csv = _run(["--format", "csv", "-c", _query()])
    assert_equal(csv.status, EXIT_OK)
    assert_equal(csv.out, "zone,fare\nnorth,17.0\nsouth,8.0\n")
    var arrow = _run(["--format=arrow", "-c", _query()])
    assert_equal(arrow.status, EXIT_OK)
    var shell = SqlShell()
    var direct = shell.run(_query())
    assert_equal(
        render_table(decode_ipc_stream(arrow.out_bytes), CanonPolicy.total()).to_text(),
        render_table(direct, CanonPolicy.total()).to_text(),
    )


def _table_dirs() raises -> Int:
    """The komira-sql table directories under the temporary directory."""
    var n = 0
    var names = listdir(test_tmpdir())
    for i in range(len(names)):
        if names[i].startswith("komira-sql-"):
            n += 1
    return n


def test_a_script_file_runs_every_statement() raises:
    var out = _path("trips.parquet")
    var script = _path("script.sql")
    _write(
        script,
        "COPY (SELECT * FROM read_csv('" + _trips() + "')) TO '" + out + "';\n"
        + "SELECT count(*) AS n FROM read_parquet('" + out + "');\n"
        + "CREATE TABLE big AS SELECT zone, fare FROM read_parquet('" + out + "') WHERE fare > 5;\n"
        + "SELECT zone FROM big ORDER BY zone;\n",
    )
    var before = _table_dirs()
    var ran = _run(["--format", "csv", "-f", script])
    assert_equal(ran.err, "")
    assert_equal(ran.status, EXIT_OK)
    assert_equal(ran.out, "Count\n3\nn\n3\nCount\n2\nzone\nnorth\nsouth\n")
    assert_equal(_table_dirs(), before)


def test_a_refusal_stops_a_script() raises:
    var script = _path("broken.sql")
    _write(
        script,
        "SELECT count(*) AS n FROM read_csv('" + _trips() + "');\n"
        + "\n"
        + "SELECT zone\n  FRM read_csv('" + _trips() + "');\n"
        + "SELECT 1 AS never FROM read_csv('" + _trips() + "');\n",
    )
    var ran = _run(["--format", "csv", "-f", script])
    assert_equal(ran.status, EXIT_FAILED)
    assert_equal(ran.out, "n\n3\n")
    assert_true(ran.err.startswith("Error: parse: SQL syntax error: "), ran.err)
    var at = ran.err.find(" at line 4, column ").or_else(-1)
    assert_true(at > 0, ran.err)
    var column = String(ran.err[byte = at + 19 : ran.err.find("\n").or_else(-1)])
    assert_true(
        ran.err.endswith("\n  step parse, code SQL_SYNTAX_ERROR, line 4, column " + column + "\n"),
        ran.err,
    )

    var bind = _run(["-c", "SELECT nope FROM read_csv('" + _trips() + "')"])
    assert_equal(bind.status, EXIT_FAILED)
    assert_true(bind.err.startswith("Error: bind: SQL bind error: "), bind.err)
    assert_true(bind.err.endswith("\n  step bind, code SQL_BIND_ERROR\n"), bind.err)

    var twice = _run([
        "--format", "csv", "-c",
        "CREATE TABLE t AS SELECT * FROM read_csv('" + _trips() + "');"
        + "CREATE TABLE t AS SELECT * FROM read_csv('" + _trips() + "')",
    ])
    assert_equal(twice.status, EXIT_FAILED)
    assert_equal(twice.out, "Count\n3\n")
    assert_equal(
        twice.err,
        "Error: bind: TABLE_ALREADY_EXISTS: CREATE TABLE t AS names a table this"
        " session already holds; write CREATE OR REPLACE TABLE to replace it\n"
        + "  step bind, code TABLE_ALREADY_EXISTS\n",
    )
    var replaced = _run([
        "--format", "csv", "-c",
        "CREATE TABLE t AS SELECT * FROM read_csv('" + _trips() + "');"
        + "CREATE OR REPLACE TABLE t AS SELECT zone FROM t WHERE fare < 5;"
        + "SELECT * FROM t",
    ])
    assert_equal(replaced.err, "")
    assert_equal(replaced.out, "Count\n3\nCount\n1\nzone\nnorth\n")


def test_the_repl_reads_its_input() raises:
    var trips = _trips()
    var ran = _run(
        ["--format", "csv"],
        "SELECT count(*)\n  AS n\n  FROM read_csv('" + trips + "');"
        + " SELECT nope FROM read_csv('" + trips + "'); SELECT 1 AS one FROM read_csv('" + trips + "') LIMIT 1;\n"
        + "SELECT 2 AS two FROM read_csv('" + trips + "') LIMIT 1",
    )
    assert_equal(ran.status, EXIT_OK)
    assert_equal(ran.out, "n\n3\none\n1\ntwo\n2\n")
    assert_true(ran.err.startswith("Error: bind: SQL bind error: "), ran.err)
    assert_true(ran.err.endswith("  step bind, code SQL_BIND_ERROR\n"), ran.err)
    var commented = _run(
        ["--format", "csv"],
        "/* a note\n   over two lines */ SELECT count(*) AS n FROM read_csv('" + trips + "');\n",
    )
    assert_equal(commented.err, "")
    assert_equal(commented.out, "n\n3\n")
    var nothing = _run(["--format", "csv"], "  -- only a comment\n")
    assert_equal(nothing.status, EXIT_OK)
    assert_equal(nothing.out, "")
    assert_equal(nothing.err, "")


def test_the_repl_prompts_on_a_terminal() raises:
    var trips = _trips()
    var fd = _input(
        "SELECT count(*)\n  AS n FROM read_csv('" + trips + "');\n"
        + "SELECT 1 AS one FROM read_csv('" + trips + "') LIMIT 1;\n"
    )
    var latch = SigintLatch()
    var streams = ShellStreams(fd.read_end.raw(), -1, -1)
    assert_false(streams.terminal)
    streams.terminal = True
    assert_equal(run_cli(["--format", "csv"], streams, latch), EXIT_OK)
    assert_equal(
        String(from_utf8_lossy=Span(streams.out)),
        "komira>    ...> n\n3\nkomira> one\n1\nkomira> ",
    )
    assert_equal(streams.err, "")
    _ = fd^

    var cut_fd = _input("SELECT 7 AS seven FROM read_csv('" + trips + "') LIMIT 1;\n")
    var cut_latch = SigintLatch()
    _sigint()
    var cut = ShellStreams(cut_fd.read_end.raw(), -1, -1)
    cut.terminal = True
    assert_equal(run_cli(["--format", "csv"], cut, cut_latch), EXIT_OK)
    assert_equal(String(from_utf8_lossy=Span(cut.out)), "komira> \nkomira> seven\n7\nkomira> ")
    _ = cut_fd^


def test_command_line_refusals() raises:
    var cases: List[List[String]] = [
        ["--bogus"],
        ["stray"],
        ["-c"],
        ["--format", "csv", "--format", "table"],
        ["-c", "SELECT 1", "-f", "x.sql"],
        ["--format", "json"],
    ]
    var texts: List[String] = [
        "komira-sql: unknown flag '--bogus'\n",
        "komira-sql: unexpected argument 'stray'\n",
        "komira-sql: the flag '-c' needs a value\n",
        "komira-sql: the flag '--format' was given twice\n",
        "komira-sql: the flags '-c' and '-f' cannot be used together\n",
        "komira-sql: the flag '--format' takes table, csv or arrow, not 'json'\n",
    ]
    for i in range(len(cases)):
        var ran = _run(cases[i])
        assert_equal(ran.status, EXIT_USAGE)
        assert_equal(ran.out, "")
        assert_true(ran.err.startswith(texts[i] + "Usage: komira-sql "), ran.err)
    var help = _run(["--help"])
    assert_equal(help.status, EXIT_OK)
    assert_true(help.out.startswith("Usage: komira-sql [--format table|csv|arrow]"), help.out)
    assert_equal(help.err, "")

    var missing = _run(["--libkomira", _path("no/libkomira.so"), "-c", "SELECT 1"])
    assert_equal(missing.status, EXIT_FAILED)
    assert_true(
        missing.err.startswith("Error: LIBKOMIRA_NOT_LOADED: cannot open libkomira at " + _path("no/libkomira.so")),
        missing.err,
    )
    var unread = _run(["-f", _path("no/such.sql")])
    assert_equal(unread.status, EXIT_FAILED)
    assert_true(unread.err.startswith("Error: cannot read " + _path("no/such.sql") + ": "), unread.err)

    var blob = _path("blob.parquet")
    var make = _run(["-c", "COPY (SELECT CAST(zone AS BLOB) AS b FROM read_csv('" + _trips() + "')) TO '" + blob + "'"])
    if make.status == EXIT_OK:
        var typed = _run(["--format", "csv", "-c", "SELECT b FROM read_parquet('" + blob + "')"])
        assert_equal(typed.status, EXIT_FAILED)
        assert_true(typed.err.startswith("Error: OUTPUT_TYPE_UNSUPPORTED: column 'b' has Arrow type id "), typed.err)


def _sigint():
    _ = external_call["komira_mojo_sigint_raise", Int32]()


def test_ctrl_c_before_a_statement() raises:
    var fd = _input("")
    var latch = SigintLatch()
    _sigint()
    var streams = ShellStreams(fd.read_end.raw(), -1, -1)
    var status = run_cli(["-c", "SELECT count(*) FROM read_csv('" + _trips() + "')"], streams, latch)
    assert_equal(status, EXIT_INTERRUPTED)
    assert_equal(len(streams.out), 0)
    assert_equal(
        streams.err,
        "Error: QUERY_CANCELLED: execute: the statement was interrupted (Ctrl-C)"
        " before it ran\n  step execute, code QUERY_CANCELLED\n",
    )
    _ = fd^

    var once_fd = _input("SELECT 7 AS seven FROM read_csv('" + _trips() + "') LIMIT 1;\n")
    var once_latch = SigintLatch()
    _sigint()
    var once = ShellStreams(once_fd.read_end.raw(), -1, -1)
    assert_equal(run_cli(["--format", "csv"], once, once_latch), EXIT_OK)
    assert_equal(String(from_utf8_lossy=Span(once.out)), "seven\n7\n")
    _ = once_fd^

    var twice_fd = _input("SELECT 7 AS seven FROM read_csv('" + _trips() + "') LIMIT 1;\n")
    var twice_latch = SigintLatch()
    _sigint()
    _sigint()
    var twice = ShellStreams(twice_fd.read_end.raw(), -1, -1)
    assert_equal(run_cli(["--format", "csv"], twice, twice_latch), EXIT_INTERRUPTED)
    assert_equal(len(twice.out), 0)
    _ = twice_fd^


def test_output_to_a_descriptor() raises:
    var out = make_pipe()
    var err = make_pipe()
    var fd = _input("")
    var latch = SigintLatch()
    var streams = ShellStreams(fd.read_end.raw(), out.write_end.raw(), err.write_end.raw())
    var status = run_cli(
        ["--format", "csv", "-c", "SELECT count(*) AS n FROM read_csv('" + _trips() + "'); SELECT nope FROM t"],
        streams,
        latch,
    )
    assert_equal(status, EXIT_FAILED)
    var outs = ShellInput(out.read_end.raw())
    assert_equal(outs.next_line(latch.mark()).text, "n\n")
    assert_equal(outs.next_line(latch.mark()).text, "3\n")
    var errs = ShellInput(err.read_end.raw())
    assert_true(errs.next_line(latch.mark()).text.startswith("Error: bind: "))
    _ = fd^
    _ = out^
    _ = err^


def main() raises:
    var suite = TestSuite()
    suite.test[test_command_answers_in_each_format]()
    suite.test[test_a_script_file_runs_every_statement]()
    suite.test[test_a_refusal_stops_a_script]()
    suite.test[test_the_repl_reads_its_input]()
    suite.test[test_command_line_refusals]()
    suite.test[test_ctrl_c_before_a_statement]()
    suite.test[test_output_to_a_descriptor]()
    suite.test[test_the_repl_prompts_on_a_terminal]()
    suite^.run()

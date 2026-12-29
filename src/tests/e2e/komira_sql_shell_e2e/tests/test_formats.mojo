# =============================================================================
# komira-sql's output in each format, from -c, -f and its input
# =============================================================================
#
# Runs the `komira-sql` program as a child process (harness.mojo) on a CSV
# file this test writes, and compares what it writes to its standard output.
#
# What each test proves:
#   * test_command_in_each_format: `-c` with a grouped query writes the exact
#     table text and the exact CSV text, and with `--format arrow` an Arrow
#     IPC stream that reads back to the same rows; each exits 0 with nothing
#     on stderr.
#   * test_script_file: `-f` runs each statement of a file in order and
#     writes each answer; exit 0.
#   * test_statements_from_the_input: statements read from the standard
#     input (not a terminal, so no prompt) run as each `;` arrives, a
#     statement over several lines included, and the text after the last `;`
#     runs at the end of the input; exit 0.
from std.testing import TestSuite, assert_equal, assert_true

from komira_plan_harness import CanonPolicy, decode_ipc_stream, render_table
from komira_sql_shell_e2e import run_shell
from runtime_paths import test_tmpdir


def _trips() raises -> String:
    var path = test_tmpdir() + "/trips.csv"
    with open(path, "w") as f:
        f.write("zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\n")
    return path


def _query() raises -> String:
    return (
        "SELECT zone, sum(fare) AS fare FROM read_csv('" + _trips()
        + "') GROUP BY zone ORDER BY zone"
    )


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def test_command_in_each_format() raises:
    var table = run_shell(["-c", _query()], "", test_tmpdir())
    assert_equal(table.err, "")
    assert_equal(table.status, 0)
    assert_equal(
        table.out,
        "+-------+------+\n| zone  | fare |\n+-------+------+\n"
        + "| north | 17.0 |\n| south |  8.0 |\n+-------+------+\n(2 rows)\n",
    )
    var csv = run_shell(["--format", "csv", "-c", _query()], "", test_tmpdir())
    assert_equal(csv.err, "")
    assert_equal(csv.status, 0)
    assert_equal(csv.out, "zone,fare\nnorth,17.0\nsouth,8.0\n")
    var arrow = run_shell(["--format", "arrow", "-c", _query()], "", test_tmpdir())
    assert_equal(arrow.err, "")
    assert_equal(arrow.status, 0)
    var back = decode_ipc_stream(_bytes(arrow.out))
    assert_equal(back.num_rows(), 2)
    assert_equal(back.schema().field_name(0), "zone")
    assert_equal(back.schema().field_name(1), "fare")
    # The canonical text: comment lines, the schema line, then one line per
    # row, sorted.
    var lines = render_table(back, CanonPolicy.total()).to_text().split("\n")
    var rows = List[String]()
    var schema_seen = False
    for line in lines:
        if line.startswith("#") or line.byte_length() == 0:
            continue
        if not schema_seen:
            schema_seen = True
            continue
        rows.append(String(line))
    assert_equal(len(rows), 2)
    assert_true(rows[0].startswith("north\t17"), rows[0])
    assert_true(rows[1].startswith("south\t8"), rows[1])


def test_script_file() raises:
    var trips = _trips()
    var script = test_tmpdir() + "/two.sql"
    with open(script, "w") as f:
        f.write(
            "-- two statements\nSELECT count(*) AS n FROM read_csv('" + trips + "');\n"
            + "SELECT max(fare) AS top\n  FROM read_csv('" + trips + "');\n"
        )
    var ran = run_shell(["--format", "csv", "-f", script], "", test_tmpdir())
    assert_equal(ran.err, "")
    assert_equal(ran.status, 0)
    assert_equal(ran.out, "n\n3\ntop\n12.5\n")


def test_statements_from_the_input() raises:
    var trips = _trips()
    var ran = run_shell(
        ["--format", "csv"],
        "SELECT count(*)\n  AS n FROM read_csv('" + trips + "'); SELECT min(fare) AS low FROM read_csv('"
        + trips + "');\nSELECT max(fare) AS top FROM read_csv('" + trips + "')",
        test_tmpdir(),
    )
    assert_equal(ran.err, "")
    assert_equal(ran.status, 0)
    assert_equal(ran.out, "n\n3\nlow\n4.5\ntop\n12.5\n")


def main() raises:
    var suite = TestSuite()
    suite.test[test_command_in_each_format]()
    suite.test[test_script_file]()
    suite.test[test_statements_from_the_input]()
    suite^.run()

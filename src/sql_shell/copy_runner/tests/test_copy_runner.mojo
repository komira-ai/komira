# =============================================================================
# copy_runner's cases through the shell and libkomira
# =============================================================================
#
# `run_copy_cases` over cases texts this test writes, on a `SqlShell` over
# libkomira (found on the loader's search path the build gives the test),
# with an input directory and an output directory in its scratch directory.
#
# What each test proves:
#   * test_each_copy_line_runs_and_is_counted: only the lines that start with
#     `COPY (` run, in order, each reading its input from the input directory
#     and writing its destination under the output directory; the counts text
#     is the header and each case's name (its file name up to the first `.`)
#     with the `Count` it answered, exactly.
#   * test_a_refused_copy_names_its_case: a COPY the shell refuses (CSV with
#     COMPRESSION lz4, refused at `bind`) raises the case's name and the
#     shell's whole refusal, `copy_runner: <case> refused: <step>: <reason>`,
#     compared by exact equality, and the line after it does not run.
#   * test_a_destination_with_no_extension_is_refused: a line whose
#     destination has no `.` raises naming the whole line before the shell
#     runs it.
from std.os import makedirs
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from copy_runner import run_copy_cases
from runtime_paths import test_tmpdir
from sql_shell import SqlShell

comptime _WORKERS = 2


def _scratch(name: String) raises -> String:
    """The new scratch directory `name`, holding `in/plain.csv` (a column `k`,
    three rows) and an empty `out/`."""
    var root = test_tmpdir() + "/" + name
    makedirs(root + "/in", exist_ok=True)
    makedirs(root + "/out", exist_ok=True)
    with open(root + "/in/plain.csv", "w") as f:
        f.write("k\n1\n2\n3\n")
    return root^


def _error_of(
    mut shell: SqlShell, cases: String, inputs: String, dest: String
) raises -> String:
    """The error `run_copy_cases` raises over `cases`; fails when it returns."""
    try:
        _ = run_copy_cases(shell, cases, inputs, dest)
    except e:
        return String(e)
    assert_true(False, "run_copy_cases returned, not raised, over: " + cases)
    return String("")


def test_each_copy_line_runs_and_is_counted() raises:
    var root = _scratch("counted")
    var inputs = root + "/in"
    var dest = root + "/out"
    var cases = String(
        "-- a comment line, not a case\n"
        "COPY (SELECT k FROM read_csv('plain.csv')) TO 'all_rows.csv';\n"
        "\n"
        "  COPY (SELECT k FROM read_csv('plain.csv') WHERE k > 1) TO 'two_rows.json';\n"
        "SELECT 1;\n"
    )
    var shell = SqlShell(workers=_WORKERS)
    assert_equal(
        run_copy_cases(shell, cases, inputs, dest),
        String("case\tcount\nall_rows\t3\ntwo_rows\t2\n"),
    )
    assert_true(exists(dest + "/all_rows.csv"))
    assert_true(exists(dest + "/two_rows.json"))


def test_a_refused_copy_names_its_case() raises:
    var root = _scratch("refused")
    var inputs = root + "/in"
    var dest = root + "/out"
    var cases = String(
        "COPY (SELECT k FROM read_csv('plain.csv')) TO 'bad_lz4.csv' (COMPRESSION lz4);\n"
        "COPY (SELECT k FROM read_csv('plain.csv')) TO 'after.csv';\n"
    )
    var shell = SqlShell(workers=_WORKERS)
    assert_equal(
        _error_of(shell, cases, inputs, dest),
        "copy_runner: bad_lz4 refused: bind: COPY_COMPRESSION_UNSUPPORTED: COPY ... TO '"
        + dest
        + "/bad_lz4.csv' (FORMAT csv, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    assert_false(exists(dest + "/after.csv"))


def test_a_destination_with_no_extension_is_refused() raises:
    var root = _scratch("no_extension")
    var inputs = root + "/in"
    var dest = root + "/out"
    var line = String("COPY (SELECT k FROM read_csv('plain.csv')) TO 'no_extension';")
    var shell = SqlShell(workers=_WORKERS)
    assert_equal(
        _error_of(shell, line + "\n", inputs, dest),
        "copy_runner: no destination with an extension in: " + line,
    )
    assert_false(exists(dest + "/no_extension"))


def main() raises:
    var suite = TestSuite()
    suite.test[test_each_copy_line_runs_and_is_counted]()
    suite.test[test_a_refused_copy_names_its_case]()
    suite.test[test_a_destination_with_no_extension_is_refused]()
    suite^.run()

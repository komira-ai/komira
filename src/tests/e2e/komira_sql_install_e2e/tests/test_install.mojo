# =============================================================================
# komira-sql installed from each release artifact into an empty prefix
# =============================================================================
#
# `conda/` is the conda package //src/sql_shell:komira_sql_conda and
# `archive/` the archive //src/sql_shell:komira_sql_archive, each written
# into an empty directory by `komira_pack conda-install` and `komira_pack
# archive-install` (the BUCK file's program_install targets), held there to
# the package's own list of files. The installed `bin/komira-sql` runs with no
# environment but TMPDIR (page.mojo's run_program): no library path, so the
# libkomira and Mojo runtime it loads are the ones its run path finds in the
# prefix's lib/komira-sql/.
#
# What each test proves:
#   * test_the_conda_package_runs_a_query: the installed program answers a
#     grouped query over a CSV file, the exact table text and the exact CSV
#     text, exit 0 and nothing on stderr; libkomira is in lib/komira-sql/.
#   * test_the_archive_runs_a_query: the same, from the archive.
#   * test_the_installed_libkomira_refuses_by_name: a statement the engine
#     refuses while it runs (a cast of 'x' to INTEGER) is refused with the
#     engine's text and step execute, exit 1: the plan ran in the installed
#     libkomira, not only in the shell's own binder.
from std.os import mkdir
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_true

from komira_sql_install_e2e import run_program
from runtime_paths import data_path, test_tmpdir

comptime _QUERY = "SELECT zone, sum(fare) AS fare FROM read_csv('trips.csv') GROUP BY zone ORDER BY zone"


def _work(name: String) raises -> String:
    """A directory of the test's own holding trips.csv."""
    var dir = test_tmpdir() + "/" + name
    mkdir(dir)
    with open(dir + "/trips.csv", "w") as f:
        f.write("zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\n")
    return dir


def _answers_the_query(prefix: String, name: String) raises:
    var program = prefix + "/bin/komira-sql"
    assert_true(exists(prefix + "/lib/komira-sql/libkomira.so"), prefix)
    var dir = _work(name)
    var table = run_program(program, ["-c", _QUERY], "", dir)
    assert_equal(table.err, "")
    assert_equal(table.status, 0)
    assert_equal(
        table.out,
        "+-------+------+\n| zone  | fare |\n+-------+------+\n"
        + "| north | 17.0 |\n| south |  8.0 |\n+-------+------+\n(2 rows)\n",
    )
    var csv = run_program(program, ["--format", "csv", "-c", _QUERY], "", dir)
    assert_equal(csv.err, "")
    assert_equal(csv.status, 0)
    assert_equal(csv.out, "zone,fare\nnorth,17.0\nsouth,8.0\n")


def test_the_conda_package_runs_a_query() raises:
    _answers_the_query(data_path("conda"), "conda")


def test_the_archive_runs_a_query() raises:
    _answers_the_query(data_path("archive"), "archive")


def test_the_installed_libkomira_refuses_by_name() raises:
    var dir = _work("refusal")
    var prefixes = [data_path("conda"), data_path("archive")]
    for prefix in prefixes:
        var ran = run_program(prefix + "/bin/komira-sql", ["-c", "SELECT CAST('x' AS INTEGER) AS n"], "", dir)
        assert_equal(ran.out, "")
        assert_equal(ran.err, "Error: execute: [Processor] Conversion Error: Could not convert string 'x' to INT32\n  step execute\n")
        assert_equal(ran.status, 1)


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_conda_package_runs_a_query]()
    suite.test[test_the_archive_runs_a_query]()
    suite.test[test_the_installed_libkomira_refuses_by_name]()
    suite^.run()

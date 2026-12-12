# =============================================================================
# CREATE TABLE AS through a Parquet file the program removes at exit
# =============================================================================
#
# Runs the `komira-sql` program as a child process (harness.mojo), its TMPDIR
# a directory of this test's own, so the table directory it makes there can
# be seen and seen gone.
#
# What each test proves:
#   * test_a_created_table_answers_as_its_query: the answer of a query of a
#     table made by CREATE TABLE AS equals the answer of the same query over
#     the table's own SELECT, byte for byte in csv; the CREATE answers its
#     row count; CREATE OR REPLACE replaces it; a second CREATE of the same
#     name is refused with TABLE_ALREADY_EXISTS.
#   * test_the_table_directory_is_removed: the table directory is made under
#     the program's TMPDIR and nothing of it is left after the exit, after a
#     refused statement too.
from std.os import listdir, mkdir
from std.testing import TestSuite, assert_equal, assert_true

from komira_sql_shell_e2e import ShellProcess, run_shell
from runtime_paths import test_tmpdir


def _trips() raises -> String:
    var path = test_tmpdir() + "/trips.csv"
    with open(path, "w") as f:
        f.write("zone,fare\nnorth,12.5\nsouth,8.0\nnorth,4.5\neast,3.0\n")
    return path


def _own_tmp(name: String) raises -> String:
    var dir = test_tmpdir() + "/" + name
    mkdir(dir)
    return dir


def test_a_created_table_answers_as_its_query() raises:
    var trips = _trips()
    var made = "SELECT zone, fare FROM read_csv('" + trips + "') WHERE fare > 4"
    var direct = run_shell(
        ["--format", "csv", "-c", "SELECT zone, sum(fare) AS s FROM (" + made + ") GROUP BY zone ORDER BY zone"],
        "",
        test_tmpdir(),
    )
    assert_equal(direct.err, "")
    assert_equal(direct.status, 0)
    var through = run_shell(
        [
            "--format", "csv", "-c",
            "CREATE TABLE big AS " + made + ";"
            + "SELECT zone, sum(fare) AS s FROM big GROUP BY zone ORDER BY zone",
        ],
        "",
        test_tmpdir(),
    )
    assert_equal(through.err, "")
    assert_equal(through.status, 0)
    assert_equal(through.out, "Count\n3\n" + direct.out)

    var replaced = run_shell(
        [
            "--format", "csv", "-c",
            "CREATE TABLE t AS " + made + ";"
            + "CREATE OR REPLACE TABLE t AS SELECT zone FROM t WHERE fare > 10;"
            + "SELECT * FROM t;"
            + "CREATE TABLE t AS SELECT 1 AS one FROM t",
        ],
        "",
        test_tmpdir(),
    )
    assert_equal(replaced.status, 1)
    assert_equal(replaced.out, "Count\n3\nCount\n1\nzone\nnorth\n")
    assert_equal(
        replaced.err,
        "Error: bind: TABLE_ALREADY_EXISTS: CREATE TABLE t AS names a table this"
        " session already holds; write CREATE OR REPLACE TABLE to replace it\n"
        + "  step bind, code TABLE_ALREADY_EXISTS\n",
    )


def test_the_table_directory_is_removed() raises:
    var trips = _trips()
    var tmp = _own_tmp("ctas_tmp")
    var p = ShellProcess(["--format", "csv"], tmp)
    p.write("CREATE TABLE t AS SELECT * FROM read_csv('" + trips + "');\n")
    p.read_until("Count\n4\n")
    var names = listdir(tmp)
    assert_equal(len(names), 1)
    assert_true(names[0].startswith("komira-sql-"), names[0])
    assert_equal(len(listdir(tmp + "/" + names[0])), 1)
    p.write("SELECT nope FROM t;\n")
    var ran = p.finish()
    assert_equal(ran.status, 0)
    assert_true(ran.err.startswith("Error: bind: "), ran.err)
    assert_equal(len(listdir(tmp)), 0)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_created_table_answers_as_its_query]()
    suite.test[test_the_table_directory_is_removed]()
    suite^.run()

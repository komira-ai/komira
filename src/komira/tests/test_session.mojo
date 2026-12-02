"""komira's Session against libkomira itself: queries that answer.

Each test writes its input with SQL's `COPY (...) TO` under the test's scratch
directory, through a session, as a user's program can.

What it holds:
- one binding and one query print exactly the table the README shows, and the
  Result's rows, columns and names are those of the answer;
- a glob binds every file it matches; a CSV file is read through `read_csv` in
  the SQL; binding a name again replaces it; two sessions share no table;
- an answer of no rows prints its columns and `0 rows`, and one of more than
  20 rows prints the first 20 and names the rest;
- the cells of each type print as their values, a NULL as `NULL`;
- a session made with options runs queries, and an engine answers queries
  after one of them was refused.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import Session, files
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


comptime _TRIPS = "SELECT 'Paris' AS city, 8.5 AS fare UNION ALL SELECT 'Lyon', 12.0 UNION ALL SELECT 'Lyon', 30.25"


def _write_trips(mut session: Session, path: String) raises:
    var wrote = session.sql("COPY (" + String(_TRIPS) + ") TO '" + path + "'")
    assert_equal(wrote.num_rows(), 1)


def test_one_binding_one_query_prints_the_table() raises:
    var dir = _scratch("one")
    var session = Session()
    _write_trips(session, dir + "/trips.parquet")
    session.add_sql_binding("trips", files(dir + "/trips.parquet"))
    var result = session.sql("SELECT city, count(*) AS trips FROM trips GROUP BY city ORDER BY city")
    assert_equal(
        String(result),
        String("+-------+-------+\n")
        + "| city  | trips |\n"
        + "| str   | i64   |\n"
        + "+-------+-------+\n"
        + "| Lyon  |     2 |\n"
        + "| Paris |     1 |\n"
        + "+-------+-------+\n"
        + "2 rows",
    )
    assert_equal(result.num_rows(), 2)
    assert_equal(result.num_columns(), 2)
    var names = result.column_names()
    assert_equal(names[0], "city")
    assert_equal(names[1], "trips")
    assert_equal(result.table().num_rows(), 2)


def test_a_glob_binds_every_file() raises:
    var dir = _scratch("glob")
    var session = Session()
    _write_trips(session, dir + "/a.parquet")
    _write_trips(session, dir + "/b.parquet")
    session.add_sql_binding("trips", files(dir + "/*.parquet"))
    var result = session.sql("SELECT count(*) AS n FROM trips")
    assert_equal(result.table().value_i64(0, 0), 6)


def test_a_csv_file_is_read_through_read_csv() raises:
    var dir = _scratch("csv")
    var session = Session()
    var wrote = session.sql("COPY (" + String(_TRIPS) + ") TO '" + dir + "/trips.csv'")
    assert_equal(wrote.num_rows(), 1)
    var result = session.sql("SELECT count(*) AS n FROM read_csv('" + dir + "/trips.csv') WHERE city = 'Lyon'")
    assert_equal(result.table().value_i64(0, 0), 2)


def test_binding_a_name_again_replaces_it() raises:
    var dir = _scratch("again")
    var session = Session()
    _write_trips(session, dir + "/three.parquet")
    _ = session.sql("COPY (SELECT 'Nice' AS city, 1.0 AS fare) TO '" + dir + "/one.parquet'")
    session.add_sql_binding("trips", files(dir + "/three.parquet"))
    assert_equal(session.sql("SELECT count(*) AS n FROM trips").table().value_i64(0, 0), 3)
    session.add_sql_binding("trips", files(dir + "/one.parquet"))
    assert_equal(session.sql("SELECT count(*) AS n FROM trips").table().value_i64(0, 0), 1)


def _sql_refusal(mut session: Session, query: String) -> KomiraError:
    try:
        _ = session.sql(query)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered: " + query)


def test_two_sessions_share_no_table() raises:
    var dir = _scratch("two")
    var first = Session()
    var second = Session()
    _write_trips(first, dir + "/trips.parquet")
    first.add_sql_binding("trips", files(dir + "/trips.parquet"))
    assert_equal(first.sql("SELECT count(*) AS n FROM trips").table().value_i64(0, 0), 3)
    var e = _sql_refusal(second, "SELECT count(*) AS n FROM trips")
    assert_true(e.stage == Stage.BIND, String(e))


def test_an_answer_of_no_rows_prints_its_columns() raises:
    var session = Session()
    assert_equal(
        String(session.sql("SELECT 'a' AS city WHERE 1 = 0")),
        String("+------+\n| city |\n| str  |\n+------+\n+------+\n0 rows"),
    )


def test_more_than_twenty_rows_print_twenty() raises:
    var session = Session()
    var query = String("SELECT 0 AS n")
    for i in range(1, 25):
        query += " UNION ALL SELECT " + String(i)
    var text = String(session.sql("SELECT n FROM (" + query + ") ORDER BY n"))
    assert_true(text.endswith("|  19 |\n+-----+\n25 rows (showing 20, ... 5 more rows)"), text)


def test_each_type_prints_its_values() raises:
    var session = Session()
    var result = session.sql(
        "SELECT CAST(7 AS INTEGER) AS i, CAST(8 AS BIGINT) AS l, CAST(1.5 AS REAL) AS r, CAST(2.25 AS DOUBLE) AS d,"
        + " true AS b, 'x' AS s, CASE WHEN 1 = 0 THEN CAST(1 AS BIGINT) END AS z"
    )
    assert_equal(
        String(result),
        String("+-----+-----+-----+------+------+-----+------+\n")
        + "| i   | l   | r   | d    | b    | s   | z    |\n"
        + "| i32 | i64 | f32 | f64  | bool | str | i64  |\n"
        + "+-----+-----+-----+------+------+-----+------+\n"
        + "|   7 |   8 | 1.5 | 2.25 | true | x   | NULL |\n"
        + "+-----+-----+-----+------+------+-----+------+\n"
        + "1 rows",
    )
    assert_equal(
        String(session.sql("SELECT false AS b")),
        String("+-------+\n| b     |\n| bool  |\n+-------+\n| false |\n+-------+\n1 rows"),
    )


def test_a_session_with_options_runs_queries() raises:
    var session = Session(threads=2, memory_limit=1 << 30)
    assert_equal(session.sql("SELECT 41 + 1 AS n").table().value_i64(0, 0), 42)
    var only_threads = Session(threads=1)
    assert_equal(only_threads.sql("SELECT 1 AS n").num_rows(), 1)


def test_a_session_answers_after_a_refusal() raises:
    var session = Session()
    var e = _sql_refusal(session, "SELEC 1")
    assert_true(e.stage == Stage.PARSE, String(e))
    assert_equal(session.sql("SELECT CAST(2 AS BIGINT) AS n").table().value_i64(0, 0), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

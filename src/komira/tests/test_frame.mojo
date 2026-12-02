"""komira's LazyFrame against libkomira itself: polars-shaped queries over a
local Parquet file, run as logical plans.

Each test writes its input with SQL's `COPY (...) TO` under the test's scratch
directory, through a session, as a user's program can.

What it holds:
- the README's first program prints exactly its table, and gives the same text
  as the same query in SQL; `komira.len()` counts a group's rows;
- with_columns replaces a column in place and adds one after, and select picks
  columns by name and by expression;
- filter joins several predicates, with `~`, `==` on a string, and `|`;
- a select of aggregates only is one row (mean, min, max, count), and a sum of
  no rows is 0;
- sort orders descending, NULLs first by default and last on request, and head
  keeps the first rows;
- a frame is a value: a verb leaves the frame it was called on as it was;
- what collect refuses: a missing file (the library's refusal at BIND), an
  unknown column (COLUMN_NOT_FOUND, naming the columns), and scan_parquet a
  URL (ARGUMENT_INVALID).
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

import komira
from komira import LazyFrame, Session, col, files, scan_parquet
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


comptime _TRIPS = (
    "SELECT 'Paris' AS city, CAST(8.5 AS DOUBLE) AS fare, CAST(1 AS BIGINT) AS n"
    + " UNION ALL SELECT 'Lyon', CAST(12.0 AS DOUBLE), CAST(2 AS BIGINT)"
    + " UNION ALL SELECT 'Lyon', CAST(30.25 AS DOUBLE), CAST(3 AS BIGINT)"
)


def _trips(name: String) raises -> String:
    var path = _scratch(name) + "/trips.parquet"
    var session = Session()
    _ = session.sql("COPY (" + String(_TRIPS) + ") TO '" + path + "'")
    return path


def test_the_first_program_prints_its_table() raises:
    var path = _trips("first")
    var trips = scan_parquet(path)
    var result = (
        trips.filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
    var text = String("+-------+-------+-------+\n")
    text += "| city  | total | trips |\n"
    text += "| str   | f64   | i64   |\n"
    text += "+-------+-------+-------+\n"
    text += "| Lyon  | 42.25 |     2 |\n"
    text += "| Paris |   8.5 |     1 |\n"
    text += "+-------+-------+-------+\n"
    text += "2 rows"
    assert_equal(String(result), text)
    var session = Session()
    session.add_sql_binding("trips", files(path))
    var sql = session.sql(
        "SELECT city, sum(fare) AS total, count(fare) AS trips FROM trips WHERE fare > 5.0 GROUP BY city ORDER BY city"
    )
    assert_equal(String(sql), text)


def test_with_columns_and_select() raises:
    var trips = scan_parquet(_trips("with"))
    var result = (
        trips.with_columns((col("fare") * 2).alias("double"), col("n") + 1)
        .select("city", "double", "n")
        .sort("n")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-------+--------+-----+\n")
        + "| city  | double | n   |\n"
        + "| str   | f64    | i64 |\n"
        + "+-------+--------+-----+\n"
        + "| Paris |   17.0 |   2 |\n"
        + "| Lyon  |   24.0 |   3 |\n"
        + "| Lyon  |   60.5 |   4 |\n"
        + "+-------+--------+-----+\n"
        + "3 rows",
    )
    var picked = trips.select(col("city"), (col("n") * 10).alias("tens")).sort("tens").head(1).collect()
    assert_equal(
        String(picked),
        String("+-------+------+\n| city  | tens |\n| str   | i64  |\n+-------+------+\n| Paris |   10 |\n+-------+------+\n1 rows"),
    )


def test_filter_joins_its_predicates() raises:
    var trips = scan_parquet(_trips("filter"))
    var one = trips.filter(col("city") == "Lyon", ~(col("n") == 2)).select("fare").collect()
    assert_equal(String(one), String("+-------+\n| fare  |\n| f64   |\n+-------+\n| 30.25 |\n+-------+\n1 rows"))
    var two = trips.filter((col("n") == 1) | (col("n") == 3)).sort("n").select("n").collect()
    assert_equal(String(two), String("+-----+\n| n   |\n| i64 |\n+-----+\n|   1 |\n|   3 |\n+-----+\n2 rows"))


def test_a_select_of_aggregates_is_one_row() raises:
    var trips = scan_parquet(_trips("aggregates"))
    var result = trips.select(
        col("n").mean().alias("m"),
        col("n").min(),
        col("n").max().alias("top"),
        col("city").count(),
    ).collect()
    var rows = trips.group_by("city").agg(komira.len()).sort("city").collect()
    assert_equal(
        String(rows),
        String("+-------+-----+\n| city  | len |\n| str   | i64 |\n+-------+-----+\n| Lyon  |   2 |\n| Paris |   1 |\n+-------+-----+\n2 rows"),
    )
    assert_equal(
        String(result),
        String("+-----+-----+-----+------+\n")
        + "| m   | n   | top | city |\n"
        + "| f64 | i64 | i64 | i64  |\n"
        + "+-----+-----+-----+------+\n"
        + "| 2.0 |   1 |   3 |    3 |\n"
        + "+-----+-----+-----+------+\n"
        + "1 rows",
    )
    var none = trips.filter(col("n") > 10).select(col("n").sum()).collect()
    assert_equal(String(none), String("+-----+\n| n   |\n| i64 |\n+-----+\n|   0 |\n+-----+\n1 rows"))


def test_sort_orders_and_places_nulls() raises:
    var trips = scan_parquet(_trips("sort"))
    var top = trips.sort("fare", descending=True).head(2).select("fare").collect()
    assert_equal(String(top), String("+-------+\n| fare  |\n| f64   |\n+-------+\n| 30.25 |\n|  12.0 |\n+-------+\n2 rows"))
    var path = _scratch("nulls") + "/k.parquet"
    var session = Session()
    _ = session.sql(
        "COPY (SELECT CAST(1 AS BIGINT) AS k UNION ALL SELECT CASE WHEN 1 = 0 THEN CAST(0 AS BIGINT) END"
        + " UNION ALL SELECT CAST(2 AS BIGINT)) TO '" + path + "'"
    )
    var k = scan_parquet(path)
    var head = String("+------+\n| k    |\n| i64  |\n+------+\n")
    assert_equal(String(k.sort("k").collect()), head + "| NULL |\n|    1 |\n|    2 |\n+------+\n3 rows")
    assert_equal(String(k.sort("k", nulls_last=True).collect()), head + "|    1 |\n|    2 |\n| NULL |\n+------+\n3 rows")
    assert_equal(
        String(k.sort("k", descending=True, nulls_last=True).collect()), head + "|    2 |\n|    1 |\n| NULL |\n+------+\n3 rows"
    )


def test_a_frame_is_a_value() raises:
    var trips = scan_parquet(_trips("value"))
    var lyon = trips.filter(col("city") == "Lyon")
    assert_equal(trips.collect().num_rows(), 3)
    assert_equal(lyon.collect().num_rows(), 2)


def _collect_refusal(frame: LazyFrame) -> KomiraError:
    try:
        _ = frame.collect()
    except e:
        return e^
    return KomiraError(Stage.SETUP, "collected")


def test_what_collect_refuses() raises:
    var dir = _scratch("refusals")
    var e = _collect_refusal(scan_parquet(dir + "/nosuch.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.step.value(), "bind")
    var trips = scan_parquet(_trips("refusals"))
    e = _collect_refusal(trips.select("nosuch"))
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "COLUMN_NOT_FOUND")
    assert_equal(String(e), 'column "nosuch" not found; the columns are: city, fare, n')


def test_scan_parquet_reads_local_files() raises:
    var why = String("")
    try:
        _ = scan_parquet("s3://bucket/t.parquet")
    except e:
        assert_equal(e.code.value(), "ARGUMENT_INVALID")
        why = String(e)
    assert_equal(why, "scan_parquet reads local files; s3://bucket/t.parquet is a URL")
    why = ""
    try:
        _ = scan_parquet("")
    except e:
        why = String(e)
    assert_equal(why, "location is empty")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

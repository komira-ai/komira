"""komira's frames against libkomira itself: queries that answer, and the
engine a frame runs in.

Each test writes its input as CSV text under the test's scratch directory and
turns it into Parquet with `scan_csv(...).sink_parquet(...)`, as a user's
program can.

What it holds:
- one frame query prints exactly its table, and the Result's rows, columns and
  names are those of the answer;
- a glob reads every file it matches; a CSV file is read by scan_csv; a frame
  reads its files when it is collected, so a file written again between two
  collects gives the new rows; two frames collected one after the other each
  answer their own rows;
- an answer of no rows prints its columns and `0 rows`, and one of more than
  20 rows prints the first 20 and names the rest;
- the cells of each type print as their values, a NULL as `NULL`;
- an engine made with options runs a frame's plan, and an engine answers a
  plan after the library refused one.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

import komira
from komira import LazyFrame, col, lit, scan_csv, scan_parquet
from komira._run import run_frame
from komira._session import Session
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


comptime _TRIPS = "city,fare\nParis,8.5\nLyon,12.0\nLyon,30.25\n"


def _csv(dir: String, name: String, text: String) raises -> String:
    var path = dir + "/" + name + ".csv"
    with open(path, "w") as f:
        f.write(text)
    return path


def _parquet(dir: String, name: String, text: String) raises -> String:
    """Writes `text` to `<dir>/<name>.csv`, then its rows to
    `<dir>/<name>.parquet` with sink_parquet, and returns the Parquet path."""
    var path = dir + "/" + name + ".parquet"
    scan_csv(_csv(dir, name, text)).sink_parquet(path)
    return path


def test_one_frame_query_prints_the_table() raises:
    var dir = _scratch("one")
    var trips = scan_parquet(_parquet(dir, "trips", _TRIPS))
    var result = trips.group_by("city").agg(komira.len().alias("trips")).sort("city").collect()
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


def test_a_glob_reads_every_file() raises:
    var dir = _scratch("glob")
    _ = _parquet(dir, "a", _TRIPS)
    _ = _parquet(dir, "b", _TRIPS)
    var result = scan_parquet(dir + "/*.parquet").select(komira.len().alias("n")).collect()
    assert_equal(result.table().value_i64(0, 0), 6)


def test_a_csv_file_is_read_by_scan_csv() raises:
    var dir = _scratch("csv")
    var result = scan_csv(_csv(dir, "trips", _TRIPS)).filter(col("city") == "Lyon").select(komira.len().alias("n")).collect()
    assert_equal(result.table().value_i64(0, 0), 2)


def _rows(frame: LazyFrame) raises -> Int:
    return Int(frame.select(komira.len().alias("n")).collect().table().value_i64(0, 0))


def test_a_frame_reads_its_files_when_collected() raises:
    var dir = _scratch("again")
    var path = _parquet(dir, "trips", _TRIPS)
    var trips = scan_parquet(path)
    assert_equal(_rows(trips), 3)
    scan_csv(_csv(dir, "one", "city,fare\nNice,1.0\n")).sink_parquet(path)
    assert_equal(_rows(trips), 1)


def test_two_frames_collected_one_after_the_other() raises:
    var dir = _scratch("two")
    var three = scan_parquet(_parquet(dir, "three", _TRIPS))
    var one = scan_parquet(_parquet(dir, "one", "city,fare\nNice,1.0\n"))
    assert_equal(_rows(three), 3)
    assert_equal(_rows(one), 1)
    assert_equal(_rows(three), 3)
    assert_equal(one.collect().table().value_str(0, 0), "Nice")


def test_an_answer_of_no_rows_prints_its_columns() raises:
    var dir = _scratch("none")
    var trips = scan_parquet(_parquet(dir, "trips", _TRIPS))
    assert_equal(
        String(trips.filter(col("fare") < 0.0).select("city").collect()),
        String("+------+\n| city |\n| str  |\n+------+\n+------+\n0 rows"),
    )


def test_more_than_twenty_rows_print_twenty() raises:
    var dir = _scratch("many")
    var text = String("n\n")
    for i in range(25):
        text += String(24 - i) + "\n"
    var result = scan_parquet(_parquet(dir, "n", text)).sort("n").collect()
    var printed = String(result)
    assert_true(printed.endswith("|  19 |\n+-----+\n25 rows (showing 20, ... 5 more rows)"), printed)


def test_each_type_prints_its_values() raises:
    var dir = _scratch("types")
    var row = scan_parquet(_parquet(dir, "row", "i,l,r,d,s\n7,8,1.5,2.25,x\n"))
    var result = row.select(
        col("i").cast("int32"),
        col("l"),
        col("r").cast("float32"),
        col("d"),
        lit(True).alias("b"),
        col("s"),
        col("s").cast("int64", strict=False).alias("z"),
    ).collect()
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
        String(row.with_columns(lit(False).alias("b")).select("b").collect()),
        String("+-------+\n| b     |\n| bool  |\n+-------+\n| false |\n+-------+\n1 rows"),
    )


def test_a_session_with_options_runs_a_plan() raises:
    var dir = _scratch("options")
    var frame = scan_csv(_csv(dir, "n", "n\n41\n")).select(col("n") + 1)
    var session = Session(threads=2, memory_limit=1 << 30)
    assert_equal(run_frame(session._lib, session._ctx, frame._query.scan.value(), frame._query.verbs).table().value_i64(0, 0), 42)
    var only_threads = Session(threads=1)
    assert_equal(run_frame(only_threads._lib, only_threads._ctx, frame._query.scan.value(), frame._query.verbs).num_rows(), 1)


def _run_refusal(session: Session, frame: LazyFrame) -> KomiraError:
    try:
        _ = run_frame(session._lib, session._ctx, frame._query.scan.value(), frame._query.verbs)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_session_answers_after_a_refusal() raises:
    var dir = _scratch("after")
    var session = Session()
    var e = _run_refusal(session, scan_parquet(dir + "/absent.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.status.value(), -3)
    var frame = scan_csv(_csv(dir, "n", "n\n2\n"))
    assert_equal(run_frame(session._lib, session._ctx, frame._query.scan.value(), frame._query.verbs).table().value_i64(0, 0), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

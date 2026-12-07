"""komira's `Expr.is_between` against libkomira itself, over a CSV file with
NULLs.

Each test writes its input as text under the test's scratch directory and
checks the answer against a committed table: its column names, its column
types and its cells. The answers are the pinned DuckDB's answers to the same
SQL, committed in python/tests/range_join/cases/ as `<case>.rows.json`: the
cases between_both, between_neither, between_left, between_right,
between_as_a_column, between_float_column_integer_bounds,
between_integer_column_float_bounds, between_bounds_reversed and
between_column_bounds.

What it holds:
- `closed` "both", "none", "left" and "right" keep the rows the SQL
  comparisons `>=`/`>` and `<=`/`<` keep, at both ends of the range (the
  rows at 10 and at 25 are in or out as `closed` says);
- as a column under with_columns the answer is a Boolean that is NULL for a
  NULL value (row 6) and false for a value outside the range (rows 1, 5, 7
  and 8);
- a Float64 column with Int bounds and an Int64 column with Float64 bounds
  compare as numbers;
- bounds in the wrong order keep no row;
- bounds that are columns are compared row by row, and a row with a NULL
  bound is not kept.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal

from komira import LazyFrame, col, scan_csv


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


# Row 5 has no level, row 6 no reading; the readings 10 and 25 are the ends of
# the range the tests ask for, and 19 and 29 are what the level and id columns
# bound in the last test.
comptime _CSV = "id,reading,level\n1,5,0.5\n2,10,1.0\n3,19,19.5\n4,25,2.5\n5,40,\n6,,3.0\n7,0,-1.0\n8,29,29.0\n9,15,12.0\n"


def _readings(name: String) raises -> LazyFrame:
    var path = _scratch(name) + "/readings.csv"
    with open(path, "w") as f:
        f.write(_CSV)
    return scan_csv(path)


def _ids(text: String) -> String:
    """The table of one i64 column `id` holding `text`'s lines."""
    var rows = text.split(",")
    var out = String("+-----+\n| id  |\n| i64 |\n+-----+\n")
    for r in rows:
        out += "|   " + String(r) + " |\n"
    return out + "+-----+\n" + String(len(rows)) + " rows"


def test_between_both() raises:
    var readings = _readings("both")
    assert_equal(String(readings.filter(col("reading").is_between(10, 25)).sort("id").select("id").collect()), _ids("2,3,4,9"))
    assert_equal(
        String(readings.filter(col("reading").is_between(10, 25, closed="both")).sort("id").select("id").collect()),
        _ids("2,3,4,9"),
    )


def test_between_neither() raises:
    var readings = _readings("neither")
    assert_equal(
        String(readings.filter(col("reading").is_between(10, 25, closed="none")).sort("id").select("id").collect()), _ids("3,9")
    )


def test_between_left() raises:
    var readings = _readings("left")
    assert_equal(
        String(readings.filter(col("reading").is_between(10, 25, closed="left")).sort("id").select("id").collect()),
        _ids("2,3,9"),
    )


def test_between_right() raises:
    var readings = _readings("right")
    assert_equal(
        String(readings.filter(col("reading").is_between(10, 25, closed="right")).sort("id").select("id").collect()),
        _ids("3,4,9"),
    )


def test_between_as_a_column() raises:
    var result = (
        _readings("column")
        .with_columns(col("reading").is_between(10, 25).alias("inside"))
        .sort("id")
        .select("id", "inside")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+--------+\n")
        + "| id  | inside |\n"
        + "| i64 | bool   |\n"
        + "+-----+--------+\n"
        + "|   1 | false  |\n"
        + "|   2 | true   |\n"
        + "|   3 | true   |\n"
        + "|   4 | true   |\n"
        + "|   5 | false  |\n"
        + "|   6 | NULL   |\n"
        + "|   7 | false  |\n"
        + "|   8 | false  |\n"
        + "|   9 | true   |\n"
        + "+-----+--------+\n"
        + "9 rows",
    )


def test_between_float_column_integer_bounds() raises:
    var readings = _readings("float_column")
    assert_equal(String(readings.filter(col("level").is_between(1, 3)).sort("id").select("id").collect()), _ids("2,4,6"))


def test_between_integer_column_float_bounds() raises:
    var readings = _readings("integer_column")
    assert_equal(
        String(readings.filter(col("reading").is_between(9.5, 19.5)).sort("id").select("id").collect()), _ids("2,3,9")
    )


def test_between_bounds_reversed() raises:
    var readings = _readings("reversed")
    assert_equal(
        String(readings.filter(col("reading").is_between(25, 10)).sort("id").select("id").collect()),
        String("+-----+\n| id  |\n| i64 |\n+-----+\n+-----+\n0 rows"),
    )


def test_between_column_bounds() raises:
    var readings = _readings("column_bounds")
    assert_equal(
        String(readings.filter(col("reading").is_between(col("id"), col("level"))).sort("id").select("id").collect()),
        _ids("3,8"),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

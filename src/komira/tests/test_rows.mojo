"""komira's row and NULL verbs against libkomira itself: `drop_nulls`,
`unique`, and the expressions `is_null`, `is_not_null`, `fill_null` and
`cast`, over a CSV file with NULLs.

Each test writes its input as text under the test's scratch directory and
checks the answer against a committed table: its column names, its column
types and its cells.

What it holds:
- drop_nulls keeps the rows with no NULL in every column, in one column, and
  in a list of columns, and every row for an empty list;
- is_null and is_not_null are Booleans that are never NULL; fill_null with an
  Int literal fills an Int64 column as Int64 and a Float64 column as Float64,
  in place under with_columns;
- cast truncates a float to an integer, writes an integer as a string, widens
  an integer to a float, gives NULL for a value that does not convert with
  `strict=False`, and narrows to Int32, which fill_null keeps as Int32; a
  value that does not convert fails the query with the default `strict`;
- unique keeps one row per distinct row, one per value of a subset, and with
  `keep="none"` only the rows whose value no other row has; a NULL equals a
  NULL, so two rows with a NULL fare are one value.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, col, scan_csv


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


# Rows 2 and 5 have no fare, row 3 no n; rows 1 and 4 are one city and fare,
# and so are rows 2 and 5 (Lyon, no fare).
comptime _CSV = "id,city,fare,n\n1,Paris,8.5,1\n2,Lyon,,2\n3,Lyon,30.25,\n4,Paris,8.5,1\n5,Lyon,,3\n"


def _trips(name: String) raises -> LazyFrame:
    var path = _scratch(name) + "/trips.csv"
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


def test_drop_nulls_keeps_the_rows_with_no_null() raises:
    var trips = _trips("drop_nulls")
    assert_equal(String(trips.drop_nulls().sort("id").select("id").collect()), _ids("1,4"))
    assert_equal(String(trips.drop_nulls("fare").sort("id").select("id").collect()), _ids("1,3,4"))
    assert_equal(String(trips.drop_nulls(["n", "fare"]).sort("id").select("id").collect()), _ids("1,4"))
    var none = List[String]()
    assert_equal(String(trips.drop_nulls(none).sort("id").select("id").collect()), _ids("1,2,3,4,5"))


def test_is_null_and_fill_null() raises:
    var result = (
        _trips("nulls")
        .with_columns(
            col("fare").is_null().alias("no_fare"),
            col("n").is_not_null().alias("has_n"),
            col("n").fill_null(0),
            col("fare").fill_null(0),
        )
        .sort("id")
        .select("id", "fare", "n", "no_fare", "has_n")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+-----+---------+-------+\n")
        + "| id  | fare  | n   | no_fare | has_n |\n"
        + "| i64 | f64   | i64 | bool    | bool  |\n"
        + "+-----+-------+-----+---------+-------+\n"
        + "|   1 |   8.5 |   1 | false   | true  |\n"
        + "|   2 |   0.0 |   2 | true    | true  |\n"
        + "|   3 | 30.25 |   0 | false   | false |\n"
        + "|   4 |   8.5 |   1 | false   | true  |\n"
        + "|   5 |   0.0 |   3 | true    | true  |\n"
        + "+-----+-------+-----+---------+-------+\n"
        + "5 rows",
    )


def test_cast() raises:
    var trips = _trips("cast")
    var result = (
        trips.select(
            col("id"),
            col("fare").cast("int64").alias("whole"),
            col("n").cast("string").alias("text"),
            col("id").cast("float64").alias("real"),
            col("city").cast("int64", strict=False).alias("none"),
            col("n").cast("int32").fill_null(0).alias("filled"),
        )
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+------+------+------+--------+\n")
        + "| id  | whole | text | real | none | filled |\n"
        + "| i64 | i64   | str  | f64  | i64  | i32    |\n"
        + "+-----+-------+------+------+------+--------+\n"
        + "|   1 |     8 | 1    |  1.0 | NULL |      1 |\n"
        + "|   2 |  NULL | 2    |  2.0 | NULL |      2 |\n"
        + "|   3 |    30 | NULL |  3.0 | NULL |      0 |\n"
        + "|   4 |     8 | 1    |  4.0 | NULL |      1 |\n"
        + "|   5 |  NULL | 3    |  5.0 | NULL |      3 |\n"
        + "+-----+-------+------+------+------+--------+\n"
        + "5 rows",
    )
    var failed = False
    try:
        _ = trips.select(col("city").cast("int64")).collect()
    except:
        failed = True
    assert_true(failed)


def test_unique() raises:
    var trips = _trips("unique")
    assert_equal(
        String(trips.select("city", "fare").unique().sort("city", "fare").collect()),
        String("+-------+-------+\n| city  | fare  |\n| str   | f64   |\n+-------+-------+\n")
        + "| Lyon  |  NULL |\n| Lyon  | 30.25 |\n| Paris |   8.5 |\n+-------+-------+\n3 rows",
    )
    assert_equal(String(trips.unique(["city", "fare"], keep="none").select("id").collect()), _ids("3"))
    assert_equal(
        String(trips.unique("fare").select("fare").sort("fare").collect()),
        String("+-------+\n| fare  |\n| f64   |\n+-------+\n|  NULL |\n|   8.5 |\n| 30.25 |\n+-------+\n3 rows"),
    )
    assert_equal(
        String(trips.select("city").sort("city").unique().sort("city").collect()),
        String("+-------+\n| city  |\n| str   |\n+-------+\n| Lyon  |\n| Paris |\n+-------+\n2 rows"),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

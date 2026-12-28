"""komira's `when(...).then(...).otherwise(...)`, `over`, the aggregates a
row-wise verb broadcasts, and `rank`, against libkomira itself, over a CSV
file with NULLs and ties.

Each test writes its input under the test's scratch directory and checks the
answer against a committed table: its column names, its column types and its
cells.

What it holds:
- `when` gives the value of the first branch whose condition is true; a
  NULL condition is not true, so a NULL falls through to the next branch or
  to `otherwise`; `then(None)` gives NULL; two Int literals are an Int32, an
  Int64 column beside a Float64 one a Float64;
- an aggregate inside `over(...)` is its partition's, on every row of the
  partition: `sum` is 0 over a partition of NULLs (polars' sum of no
  values), `mean` and `max` are NULL there, `count` counts the values that
  are not NULL and `len()` the rows;
- an aggregate beside a column, in `select`, is broadcast over the rows, and
  one in a `filter` predicate is compared row by row;
- `rank` by "average", "min", "max" and "dense", descending, and inside
  `over`, over values with ties and NULLs: tied values share their rank as
  each method says, and a NULL ranks NULL;
- `rank("ordinal")` numbers the values one by one, ties in the frame's sort
  or, inside `over`, in its `order_by`, and a NULL ranks NULL;
- a sorted frame keeps its order through a window (the sort is applied again
  on top), also after `head`;
- a refusal reaches `collect` as a KomiraError with its code and stage.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, col, scan_csv, when
from komira import len as count_rows
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


# Groups a (n: 10, 20, NULL), b (5, 5: a tie) and c (NULL only); x has a NULL
# in a and in c.
comptime _CSV = "id,g,n,x\n1,a,10,1.5\n2,a,20,\n3,a,,2.5\n4,b,5,4.0\n5,b,5,0.5\n6,c,,\n"


def _frame(name: String) raises -> LazyFrame:
    var path = _scratch(name) + "/rows.csv"
    with open(path, "w") as f:
        f.write(_CSV)
    return scan_csv(path)


def test_when_takes_the_first_true_branch() raises:
    var size = (
        when(col("n") >= 15).then("big")
        .when(col("n") >= 8).then("mid")
        .when(col("n").is_null()).then(None)
        .otherwise("small")
    )
    var result = (
        _frame("when")
        .with_columns(
            size.alias("size"),
            when(col("n") > 6).then(1).otherwise(0).alias("over6"),
            when(col("x") > 1.0).then(col("n")).otherwise(col("x")).alias("mixed"),
        )
        .sort("id")
        .select("id", "size", "over6", "mixed")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+-------+-------+\n")
        + "| id  | size  | over6 | mixed |\n"
        + "| i64 | str   | i32   | f64   |\n"
        + "+-----+-------+-------+-------+\n"
        + "|   1 | mid   |     1 |  10.0 |\n"
        + "|   2 | big   |     1 |  NULL |\n"
        + "|   3 | NULL  |     0 |  NULL |\n"
        + "|   4 | small |     0 |   5.0 |\n"
        + "|   5 | small |     0 |   0.5 |\n"
        + "|   6 | NULL  |     0 |  NULL |\n"
        + "+-----+-------+-------+-------+\n"
        + "6 rows",
    )


def test_aggregates_over_a_partition() raises:
    var result = (
        _frame("over")
        .with_columns(
            col("n").sum().over("g").alias("total"),
            col("x").mean().over("g").alias("mean"),
            col("n").count().over("g").alias("count"),
            count_rows().over("g").alias("rows"),
            col("n").max().over("g").alias("top"),
        )
        .sort("id")
        .select("id", "total", "mean", "count", "rows", "top")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+------+-------+------+------+\n")
        + "| id  | total | mean | count | rows | top  |\n"
        + "| i64 | i64   | f64  | i64   | i64  | i64  |\n"
        + "+-----+-------+------+-------+------+------+\n"
        + "|   1 |    30 |  2.0 |     2 |    3 |   20 |\n"
        + "|   2 |    30 |  2.0 |     2 |    3 |   20 |\n"
        + "|   3 |    30 |  2.0 |     2 |    3 |   20 |\n"
        + "|   4 |    10 | 2.25 |     2 |    2 |    5 |\n"
        + "|   5 |    10 | 2.25 |     2 |    2 |    5 |\n"
        + "|   6 |     0 | NULL |     0 |    1 | NULL |\n"
        + "+-----+-------+------+-------+------+------+\n"
        + "6 rows",
    )


def test_a_broadcast_aggregate() raises:
    var rows = _frame("broadcast")
    var result = (
        rows.filter(col("n").is_not_null())
        .select(col("id"), col("n").sum().alias("total"), count_rows().alias("rows"))
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+------+\n")
        + "| id  | total | rows |\n"
        + "| i64 | i64   | i64  |\n"
        + "+-----+-------+------+\n"
        + "|   1 |    40 |    4 |\n"
        + "|   2 |    40 |    4 |\n"
        + "|   4 |    40 |    4 |\n"
        + "|   5 |    40 |    4 |\n"
        + "+-----+-------+------+\n"
        + "4 rows",
    )
    # The rows that hold their group's largest n: a NULL largest keeps none.
    var top = rows.filter(col("n") == col("n").max().over("g")).select("id").sort("id").collect()
    assert_equal(
        String(top),
        String("+-----+\n| id  |\n| i64 |\n+-----+\n|   2 |\n|   4 |\n|   5 |\n+-----+\n3 rows"),
    )


def test_rank() raises:
    var result = (
        _frame("rank")
        .with_columns(
            col("n").rank().alias("avg"),
            col("n").rank("min").alias("min"),
            col("n").rank("max").alias("max"),
            col("n").rank("dense").alias("dense"),
            col("n").rank("min", descending=True).alias("desc"),
            col("n").rank("min").over("g").alias("in_g"),
        )
        .sort("id")
        .select("id", "avg", "min", "max", "dense", "desc", "in_g")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+------+------+------+-------+------+------+\n")
        + "| id  | avg  | min  | max  | dense | desc | in_g |\n"
        + "| i64 | f64  | i64  | i64  | i64   | i64  | i64  |\n"
        + "+-----+------+------+------+-------+------+------+\n"
        + "|   1 |  3.0 |    3 |    3 |     2 |    2 |    1 |\n"
        + "|   2 |  4.0 |    4 |    4 |     3 |    1 |    2 |\n"
        + "|   3 | NULL | NULL | NULL |  NULL | NULL | NULL |\n"
        + "|   4 |  1.5 |    1 |    2 |     1 |    3 |    1 |\n"
        + "|   5 |  1.5 |    1 |    2 |     1 |    3 |    1 |\n"
        + "|   6 | NULL | NULL | NULL |  NULL | NULL | NULL |\n"
        + "+-----+------+------+------+-------+------+------+\n"
        + "6 rows",
    )


def test_rank_ordinal_numbers_ties_in_row_order() raises:
    var result = (
        _frame("ordinal")
        .sort("id")
        .with_columns(
            col("n").rank("ordinal").alias("asc"),
            col("n").rank("ordinal", descending=True).alias("desc"),
            col("n").rank("ordinal").over("g", order_by=["id"], descending=True).alias("in_g"),
        )
        .select("id", "asc", "desc", "in_g")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+------+------+------+\n")
        + "| id  | asc  | desc | in_g |\n"
        + "| i64 | i64  | i64  | i64  |\n"
        + "+-----+------+------+------+\n"
        + "|   1 |    3 |    2 |    1 |\n"
        + "|   2 |    4 |    1 |    2 |\n"
        + "|   3 | NULL | NULL | NULL |\n"
        + "|   4 |    1 |    3 |    2 |\n"
        + "|   5 |    2 |    4 |    1 |\n"
        + "|   6 | NULL | NULL | NULL |\n"
        + "+-----+------+------+------+\n"
        + "6 rows",
    )


def test_a_sorted_frame_keeps_its_order() raises:
    var rows = _frame("order")
    var result = (
        rows.sort("id", descending=True)
        .with_columns(col("n").sum().over("g").alias("total"))
        .select("id", "total")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+\n| id  | total |\n| i64 | i64   |\n+-----+-------+\n")
        + "|   6 |     0 |\n|   5 |    10 |\n|   4 |    10 |\n"
        + "|   3 |    30 |\n|   2 |    30 |\n|   1 |    30 |\n"
        + "+-----+-------+\n6 rows",
    )
    var first = rows.sort("id").head(4).with_columns(count_rows().over("g").alias("rows")).select("id", "rows").collect()
    assert_equal(
        String(first),
        String("+-----+------+\n| id  | rows |\n| i64 | i64  |\n+-----+------+\n")
        + "|   1 |    3 |\n|   2 |    3 |\n|   3 |    3 |\n|   4 |    1 |\n"
        + "+-----+------+\n4 rows",
    )


def test_refusals_reach_collect() raises:
    var rows = _frame("refusals")
    var why = KomiraError(Stage.RUNTIME, "ran")
    try:
        _ = rows.with_columns(col("n").rank("ordinal")).collect()
    except e:
        why = e^
    assert_equal(why.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_true(why.stage == Stage.BIND)
    assert_equal(
        String(why),
        "with_columns: rank(method='ordinal') reads the rows in order, and a plan promises no row order unless it is sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)",
    )
    try:
        _ = rows.with_columns(col("n").sum().over()).collect()
    except e:
        why = e^
    assert_equal(why.code.value(), "ARGUMENT_INVALID")
    assert_true(why.stage == Stage.SETUP)
    assert_equal(String(why), "over needs a partition key or an order_by")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

"""komira's `quantile(q, interpolation)` against libkomira itself, for each of
polars' methods "nearest", "lower", "higher", "midpoint" and "linear", over a
CSV file with ties and NULLs, over every row and per group.

Where the answers come from: polars' documented rule for `Expr.quantile`,
worked by hand (polars is not run here). Over the n values that are not NULL,
sorted, the index is (n - 1) * q, and
- "nearest" takes the value at that index rounded half away from zero;
- "lower" the value at its floor and "higher" the value at its ceiling;
- "midpoint" the mean of those two values (the value itself on an index that
  is whole);
- "linear" interpolates between them by the fraction of the index;
a NULL value is skipped, and a group with no value is NULL. Every answer is a
float64, as polars gives for an integer column. polars' own example in the
docstring of `Expr.quantile`, the values 0 to 5 at q = 0.3, is held too:
nearest 2.0, higher 2.0, lower 1.0, midpoint 1.5 and linear 1.5.

The table (`_CSV`), x an integer and y a float column, NULL where empty:

    k  g  x     y          sorted, NULLs skipped
    1  a  3     2.5        x: 1 3 3 6 8           y: -1 0.25 2.5 2.5 4
    1  a  NULL  NULL
    1  a  1     -1.0
    1  a  3     2.5
    1  a  8     4.0
    1  a  6     0.25
    2  b  5     NULL       x: 2 5                 y: -0.75 1.5
    2  b  NULL  1.5
    2  b  2     -0.75
    3  c  NULL  NULL       nothing: NULL
    4  d  7     7.25       x: 7                   y: 7.25

Over every row x is 1 2 3 3 5 6 7 8 and y -1 -0.75 0.25 1.5 2.5 2.5 4 7.25.
The fractions are 0, 0.25, 0.375, 0.5, 0.625 and 1 (`_QS`), each (n - 1) * q
exact in a double. They put the index on a tie (group 1 of x at 0.375, index
1.5, between 3 and 3), half way between two values (group 1 at 0.625, index
2.5: nearest rounds up to 6 where rounding to even would give 3; group 2 at
0.5, index 0.5), between two values off the half (every row at 0.25, index
1.75) and on a value (group 1 at 0.5, index 2), and at the ends.

What it holds:
- each method's answers over every row (a select) and per group, under an
  integer key (`group_by("k")`) and a string key (`group_by("g")`), for x and
  y;
- a group of one value is that value and a group of only NULLs is NULL under
  every method;
- `quantile(q)` with no interpolation is "nearest", polars' default;
- polars' docstring example.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, col, scan_csv
from komira.frame import LazyGroupBy

comptime _CSV = (
    "k,g,x,y\n1,a,3,2.5\n1,a,,\n1,a,1,-1.0\n1,a,3,2.5\n1,a,8,4.0\n1,a,6,0.25\n"
    "2,b,5,\n2,b,,1.5\n2,b,2,-0.75\n3,c,,\n4,d,7,7.25\n"
)


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _write(name: String, text: String) raises -> LazyFrame:
    var path = _scratch(name) + "/t.csv"
    with open(path, "w") as f:
        f.write(text)
    return scan_csv(path)


def _methods() -> List[String]:
    var out = List[String]()
    out.append("nearest")
    out.append("lower")
    out.append("higher")
    out.append("midpoint")
    out.append("linear")
    return out^


def _rows(all: String, a: String, b: String, c: String, d: String) -> List[String]:
    var out = List[String]()
    out.append(all)
    out.append(a)
    out.append(b)
    out.append(c)
    out.append(d)
    return out^


comptime _NONE = "NULL NULL NULL NULL NULL NULL"


def _want(method: String, c: String) -> List[String]:
    """polars' answers of `method` over the column `c` at each fraction of
    `_QS`: over every row, then for the groups k = 1 (a), 2 (b), 3 (c) and
    4 (d)."""
    if c == "x":
        if method == "nearest":
            return _rows("1 3 3 5 5 8", "1 3 3 3 6 8", "2 2 2 5 5 5", _NONE, "7 7 7 7 7 7")
        if method == "lower":
            return _rows("1 2 3 3 5 8", "1 3 3 3 3 8", "2 2 2 2 2 5", _NONE, "7 7 7 7 7 7")
        if method == "higher":
            return _rows("1 3 3 5 6 8", "1 3 3 3 6 8", "2 5 5 5 5 5", _NONE, "7 7 7 7 7 7")
        if method == "midpoint":
            return _rows("1 2.5 3 4 5.5 8", "1 3 3 3 4.5 8", "2 3.5 3.5 3.5 3.5 5", _NONE, "7 7 7 7 7 7")
        return _rows("1 2.75 3 4 5.375 8", "1 3 3 3 4.5 8", "2 2.75 3.125 3.5 3.875 5", _NONE, "7 7 7 7 7 7")
    if method == "nearest":
        return _rows(
            "-1 0.25 1.5 2.5 2.5 7.25", "-1 0.25 2.5 2.5 2.5 4", "-0.75 -0.75 -0.75 1.5 1.5 1.5", _NONE, "7.25 7.25 7.25 7.25 7.25 7.25"
        )
    if method == "lower":
        return _rows(
            "-1 -0.75 0.25 1.5 2.5 7.25", "-1 0.25 0.25 2.5 2.5 4", "-0.75 -0.75 -0.75 -0.75 -0.75 1.5", _NONE, "7.25 7.25 7.25 7.25 7.25 7.25"
        )
    if method == "higher":
        return _rows(
            "-1 0.25 1.5 2.5 2.5 7.25", "-1 0.25 2.5 2.5 2.5 4", "-0.75 1.5 1.5 1.5 1.5 1.5", _NONE, "7.25 7.25 7.25 7.25 7.25 7.25"
        )
    if method == "midpoint":
        return _rows(
            "-1 -0.25 0.875 2 2.5 7.25", "-1 0.25 1.375 2.5 2.5 4", "-0.75 0.375 0.375 0.375 0.375 1.5", _NONE, "7.25 7.25 7.25 7.25 7.25 7.25"
        )
    return _rows(
        "-1 0 1.03125 2 2.5 7.25", "-1 0.25 1.375 2.5 2.5 4", "-0.75 -0.1875 0.09375 0.375 0.65625 1.5", _NONE, "7.25 7.25 7.25 7.25 7.25 7.25"
    )


def _over_rows(frame: LazyFrame, c: String, m: String) -> LazyFrame:
    """The quantiles of `c` by `m` at each fraction of `_QS`, `q0` to `q5`."""
    return frame.select(
        col(c).quantile(0.0, m).alias("q0"),
        col(c).quantile(0.25, m).alias("q1"),
        col(c).quantile(0.375, m).alias("q2"),
        col(c).quantile(0.5, m).alias("q3"),
        col(c).quantile(0.625, m).alias("q4"),
        col(c).quantile(1.0, m).alias("q5"),
    )


def _per_group(groups: LazyGroupBy, c: String, m: String) -> LazyFrame:
    """The quantiles of `_over_rows`, per group."""
    return groups.agg(
        col(c).quantile(0.0, m).alias("q0"),
        col(c).quantile(0.25, m).alias("q1"),
        col(c).quantile(0.375, m).alias("q2"),
        col(c).quantile(0.5, m).alias("q3"),
        col(c).quantile(0.625, m).alias("q4"),
        col(c).quantile(1.0, m).alias("q5"),
    )


def _lines(frame: LazyFrame) raises -> List[String]:
    """Each row of `frame`'s columns `q0` to `q5` as one line of numbers
    (`String` of each double) or NULL, separated by spaces."""
    var shown = frame.select(
        col("q0").is_null().alias("n0"),
        col("q1").is_null().alias("n1"),
        col("q2").is_null().alias("n2"),
        col("q3").is_null().alias("n3"),
        col("q4").is_null().alias("n4"),
        col("q5").is_null().alias("n5"),
        col("q0").fill_null(0.0),
        col("q1").fill_null(0.0),
        col("q2").fill_null(0.0),
        col("q3").fill_null(0.0),
        col("q4").fill_null(0.0),
        col("q5").fill_null(0.0),
    ).collect()
    var out = List[String]()
    for r in range(shown.num_rows()):
        var line = String("")
        for i in range(6):
            if i > 0:
                line += " "
            if shown.table().value_bool(i, r):
                line += "NULL"
            else:
                line += String(shown.table().value_f64(6 + i, r))
        out.append(line^)
    return out^


def _same(got: List[String], want: String, what: String) raises:
    """`got` is one line whose numbers equal `want`'s."""
    assert_equal(len(got), 1, what)
    _same_line(got[0], want, what)


def _same_line(got: String, want: String, what: String) raises:
    var g = got.split(" ")
    var w = want.split(" ")
    assert_equal(len(g), len(w), what)
    for i in range(len(w)):
        var cell = what + ", q" + String(i)
        if w[i] == "NULL":
            assert_equal(String(g[i]), "NULL", cell)
        else:
            assert_true(String(g[i]) != "NULL", cell + " is not NULL")
            assert_equal(atof(String(g[i])), atof(String(w[i])), cell)


def _same_groups(got: List[String], ref want: List[String], what: String) raises:
    """`got`, the groups in key order, equals `want`'s lines after its
    first (the answer over every row)."""
    assert_equal(len(got), len(want) - 1, what)
    for g in range(len(got)):
        _same_line(got[g], want[g + 1], what + ", group " + String(g + 1))


def test_each_method_over_every_row_is_polars_answer() raises:
    var frame = _write("every_row", _CSV)
    for m in _methods():
        for c in [String("x"), String("y")]:
            _same(_lines(_over_rows(frame, c, m)), _want(m, c)[0], m + " of " + c)


def test_each_method_per_group_of_an_integer_key_is_polars_answer() raises:
    var frame = _write("int_key", _CSV)
    for m in _methods():
        for c in [String("x"), String("y")]:
            var want = _want(m, c)
            _same_groups(_lines(_per_group(frame.group_by("k"), c, m).sort("k")), want, m + " of " + c + " by k")


def test_each_method_per_group_of_a_string_key_is_polars_answer() raises:
    var frame = _write("string_key", _CSV)
    for m in _methods():
        for c in [String("x"), String("y")]:
            var want = _want(m, c)
            _same_groups(_lines(_per_group(frame.group_by("g"), c, m).sort("g")), want, m + " of " + c + " by g")


def test_quantile_with_no_interpolation_is_nearest() raises:
    var frame = _write("default", _CSV)
    var all = _lines(
        frame.select(
            col("x").quantile(0.0).alias("q0"),
            col("x").quantile(0.25).alias("q1"),
            col("x").quantile(0.375).alias("q2"),
            col("x").quantile(0.5).alias("q3"),
            col("x").quantile(0.625).alias("q4"),
            col("y").quantile(0.625).alias("q5"),
        )
    )
    # x's nearest at the first five fractions, then y's at 0.625.
    _same(all, "1 3 3 5 5 2.5", "the default over every row")
    var groups = _lines(
        frame.group_by("k")
        .agg(
            col("x").quantile(0.0).alias("q0"),
            col("x").quantile(0.25).alias("q1"),
            col("x").quantile(0.375).alias("q2"),
            col("x").quantile(0.5).alias("q3"),
            col("x").quantile(0.625).alias("q4"),
            col("y").quantile(0.625).alias("q5"),
        )
        .sort("k")
    )
    _same_groups(groups, _rows("", "1 3 3 3 6 2.5", "2 2 2 5 5 1.5", _NONE, "7 7 7 7 7 7.25"), "the default per group")


def test_polars_docstring_example() raises:
    var frame = _write("docstring", "a\n0\n1\n2\n3\n4\n5\n")
    var got = _lines(
        frame.select(
            col("a").quantile(0.3).alias("q0"),
            col("a").quantile(0.3, "nearest").alias("q1"),
            col("a").quantile(0.3, "higher").alias("q2"),
            col("a").quantile(0.3, "lower").alias("q3"),
            col("a").quantile(0.3, "midpoint").alias("q4"),
            col("a").quantile(0.3, "linear").alias("q5"),
        )
    )
    _same(got, "2 2 2 1 1.5 1.5", "polars' example")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

"""komira's `.str` and `.dt` functions against libkomira itself, over text
files with NULLs and empty strings.

Each test writes its input under the test's scratch directory and checks the
answer against a committed table, the ids of committed rows, or committed
day numbers and the dates its input file states.

What it holds:
- `str.to_lowercase` and `str.to_uppercase` change Unicode letters too, keep
  the empty string empty and a NULL NULL; `str.len_chars` counts characters,
  not bytes, 0 for the empty string and NULL for a NULL;
- `str.starts_with`, `str.ends_with` and `str.contains(literal=True)` are
  false for the empty string unless the text is empty too, true for every
  string with the empty text, and NULL for a NULL; `filter` keeps the rows
  where one is true;
- `dt.truncate("1d" | "1w" | "1mo")` of a Date gives the day, the Monday
  that starts the week (across a month and a year) and the first day of the
  month, each the date its input file states and the committed day numbers;
  a NULL stays NULL; a Date stays a Date and keeps its input's name (a
  Datetime's truncation is held by test_namespaces_plan: a text file gives
  no Datetime column);
- `str.strip_chars`, `str.strip_chars_start` and `str.strip_chars_end`
  remove Unicode's White_Space (the tab, the no-break space U+00A0, the
  ideographic space U+3000) and not U+001C, which is not White_Space; a
  string of spaces alone becomes empty and a NULL stays NULL; with the
  characters given they remove only those, a letter of two bytes is not
  removed for its one-byte look-alike, and the empty string stays empty;
- `+` joins two strings, a string and a literal on either side, and is NULL
  where either string is;
- a refusal reaches `collect` as a KomiraError with its code and stage.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from komira import LazyFrame, col, scan_csv, scan_ndjson
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _write(path: String, text: String) raises -> String:
    with open(path, "w") as f:
        f.write(text)
    return path


# Row 3 is the empty string, row 4 a NULL, row 5 has a letter of two bytes.
comptime _NAMES = (
    '{"id":1,"name":"Ana"}\n{"id":2,"name":"BOB"}\n{"id":3,"name":""}\n'
    + '{"id":4,"name":null}\n{"id":5,"name":"Émile"}\n'
)


def _names(dir: String) raises -> LazyFrame:
    return scan_ndjson(_write(_scratch(dir) + "/names.ndjson", _NAMES))


# Each date with the start of its day, of its week (from Monday) and of its
# month; row 6 has none. Rows 2 and 3 are a Sunday and a Monday, row 4 starts
# a month on a Tuesday, row 5 a year on a Friday. A Datetime column cannot be
# written here: a CSV file's columns are read as dates, never as timestamps.
comptime _DATES = (
    "id,d,day,week,month\n"
    + "1,2026-11-04,2026-11-04,2026-11-02,2026-11-01\n"
    + "2,2026-11-08,2026-11-08,2026-11-02,2026-11-01\n"
    + "3,2026-11-09,2026-11-09,2026-11-09,2026-11-01\n"
    + "4,2026-12-01,2026-12-01,2026-11-30,2026-12-01\n"
    + "5,2027-01-01,2027-01-01,2026-12-28,2027-01-01\n"
    + "6,,2026-11-04,2026-11-02,2026-11-01\n"
)


def _dates(dir: String) raises -> LazyFrame:
    return scan_csv(_write(_scratch(dir) + "/dates.csv", _DATES))


def _days(dates: LazyFrame, every: String, expected: String) raises -> List[Int]:
    """The day numbers (days since 1970-01-01) of `d` truncated to `every`,
    for the rows with a date, after checking that each equals the column
    `expected` of the file. The engine compares no two Date columns, so the
    cells are read and compared here."""
    var result = (
        dates.filter(col("d").is_not_null())
        .select(col("id"), col("d").dt.truncate(every), col(expected))
        .sort("id")
        .collect()
    )
    assert_equal(result.num_rows(), 5)
    var out = List[Int]()
    for r in range(result.num_rows()):
        var got = Int(result.table().value_primitive[DType.int32](1, r))
        assert_equal(got, Int(result.table().value_primitive[DType.int32](2, r)))
        out.append(got)
    return out^


def _ids(frame: LazyFrame) raises -> String:
    """The ids of `frame`'s rows, in order, joined by commas."""
    var result = frame.sort("id").select("id").collect()
    var out = String("")
    for r in range(result.num_rows()):
        out += ("," if r > 0 else "") + String(result.table().value_i64(0, r))
    return out^


def test_case_and_length() raises:
    var result = (
        _names("case")
        .select(
            col("id"),
            col("name").str.to_lowercase().alias("lower"),
            col("name").str.to_uppercase().alias("upper"),
            col("name").str.len_chars().alias("n"),
        )
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+-------+------+\n")
        + "| id  | lower | upper | n    |\n"
        + "| i64 | str   | str   | i64  |\n"
        + "+-----+-------+-------+------+\n"
        + "|   1 | ana   | ANA   |    3 |\n"
        + "|   2 | bob   | BOB   |    3 |\n"
        + "|   3 |       |       |    0 |\n"
        + "|   4 | NULL  | NULL  | NULL |\n"
        + "|   5 | émile | ÉMILE |    5 |\n"
        + "+-----+-------+-------+------+\n"
        + "5 rows",
    )


def test_string_tests() raises:
    var names = _names("tests")
    var result = (
        names.select(
            col("id"),
            col("name").str.starts_with("A").alias("a"),
            col("name").str.ends_with("e").alias("e"),
            col("name").str.contains("mi", literal=True).alias("mi"),
            col("name").str.contains("", literal=True).alias("empty"),
            col("name").str.starts_with("").alias("start"),
        )
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+-------+-------+-------+-------+-------+\n")
        + "| id  | a     | e     | mi    | empty | start |\n"
        + "| i64 | bool  | bool  | bool  | bool  | bool  |\n"
        + "+-----+-------+-------+-------+-------+-------+\n"
        + "|   1 | true  | false | false | true  | true  |\n"
        + "|   2 | false | false | false | true  | true  |\n"
        + "|   3 | false | false | false | true  | true  |\n"
        + "|   4 | NULL  | NULL  | NULL  | NULL  | NULL  |\n"
        + "|   5 | false | true  | true  | true  | true  |\n"
        + "+-----+-------+-------+-------+-------+-------+\n"
        + "5 rows",
    )
    assert_equal(_ids(names.filter(col("name").str.contains("B", literal=True))), "2")
    assert_equal(_ids(names.filter(col("name").str.to_lowercase().str.starts_with("b"))), "2")
    assert_equal(_ids(names.filter(col("name").str.len_chars() == 0)), "3")


def test_truncate() raises:
    var dates = _dates("truncate")
    _ = _days(dates, "1d", "day")
    var weeks = _days(dates, "1w", "week")
    var months = _days(dates, "1mo", "month")
    # 2026-11-02, the Monday of rows 1 and 2; 2026-11-30 and 2026-12-28, the
    # Mondays before a month's and a year's first day.
    assert_equal(weeks[0], 20759)
    assert_equal(weeks[1], 20759)
    assert_equal(weeks[3], 20787)
    assert_equal(weeks[4], 20815)
    # 2026-11-01.
    assert_equal(months[2], 20758)
    assert_equal(_ids(dates.filter(col("d").dt.truncate("1w").is_null())), "6")
    assert_equal(_ids(dates.filter(col("d").dt.truncate("1mo").is_not_null())), "1,2,3,4,5")


def test_truncate_keeps_name_and_type() raises:
    var result = (
        _dates("truncate_types")
        .select(col("d").dt.truncate("1mo"), col("d").dt.truncate("1w").alias("w"))
        .collect()
    )
    var names = result.column_names()
    assert_equal(len(names), 2)
    assert_equal(names[0], "d")
    assert_equal(names[1], "w")
    ref schema = result.table().schema()
    assert_true(schema.field_arrow_type(0) == ArrowType.DATE32)
    assert_true(schema.field_arrow_type(1) == ArrowType.DATE32)


# Row 1 has a tab and spaces at each end, row 2 a no-break space and an
# ideographic space, row 3 spaces alone, row 4 a NULL, row 5 U+001C.
comptime _SPACES = (
    '{"id":1,"s":" \\t a b \\t"}\n{"id":2,"s":"\\u00a0x\\u3000"}\n{"id":3,"s":"   "}\n'
    + '{"id":4,"s":null}\n{"id":5,"s":"\\u001cy"}\n'
)


def test_strip_chars_of_white_space() raises:
    var result = (
        scan_ndjson(_write(_scratch("spaces") + "/spaces.ndjson", _SPACES))
        .select(
            col("id"),
            col("s").str.strip_chars().str.len_chars().alias("both"),
            col("s").str.strip_chars_start().str.len_chars().alias("start"),
            col("s").str.strip_chars_end().str.len_chars().alias("end"),
        )
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+------+-------+------+\n")
        + "| id  | both | start | end  |\n"
        + "| i64 | i64  | i64   | i64  |\n"
        + "+-----+------+-------+------+\n"
        + "|   1 |    3 |     5 |    6 |\n"
        + "|   2 |    1 |     2 |    2 |\n"
        + "|   3 |    0 |     0 |    0 |\n"
        + "|   4 | NULL |  NULL | NULL |\n"
        + "|   5 |    2 |     2 |    2 |\n"
        + "+-----+------+-------+------+\n"
        + "5 rows",
    )


def test_strip_chars_given_and_plus() raises:
    var result = (
        _names("strip_plus")
        .select(
            col("id"),
            col("name").str.strip_chars("AaEe").alias("both"),
            col("name").str.strip_chars_start("A").alias("start"),
            col("name").str.strip_chars_end("e").alias("end"),
            (col("name") + "!").alias("bang"),
            ("<" + col("name") + col("name")).alias("twice"),
        )
        .sort("id")
        .collect()
    )
    assert_equal(
        String(result),
        String("+-----+------+-------+------+--------+-------------+\n")
        + "| id  | both | start | end  | bang   | twice       |\n"
        + "| i64 | str  | str   | str  | str    | str         |\n"
        + "+-----+------+-------+------+--------+-------------+\n"
        + "|   1 | n    | na    | Ana  | Ana!   | <AnaAna     |\n"
        + "|   2 | BOB  | BOB   | BOB  | BOB!   | <BOBBOB     |\n"
        + "|   3 |      |       |      | !      | <           |\n"
        + "|   4 | NULL | NULL  | NULL | NULL   | NULL        |\n"
        + "|   5 | Émil | Émile | Émil | Émile! | <ÉmileÉmile |\n"
        + "+-----+------+-------+------+--------+-------------+\n"
        + "5 rows",
    )


def _collect_refusal(frame: LazyFrame) -> KomiraError:
    try:
        _ = frame.collect()
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "collected")


def test_refusals_reach_collect() raises:
    var err = _collect_refusal(_names("refused").select(col("name").str.contains("a")))
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_true(err.stage == Stage.BIND)
    assert_equal(
        String(err),
        "str.contains: a regular expression pattern is not supported yet; "
        + "match the text itself with str.contains(pattern, literal=True)",
    )
    err = _collect_refusal(_dates("refused").select(col("d").dt.truncate("2w")))
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(
        String(err),
        "dt.truncate: every='2w' is a multiple of a unit, and the plan cuts to one whole day, week or month: "
        + "use '1d', '1w' or '1mo'",
    )
    err = _collect_refusal(_names("refused_strip").select(col("id").str.strip_chars()))
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_true(err.stage == Stage.BIND)
    assert_equal(String(err), "str.strip_chars needs a String expression, and this one is of type int64")
    err = _collect_refusal(_names("refused_plus").select(col("name") + col("id")))
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(err), '(col("name") + col("id")): + joins two String expressions, not String and Int64')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

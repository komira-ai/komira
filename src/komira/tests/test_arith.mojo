"""komira's `//`, `%` and `is_between` against libkomira itself, over the
table `num` and the answers the pinned DuckDB gave for the same programs
(src/tests/conformance/komira_frame_verbs_conformance, staged as
`frame_verbs/`: `tables/num.parquet` and `answers/<case>.tsv`).

Each test runs a frame over `num.parquet` and compares a column of its answer
to the committed one, row by row in the order of `id`: an empty cell is NULL,
a number is compared by value (NaN, infinity and a negative zero as DuckDB
prints them), and a Boolean column is compared by the ids of its true rows,
its false rows and its NULL rows.

What it holds:
- `a // b` and `a % b` over Int64 columns floor as Python's do, with the sign
  of the divisor for `%`, and are NULL where `b` is 0 or a side is NULL;
- the same with literal divisors 2 and -2, and with an Int on the left;
- over a Float64 column and a Float64 literal `//` and `%` give the floor of
  the quotient and the remainder of the floored quotient, and a divisor of
  0.0 gives infinity, negative infinity or NaN for `//` and NaN for `%`;
- `is_between` is true, false or NULL as the committed answer says for each
  of "both", "neither" (`closed="none"`), "left" and "right".
"""

from std.math import isinf, isnan
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, col, scan_parquet
from komira.expr import Expr


def _num() raises -> LazyFrame:
    return scan_parquet("frame_verbs/tables/num.parquet")


def _column(answer: String, name: String) raises -> List[String]:
    """The cells of column `name` of the committed answer `answer`, in row
    order; an empty cell is NULL."""
    var rows = List[List[String]]()
    var text: String
    with open("frame_verbs/answers/" + answer + ".tsv", "r") as f:
        text = f.read()
    for line in text.split("\n"):
        if line.byte_length() == 0:
            continue
        var cells = List[String]()
        for cell in line.split("\t"):
            cells.append(String(cell))
        rows.append(cells^)
    var at = -1
    for i in range(len(rows[0])):
        if rows[0][i] == name:
            at = i
    assert_true(at >= 0, answer + ".tsv has no column " + name)
    var out = List[String]()
    for r in range(1, len(rows)):
        out.append(rows[r][at].copy())
    return out^


def _integers(e: Expr, expected: List[String]) raises:
    var result = (
        _num()
        .select(col("id"), e.copy().fill_null(0).alias("v"), e.is_null().alias("null"))
        .sort("id")
        .collect()
    )
    assert_equal(result.num_rows(), len(expected))
    for r in range(len(expected)):
        assert_equal(result.table().value_bool(2, r), expected[r] == "")
        if expected[r] != "":
            assert_equal(Int(result.table().value_i64(1, r)), atol(expected[r]))


def _floats(e: Expr, expected: List[String]) raises:
    var result = (
        _num()
        .select(col("id"), e.copy().fill_null(0.0).alias("v"), e.is_null().alias("null"))
        .sort("id")
        .collect()
    )
    assert_equal(result.num_rows(), len(expected))
    for r in range(len(expected)):
        assert_equal(result.table().value_bool(2, r), expected[r] == "")
        if expected[r] == "":
            continue
        var got = result.table().value_f64(1, r)
        if "nan" in expected[r]:
            assert_true(isnan(got), "row " + String(r) + " is NaN")
        elif "inf" in expected[r]:
            assert_true(isinf(got) and (got < 0) == expected[r].startswith("-"), "row " + String(r) + " is " + expected[r])
        else:
            assert_equal(got, atof(expected[r]))


def _ids(frame: LazyFrame) raises -> String:
    """The ids of `frame`'s rows, in order, joined by commas."""
    var result = frame.sort("id").select("id").collect()
    var out = String("")
    for r in range(result.num_rows()):
        out += ("," if r > 0 else "") + String(result.table().value_i64(0, r))
    return out^


def _ids_where(answer: String, cell: String) raises -> String:
    var ids = _column(answer, "id")
    var cells = _column(answer, "a")
    var out = String("")
    for i in range(len(ids)):
        if cells[i] == cell:
            out += ("," if out.byte_length() > 0 else "") + ids[i]
    return out^


def _booleans(e: Expr, answer: String) raises:
    assert_equal(_ids(_num().filter(e.copy())), _ids_where(answer, "true"))
    assert_equal(_ids(_num().filter(~e.copy())), _ids_where(answer, "false"))
    assert_equal(_ids(_num().filter(e.is_null())), _ids_where(answer, ""))


def test_floor_division_of_columns() raises:
    _integers(col("a") // col("b"), _column("floordiv_int", "q"))


def test_remainder_of_columns() raises:
    _integers(col("a") % col("b"), _column("mod_int", "r"))


def test_literal_divisors() raises:
    _integers(col("a") // 2, _column("floordiv_mod_literal", "q2"))
    _integers(col("a") // -2, _column("floordiv_mod_literal", "qm2"))
    _integers(col("a") % 2, _column("floordiv_mod_literal", "r2"))
    _integers(col("a") % -2, _column("floordiv_mod_literal", "rm2"))


def test_a_number_on_the_left() raises:
    # 7 over b = 2, 2, -2, -2, 3, 3, 0 and NULL, floored in Python.
    var quotients: List[String] = ["3", "3", "-4", "-4", "2", "2", "", ""]
    var remainders: List[String] = ["1", "1", "-1", "-1", "1", "1", "", ""]
    _integers(7 // col("b"), quotients)
    _integers(7 % col("b"), remainders)
    # A Float64 on the left makes the quotient a Float64, and 7.0 // 0 is infinity.
    var wide: List[String] = ["3.0", "3.0", "-4.0", "-4.0", "2.0", "2.0", "inf", ""]
    _floats(7.0 // col("b"), wide)


def test_floats() raises:
    _floats(col("x") // 2.0, _column("floordiv_mod_float", "q2"))
    _floats(col("x") // -2.0, _column("floordiv_mod_float", "qm2"))
    _floats(col("x") % 2.0, _column("floordiv_mod_float", "r2"))
    _floats(col("x") % -2.0, _column("floordiv_mod_float", "rm2"))
    _floats(col("x") // 0.0, _column("floordiv_mod_float", "q0"))
    _floats(col("x") % 0.0, _column("floordiv_mod_float", "r0"))


def test_is_between() raises:
    _booleans(col("a").is_between(-7, 5), "between_both")
    _booleans(col("a").is_between(-7, 5, closed="none"), "between_neither")
    _booleans(col("a").is_between(-7, 5, closed="left"), "between_left")
    _booleans(col("a").is_between(-7, 5, closed="right"), "between_right")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

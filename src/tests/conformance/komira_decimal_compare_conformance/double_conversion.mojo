"""The checks of test_double_conversion: komira's two DECIMAL-to-DOUBLE
conversions, called directly, against the doubles of double_sweep.tsv."""

from std.testing import assert_equal, assert_true

from jsonl.value_parsers.parse_float import parse_float_f64
from komira_decimal_compare_conformance.answers import (
    assert_no_problems,
    rows_of,
)
from scalar_arithmetic.decimal_arith import I128
from scalar_arithmetic.decimal_cast import decimal_to_float64
from sql.sql_token import TK_FLOAT, signed_decimal_f64, tokenize


def _i128_of(digits: String) -> I128:
    var negative = digits.startswith("-")
    var n = I128(0)
    for b in digits.as_bytes():
        if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
            n = n * I128(10) + I128(Int(b - UInt8(ord("0"))))
    if negative:
        n = -n
    return n


def check_double_conversion_of_columns() raises:
    """`decimal_to_float64` of every stored value of double_sweep.tsv is the
    double DuckDB casts it to (the text DuckDB prints reads back exactly)."""
    var rows = rows_of("double_sweep.tsv")
    assert_true(len(rows) >= 1000, "double_sweep.tsv holds too few values")
    var problems = List[String]()
    for r in range(len(rows)):
        ref cells = rows[r]
        assert_equal(len(cells), 5)
        var scale = Int(atol(cells[1]))
        var want = parse_float_f64(cells[4].as_bytes(), 0, cells[4].byte_length())
        var got = decimal_to_float64(_i128_of(cells[2]), scale)
        if got != want:
            problems.append(
                cells[3]
                + " (scale "
                + String(scale)
                + "): DuckDB gives "
                + cells[4]
                + ", komira "
                + String(got)
            )
    assert_no_problems(problems)


def check_double_conversion_of_literals() raises:
    """The double the SQL front end makes of the decimal text of every value of
    scale 1 and up of double_sweep.tsv (the tokenizer for its magnitude, the
    signed conversion for a negative literal) is the double DuckDB casts the
    value to."""
    var rows = rows_of("double_sweep.tsv")
    var problems = List[String]()
    var checked = 0
    for r in range(len(rows)):
        ref cells = rows[r]
        var scale = Int(atol(cells[1]))
        if scale < 1:
            continue
        var want = parse_float_f64(cells[4].as_bytes(), 0, cells[4].byte_length())
        var negative = cells[3].startswith("-")
        var got = signed_decimal_f64(cells[3], 0.0)
        if not negative:
            var toks = tokenize(cells[3])
            if toks[0].kind != TK_FLOAT or toks[0].float_val != got:
                problems.append(
                    cells[3] + ": the tokenizer disagrees with the signed conversion"
                )
        checked += 1
        if got != want:
            problems.append(
                cells[3]
                + ": DuckDB gives "
                + cells[4]
                + ", the front end "
                + String(got)
            )
    assert_true(checked > 400, "too few decimal literals were checked")
    assert_no_problems(problems)

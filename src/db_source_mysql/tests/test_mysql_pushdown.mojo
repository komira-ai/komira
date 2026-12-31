# Filter and head pushdown into the table kind (docs/design/database_source.md,
# "Pushdown"): for each shape the pushdown writes, the exact WHERE condition,
# and for every shape it does not, that nothing is written. A text column's
# `<>` and ranges are written under the binary collation only. The limit is
# written only when the request carries no predicate. The tests build the
# request's predicate as the engine does and read the conditions as the kind
# writes them into its SELECT.

from std.testing import TestSuite, assert_equal

from db_source_mysql import (
    MysqlColumnInfo,
    my_select_sql,
    mysql_pushed_conditions,
    mysql_pushed_limit,
)
from db_source_mysql.mysql_types import (
    MY_COL_BINARY,
    MY_COL_BOOLEAN_BIT,
    MY_COL_BOOLEAN_TINYINT,
    MY_COL_DATE,
    MY_COL_DATETIME,
    MY_COL_DECIMAL,
    MY_COL_FLOAT32,
    MY_COL_FLOAT64,
    MY_COL_INT16,
    MY_COL_INT32,
    MY_COL_INT64,
    MY_COL_INT8,
    MY_COL_STRING,
    MY_COL_TIMESTAMP,
    MY_COL_UINT16,
    MY_COL_UINT32,
    MY_COL_UINT64,
    MY_COL_UINT8,
    MY_COL_YEAR,
)
from plan_expr.expr import (
    BIN_ADD,
    BIN_AND,
    BIN_EQ,
    BIN_GE,
    BIN_GT,
    BIN_LE,
    BIN_LT,
    BIN_NE,
    BIN_OR,
    UN_IS_NULL,
    UN_NOT,
    Expr,
)
from plan_expr.scalar_value import ScalarValue

comptime _BIN = "utf8mb4_0900_bin"
comptime _I128 = Scalar[DType.int128]


def _columns() -> List[MysqlColumnInfo]:
    var c = List[MysqlColumnInfo]()
    c.append(MysqlColumnInfo("id", MY_COL_INT64))
    c.append(MysqlColumnInfo("tiny", MY_COL_INT8))
    c.append(MysqlColumnInfo("short", MY_COL_INT16))
    c.append(MysqlColumnInfo("int", MY_COL_INT32))
    c.append(MysqlColumnInfo("utiny", MY_COL_UINT8))
    c.append(MysqlColumnInfo("ushort", MY_COL_UINT16))
    c.append(MysqlColumnInfo("uint", MY_COL_UINT32))
    c.append(MysqlColumnInfo("ubig", MY_COL_UINT64))
    c.append(MysqlColumnInfo("yr", MY_COL_YEAR))
    c.append(MysqlColumnInfo("price", MY_COL_DECIMAL, 10, 2))
    c.append(MysqlColumnInfo("flag", MY_COL_BOOLEAN_TINYINT))
    c.append(MysqlColumnInfo("bits", MY_COL_BOOLEAN_BIT))
    c.append(MysqlColumnInfo("day", MY_COL_DATE))
    c.append(MysqlColumnInfo("at", MY_COL_DATETIME))
    c.append(MysqlColumnInfo("ts", MY_COL_TIMESTAMP))
    c.append(MysqlColumnInfo("ci", MY_COL_STRING, 0, 0, "utf8mb4_0900_ai_ci"))
    c.append(MysqlColumnInfo("bin", MY_COL_STRING, 0, 0, _BIN))
    c.append(MysqlColumnInfo("pad", MY_COL_STRING, 0, 0, "utf8mb4_bin"))
    c.append(MysqlColumnInfo("nocol", MY_COL_STRING))
    c.append(MysqlColumnInfo("ratio", MY_COL_FLOAT64))
    c.append(MysqlColumnInfo("small", MY_COL_FLOAT32))
    c.append(MysqlColumnInfo("raw", MY_COL_BINARY))
    c.append(MysqlColumnInfo("a`b", MY_COL_INT64))
    return c^


def _col(name: String) -> Expr:
    return Expr.col_ref(name)


def _lit(v: ScalarValue) -> Expr:
    return Expr.literal(v.copy())


def _cmp(op: UInt8, l: Expr, r: Expr) -> Expr:
    return Expr.binary(op, l.copy(), r.copy())


def _conditions(predicate: Expr) -> List[String]:
    return mysql_pushed_conditions(_columns(), predicate)


def _assert_pushed(predicate: Expr, want: String) raises:
    var got = _conditions(predicate)
    assert_equal(len(got), 1, want)
    assert_equal(got[0], want)


def _assert_not_pushed(predicate: Expr, label: String) raises:
    assert_equal(len(_conditions(predicate)), 0, label)


def test_each_comparison_operator_is_written_on_an_integer_column() raises:
    var five = _lit(ScalarValue.from_int(5))
    _assert_pushed(_cmp(BIN_EQ, _col("id"), five), "`id` = 5")
    _assert_pushed(_cmp(BIN_NE, _col("id"), five), "`id` <> 5")
    _assert_pushed(_cmp(BIN_LT, _col("id"), five), "`id` < 5")
    _assert_pushed(_cmp(BIN_LE, _col("id"), five), "`id` <= 5")
    _assert_pushed(_cmp(BIN_GT, _col("id"), five), "`id` > 5")
    _assert_pushed(_cmp(BIN_GE, _col("id"), five), "`id` >= 5")


def test_a_literal_on_the_left_is_written_with_the_operator_flipped() raises:
    var five = _lit(ScalarValue.from_int(5))
    _assert_pushed(_cmp(BIN_LT, five, _col("id")), "`id` > 5")
    _assert_pushed(_cmp(BIN_LE, five, _col("id")), "`id` >= 5")
    _assert_pushed(_cmp(BIN_GT, five, _col("id")), "`id` < 5")
    _assert_pushed(_cmp(BIN_GE, five, _col("id")), "`id` <= 5")
    _assert_pushed(_cmp(BIN_EQ, five, _col("id")), "`id` = 5")
    _assert_pushed(_cmp(BIN_NE, five, _col("id")), "`id` <> 5")


def test_an_integer_of_the_int64_family_is_written_on_every_integer_column() raises:
    var names: List[String] = [
        "id", "tiny", "short", "int", "utiny", "ushort", "uint", "ubig", "yr"
    ]
    for i in range(len(names)):
        _assert_pushed(
            _cmp(BIN_EQ, _col(names[i]), _lit(ScalarValue.from_int64(Int64(7)))),
            "`" + names[i] + "` = 7",
        )
    var lits: List[ScalarValue] = [
        ScalarValue.from_int8(Int8(-3)),
        ScalarValue.from_int16(Int16(-3)),
        ScalarValue.from_int32(Int32(-3)),
        ScalarValue.from_int64(Int64(-3)),
        ScalarValue.from_uint8(UInt8(3)),
        ScalarValue.from_uint16(UInt16(3)),
        ScalarValue.from_uint32(UInt32(3)),
    ]
    for i in range(len(lits)):
        var want = String("`id` > ") + String(lits[i].int_val)
        _assert_pushed(_cmp(BIN_GT, _col("id"), _lit(lits[i])), want)
    _assert_pushed(
        _cmp(BIN_LT, _col("id"), _lit(ScalarValue.from_int64(Int64.MAX))),
        "`id` < 9223372036854775807",
    )
    _assert_pushed(
        _cmp(BIN_GT, _col("id"), _lit(ScalarValue.from_int64(Int64.MIN))),
        "`id` > -9223372036854775808",
    )


def test_a_uint64_literal_is_not_written() raises:
    _assert_not_pushed(
        _cmp(BIN_LT, _col("ubig"), _lit(ScalarValue.from_uint64(UInt64.MAX))),
        "a uint64 literal",
    )


def test_a_decimal_column_takes_an_integer_or_a_decimal_literal() raises:
    _assert_pushed(
        _cmp(BIN_EQ, _col("price"), _lit(ScalarValue.from_int(100))),
        "`price` = 100",
    )
    _assert_pushed(
        _cmp(
            BIN_GE,
            _col("price"),
            _lit(ScalarValue.decimal128_i128(_I128(12345), 10, 2)),
        ),
        "`price` >= 123.45",
    )
    _assert_pushed(
        _cmp(
            BIN_LT,
            _col("price"),
            _lit(ScalarValue.decimal128_i128(_I128(-5), 10, 2)),
        ),
        "`price` < -0.05",
    )
    _assert_pushed(
        _cmp(
            BIN_NE,
            _col("price"),
            _lit(ScalarValue.decimal128_i128(_I128(0), 10, 2)),
        ),
        "`price` <> 0.00",
    )
    _assert_pushed(
        _cmp(
            BIN_EQ,
            _col("price"),
            _lit(ScalarValue.decimal128_i128(_I128(7), 5, 0)),
        ),
        "`price` = 7",
    )
    _assert_pushed(
        _cmp(
            BIN_GT,
            _col("price"),
            _lit(ScalarValue.decimal128_i128(_I128(-12345678), 10, 3)),
        ),
        "`price` > -12345.678",
    )


def test_a_bool_literal_on_a_boolean_column_is_written_one_or_zero() raises:
    _assert_pushed(
        _cmp(BIN_EQ, _col("flag"), _lit(ScalarValue.from_bool(True))),
        "`flag` = 1",
    )
    _assert_pushed(
        _cmp(BIN_NE, _col("flag"), _lit(ScalarValue.from_bool(False))),
        "`flag` <> 0",
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("bits"), _lit(ScalarValue.from_bool(True))),
        "`bits` = 1",
    )


def test_a_date_literal_on_a_date_column_is_written_as_a_date() raises:
    _assert_pushed(
        _cmp(BIN_GE, _col("day"), _lit(ScalarValue.date32(Int32(20727)))),
        "`day` >= DATE '2026-10-01'",
    )
    _assert_pushed(
        _cmp(BIN_LT, _col("day"), _lit(ScalarValue.date32(Int32(-1)))),
        "`day` < DATE '1969-12-31'",
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("day"), _lit(ScalarValue.date32(Int32(19782)))),
        "`day` = DATE '2024-02-29'",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("day"), _lit(ScalarValue.date32(Int32(3000000)))),
        "a date past year 9999",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("day"), _lit(ScalarValue.date32(Int32(-800000)))),
        "a date before year 0",
    )


def test_a_timestamp_literal_is_written_with_microseconds_on_either_column() raises:
    var micros = Int64(1790858096) * Int64(1000000) + Int64(123456)
    _assert_pushed(
        _cmp(BIN_GE, _col("at"), _lit(ScalarValue.timestamp_micros(micros))),
        "`at` >= TIMESTAMP '2026-10-01 12:34:56.123456'",
    )
    _assert_pushed(
        _cmp(BIN_LT, _col("ts"), _lit(ScalarValue.timestamp_micros(micros))),
        "`ts` < TIMESTAMP '2026-10-01 12:34:56.123456'",
    )
    _assert_pushed(
        _cmp(BIN_GT, _col("ts"), _lit(ScalarValue.timestamp_micros(Int64(-1)))),
        "`ts` > TIMESTAMP '1969-12-31 23:59:59.999999'",
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("at"), _lit(ScalarValue.timestamp_micros(Int64(0)))),
        "`at` = TIMESTAMP '1970-01-01 00:00:00.000000'",
    )
    _assert_not_pushed(
        _cmp(
            BIN_EQ,
            _col("at"),
            _lit(ScalarValue.timestamp_micros(Int64.MAX)),
        ),
        "a timestamp past year 9999",
    )


def test_a_string_literal_is_quoted_with_each_quote_doubled() raises:
    _assert_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string("eu"))),
        "`ci` = 'eu'",
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string("o'brien"))),
        "`ci` = 'o''brien'",
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string(""))), "`ci` = ''"
    )
    _assert_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string("a\\b"))),
        "`ci` = 'a\\b'",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string("a" + String(chr(0))))),
        "a string holding a NUL byte",
    )


def test_equality_and_in_on_text_are_written_under_every_collation() raises:
    var names: List[String] = ["ci", "bin", "pad", "nocol"]
    for i in range(len(names)):
        _assert_pushed(
            _cmp(BIN_EQ, _col(names[i]), _lit(ScalarValue.from_string("x"))),
            "`" + names[i] + "` = 'x'",
        )
        var values: List[ScalarValue] = [
            ScalarValue.from_string("x"), ScalarValue.from_string("y")
        ]
        _assert_pushed(
            Expr.in_list_node(_col(names[i]), values^),
            "`" + names[i] + "` IN ('x', 'y')",
        )


def test_not_equal_and_ranges_on_text_need_the_binary_collation() raises:
    var ops: List[UInt8] = [BIN_NE, BIN_LT, BIN_LE, BIN_GT, BIN_GE]
    var symbols: List[String] = ["<>", "<", "<=", ">", ">="]
    for i in range(len(ops)):
        _assert_pushed(
            _cmp(ops[i], _col("bin"), _lit(ScalarValue.from_string("m"))),
            "`bin` " + symbols[i] + " 'm'",
        )
        _assert_pushed(
            _cmp(ops[i], _lit(ScalarValue.from_string("m")), _col("bin")),
            "`bin` "
            + _flipped(symbols[i])
            + " 'm'",
        )
        var names: List[String] = ["ci", "pad", "nocol"]
        for k in range(len(names)):
            _assert_not_pushed(
                _cmp(ops[i], _col(names[k]), _lit(ScalarValue.from_string("m"))),
                names[k] + " " + symbols[i],
            )


def _flipped(symbol: String) -> String:
    if symbol == "<":
        return ">"
    if symbol == "<=":
        return ">="
    if symbol == ">":
        return "<"
    if symbol == ">=":
        return "<="
    return symbol


def test_an_in_list_is_written_for_each_column_type() raises:
    var ints: List[ScalarValue] = [
        ScalarValue.from_int(1), ScalarValue.from_int32(Int32(2)),
        ScalarValue.from_uint32(UInt32(3)),
    ]
    _assert_pushed(Expr.in_list_node(_col("id"), ints^), "`id` IN (1, 2, 3)")
    var one: List[ScalarValue] = [ScalarValue.from_int(9)]
    _assert_pushed(Expr.in_list_node(_col("ubig"), one^), "`ubig` IN (9)")
    var decimals: List[ScalarValue] = [
        ScalarValue.decimal128_i128(_I128(150), 10, 2), ScalarValue.from_int(3)
    ]
    _assert_pushed(
        Expr.in_list_node(_col("price"), decimals^), "`price` IN (1.50, 3)"
    )
    var bools: List[ScalarValue] = [ScalarValue.from_bool(True), ScalarValue.from_bool(False)]
    _assert_pushed(Expr.in_list_node(_col("flag"), bools^), "`flag` IN (1, 0)")
    var dates: List[ScalarValue] = [ScalarValue.date32(Int32(0)), ScalarValue.date32(Int32(20727))]
    _assert_pushed(
        Expr.in_list_node(_col("day"), dates^),
        "`day` IN (DATE '1970-01-01', DATE '2026-10-01')",
    )
    var stamps: List[ScalarValue] = [ScalarValue.timestamp_micros(Int64(1000000))]
    _assert_pushed(
        Expr.in_list_node(_col("ts"), stamps^),
        "`ts` IN (TIMESTAMP '1970-01-01 00:00:01.000000')",
    )


def test_an_in_list_that_cannot_be_written_whole_is_not_written() raises:
    var with_null: List[ScalarValue] = [
        ScalarValue.from_int(1), ScalarValue.null(DType.int64)
    ]
    _assert_not_pushed(Expr.in_list_node(_col("id"), with_null^), "an IN with a NULL")
    _assert_not_pushed(
        Expr.in_list_node(_col("id"), List[ScalarValue]()), "an empty IN"
    )
    var floats: List[ScalarValue] = [ScalarValue.from_float(1.5)]
    _assert_not_pushed(
        Expr.in_list_node(_col("ratio"), floats^), "an IN on a float column"
    )
    var mixed: List[ScalarValue] = [
        ScalarValue.from_int(1), ScalarValue.from_string("x")
    ]
    _assert_not_pushed(Expr.in_list_node(_col("id"), mixed^), "an IN of mixed types")
    var ones: List[ScalarValue] = [ScalarValue.from_int(1)]
    _assert_not_pushed(
        Expr.in_list_node(_lit(ScalarValue.from_int(1)), ones^), "an IN over a literal"
    )
    var unknown: List[ScalarValue] = [ScalarValue.from_int(1)]
    _assert_not_pushed(
        Expr.in_list_node(_col("nope"), unknown^), "an IN on an unknown column"
    )


def test_a_float_or_binary_column_is_never_written() raises:
    _assert_not_pushed(
        _cmp(BIN_GT, _col("ratio"), _lit(ScalarValue.from_float(1.5))),
        "a float64 column",
    )
    _assert_not_pushed(
        _cmp(BIN_GT, _col("small"), _lit(ScalarValue.from_float(1.5))),
        "a float32 column",
    )
    _assert_not_pushed(
        _cmp(BIN_GT, _col("ratio"), _lit(ScalarValue.from_int(1))),
        "an integer literal on a float column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("raw"), _lit(ScalarValue.from_binary("a"))),
        "a binary column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("raw"), _lit(ScalarValue.from_string("a"))),
        "a string literal on a binary column",
    )


def test_a_literal_of_the_wrong_type_is_not_written() raises:
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("id"), _lit(ScalarValue.from_float(2.0))),
        "a float literal on an integer column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("id"), _lit(ScalarValue.from_bool(True))),
        "a bool literal on an integer column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("id"), _lit(ScalarValue.from_string("1"))),
        "a string literal on an integer column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("flag"), _lit(ScalarValue.from_int(1))),
        "an integer literal on a boolean column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("price"), _lit(ScalarValue.from_float(1.5))),
        "a float literal on a decimal column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("price"), _lit(ScalarValue.from_string("1.5"))),
        "a string literal on a decimal column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_int(1))),
        "an integer literal on a text column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_binary("a"))),
        "a binary literal on a text column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("day"), _lit(ScalarValue.timestamp_micros(Int64(0)))),
        "a timestamp literal on a date column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("at"), _lit(ScalarValue.date32(Int32(0)))),
        "a date literal on a timestamp column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("day"), _lit(ScalarValue.from_int(0))),
        "an integer literal on a date column",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("at"), _lit(ScalarValue.from_int(0))),
        "an integer literal on a timestamp column",
    )


def test_a_null_literal_is_not_written() raises:
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("id"), _lit(ScalarValue.null(DType.int64))),
        "a NULL literal",
    )
    _assert_not_pushed(
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.null(DType.int64))),
        "a NULL literal on text",
    )


def test_the_shapes_the_pushdown_does_not_know_are_not_written() raises:
    var one = _lit(ScalarValue.from_int(1))
    _assert_not_pushed(
        _cmp(BIN_OR, _cmp(BIN_EQ, _col("id"), one), _cmp(BIN_EQ, _col("id"), _lit(ScalarValue.from_int(2)))),
        "an OR",
    )
    _assert_not_pushed(
        Expr.unary(UN_NOT, _cmp(BIN_EQ, _col("id"), one)), "a NOT"
    )
    _assert_not_pushed(Expr.unary(UN_IS_NULL, _col("ci")), "an IS NULL")
    _assert_not_pushed(
        _cmp(BIN_EQ, _cmp(BIN_ADD, _col("id"), one), _lit(ScalarValue.from_int(5))),
        "arithmetic",
    )
    _assert_not_pushed(_cmp(BIN_EQ, _col("id"), _col("int")), "two columns")
    _assert_not_pushed(_cmp(BIN_EQ, one, one), "two literals")
    _assert_not_pushed(_cmp(BIN_EQ, Expr.left("id"), one), "a side-qualified column")
    _assert_not_pushed(_cmp(BIN_EQ, _col("nope"), one), "an unknown column")
    _assert_not_pushed(_col("flag"), "a bare column")


def test_each_conjunct_is_written_in_order_and_the_rest_are_left_out() raises:
    var predicate = _cmp(
        BIN_AND,
        _cmp(
            BIN_AND,
            _cmp(BIN_GT, _col("id"), _lit(ScalarValue.from_int(10))),
            _cmp(BIN_GT, _col("ratio"), _lit(ScalarValue.from_float(1.5))),
        ),
        _cmp(BIN_EQ, _col("ci"), _lit(ScalarValue.from_string("eu"))),
    )
    var got = _conditions(predicate)
    assert_equal(len(got), 2)
    assert_equal(got[0], "`id` > 10")
    assert_equal(got[1], "`ci` = 'eu'")
    assert_equal(
        my_select_sql("orders", ["id", "ci"], got, -1),
        "SELECT `id`, `ci` FROM `orders` WHERE `id` > 10 AND `ci` = 'eu'",
    )


def test_a_column_name_with_a_backtick_is_quoted() raises:
    _assert_pushed(
        _cmp(BIN_EQ, _col("a`b"), _lit(ScalarValue.from_int(1))), "`a``b` = 1"
    )


def test_the_limit_is_written_only_when_the_request_has_no_predicate() raises:
    assert_equal(mysql_pushed_limit(False, Int64(5)), 5)
    assert_equal(mysql_pushed_limit(False, Int64(0)), 0)
    assert_equal(mysql_pushed_limit(True, Int64(5)), -1)
    assert_equal(mysql_pushed_limit(False, Int64(-1)), -1)
    assert_equal(mysql_pushed_limit(True, Int64(-1)), -1)
    assert_equal(
        my_select_sql("orders", ["id"], List[String](), 0),
        "SELECT `id` FROM `orders` LIMIT 0",
    )
    assert_equal(
        my_select_sql("o`rders", ["i`d", "x"], List[String](), -1),
        "SELECT `i``d`, `x` FROM `o``rders`",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

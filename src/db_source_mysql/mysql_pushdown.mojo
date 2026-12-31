# =============================================================================
# mysql_pushdown — the conditions a table scan sends to the server, from the
# predicate the engine's request carries.
# =============================================================================
#
# docs/design/database_source.md, "Pushdown". The request's predicate is the
# conjuncts the kind's gate accepted, and the engine applies its whole filter
# again above the scan, so a condition written here only has to keep every row
# komira keeps: it may keep more. Each conjunct of the AND becomes one WHERE
# condition when it is
#
#   <column> <op> <literal>, or <literal> <op> <column> (the op flipped),
#                            op one of =, <>, <, <=, >, >=
#   <column> IN (<literals>), with at least one literal and no NULL
#
# where the column is a plain (not side-qualified) column of the table and
# every literal is of the column's type:
#
#   integer, year        an integer of the int64 family (digits)
#   DECIMAL              an integer, or a decimal128 (digits, the point at the
#                        literal's scale)
#   BOOLEAN              a bool, written 1 or 0
#   DATE                 a date32: DATE 'YYYY-MM-DD'
#   DATETIME, TIMESTAMP  a timestamp, with or without a zone:
#                        TIMESTAMP 'YYYY-MM-DD hh:mm:ss.ffffff'
#   text                 a string with no NUL byte, in single quotes
#
# On a text column `=` and IN are written under every collation: a collation
# that equates more strings than komira does only keeps more rows. `<>` and
# the ranges are written only when the column's collation (COLLATION_NAME, as
# the read's own metadata gave it) is `utf8mb4_0900_bin`, the NO PAD binary
# collation, whose order is the order of the bytes; under a PAD SPACE, a case-
# or accent-insensitive or no collation they could drop a row komira keeps.
#
# Never written: a condition on a float or binary column; a NULL, float or
# uint64 literal; an OR, a NOT, an IS NULL, arithmetic, two columns, two
# literals. A request's row limit is written as a LIMIT only when the request
# carries no predicate (the engine filters above the scan, so a limit under a
# filter would cut rows the filter keeps).
# =============================================================================

from plan_expr.expr import (
    BIN_EQ,
    BIN_GE,
    BIN_GT,
    BIN_LE,
    BIN_LT,
    BIN_NE,
    COL_SIDE_NONE,
    EXPR_BINARY_OP,
    EXPR_COL_REF,
    EXPR_IN_LIST,
    EXPR_LITERAL,
    Expr,
)
from plan_expr.expr_helpers import flatten_and_conjuncts
from plan_expr.scalar_value import ScalarValue

from db_source_mysql.mysql_sql import my_quote_identifier, my_quote_literal
from db_source_mysql.mysql_types import (
    MY_COL_DATE,
    MY_COL_DATETIME,
    MY_COL_DECIMAL,
    MY_COL_STRING,
    MY_COL_TIMESTAMP,
    MysqlColumnInfo,
)

comptime MY_BINARY_COLLATION = "utf8mb4_0900_bin"
"""The one collation under which `<>` and the ranges of a text column are
written: NO PAD, ordered by bytes."""

comptime _MICROS_PER_SECOND = 1_000_000
comptime _MICROS_PER_DAY = 86_400_000_000
comptime _MAX_YEAR = 9999


def _symbol(op: UInt8) -> String:
    """The SQL operator of a comparison, or "" for any other operator."""
    if op == BIN_EQ:
        return String("=")
    if op == BIN_NE:
        return String("<>")
    if op == BIN_LT:
        return String("<")
    if op == BIN_LE:
        return String("<=")
    if op == BIN_GT:
        return String(">")
    if op == BIN_GE:
        return String(">=")
    return String("")


def _flipped(symbol: String) -> String:
    """`literal <op> column` is `column <flipped> literal`."""
    if symbol == "<":
        return String(">")
    if symbol == "<=":
        return String(">=")
    if symbol == ">":
        return String("<")
    if symbol == ">=":
        return String("<=")
    return symbol.copy()


def _column(columns: List[MysqlColumnInfo], e: Expr) -> Optional[Int]:
    """The index in `columns` of `e` when it is a plain column of the table."""
    if e.tag != EXPR_COL_REF or e.col_ref_side() != COL_SIDE_NONE:
        return None
    var name = e.col_ref_name()
    for i in range(len(columns)):
        if columns[i].name == name:
            return i
    return None


def _pad(n: Int, width: Int) -> String:
    var text = String(n)
    while text.byte_length() < width:
        var padded = String("0") + text
        text = padded^
    return text^


def _civil(days: Int) -> Tuple[Int, Int, Int]:
    """The proleptic Gregorian (year, month, day) of `days` from 1970-01-01."""
    var z = days + 719468
    var era = z // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var day = doy - (153 * mp + 2) // 5 + 1
    var month = mp + 3
    if mp >= 10:
        month = mp - 9
    var year = yoe + era * 400
    if month <= 2:
        year += 1
    return (year, month, day)


def _date_text(days: Int) -> Optional[String]:
    var ymd = _civil(days)
    if ymd[0] < 0 or ymd[0] > _MAX_YEAR:
        return None
    return Optional(
        _pad(ymd[0], 4) + String("-") + _pad(ymd[1], 2) + String("-") + _pad(ymd[2], 2)
    )


def _timestamp_text(micros: Int64) -> Optional[String]:
    var total = Int(micros)
    var days = total // _MICROS_PER_DAY
    var rest = total - days * _MICROS_PER_DAY
    var date = _date_text(days)
    if not date:
        return None
    var seconds = rest // _MICROS_PER_SECOND
    var fraction = rest - seconds * _MICROS_PER_SECOND
    return Optional(
        date.value()
        + String(" ")
        + _pad(seconds // 3600, 2)
        + String(":")
        + _pad((seconds // 60) % 60, 2)
        + String(":")
        + _pad(seconds % 60, 2)
        + String(".")
        + _pad(fraction, 6)
    )


def _decimal_text(value: Scalar[DType.int128], scale: Int) -> String:
    var negative = value < Scalar[DType.int128](0)
    var magnitude = value
    if negative:
        magnitude = -value
    var digits = String("")
    if magnitude == Scalar[DType.int128](0):
        digits = String("0")
    while magnitude > Scalar[DType.int128](0):
        var d = Int(magnitude % Scalar[DType.int128](10))
        var longer = String(d) + digits
        digits = longer^
        magnitude = magnitude // Scalar[DType.int128](10)
    while digits.byte_length() <= scale:
        var padded = String("0") + digits
        digits = padded^
    var text = digits.copy()
    if scale > 0:
        var split = digits.byte_length() - scale
        text = (
            String(StringSlice(unsafe_from_utf8=digits.as_bytes()[0:split]))
            + String(".")
            + String(
                StringSlice(
                    unsafe_from_utf8=digits.as_bytes()[split : digits.byte_length()]
                )
            )
        )
    if negative:
        return String("-") + text
    return text^


def _has_nul(text: String) -> Bool:
    var b = text.as_bytes()
    for i in range(len(b)):
        if b[i] == UInt8(0):
            return True
    return False


def _literal(column: MysqlColumnInfo, v: ScalarValue) -> Optional[String]:
    """`v` written for a column of `column`'s kind, when it is of that
    type."""
    if column.is_integer():
        if v.fits_int64_family():
            return Optional(String(v.int_val))
        return None
    if column.is_boolean():
        if v.is_bool():
            return Optional(String("1") if v.bool_val else String("0"))
        return None
    if column.kind == MY_COL_DECIMAL:
        if v.fits_int64_family():
            return Optional(String(v.int_val))
        if v.is_decimal128():
            return Optional(_decimal_text(v.decimal_value_i128(), v.dec128_scale))
        return None
    if column.kind == MY_COL_DATE:
        if v.is_date32():
            var text = _date_text(Int(v.date32_val))
            if text:
                return Optional(String("DATE ") + my_quote_literal(text.value()))
        return None
    if column.kind == MY_COL_DATETIME or column.kind == MY_COL_TIMESTAMP:
        if v.is_timestamp():
            var text = _timestamp_text(v.ts_micros)
            if text:
                return Optional(
                    String("TIMESTAMP ") + my_quote_literal(text.value())
                )
        return None
    if column.kind == MY_COL_STRING:
        if v.is_string() and not _has_nul(v.string_val):
            return Optional(my_quote_literal(v.string_val))
        return None
    return None


def _order_allowed(column: MysqlColumnInfo, symbol: String) -> Bool:
    """Whether `symbol` may be written on `column`: always, except `<>` and
    the ranges of a text column not under the binary collation."""
    if column.kind != MY_COL_STRING or symbol == "=":
        return True
    return column.collation == String(MY_BINARY_COLLATION)


def _comparison(
    columns: List[MysqlColumnInfo], e: Expr
) -> Optional[String]:
    var symbol = _symbol(e.binary_op())
    if symbol == "":
        return None
    ref left = e.binary_left_ref()
    ref right = e.binary_right_ref()
    var at = _column(columns, left)
    var lit = right.copy()
    if not at:
        at = _column(columns, right)
        lit = left.copy()
        symbol = _flipped(symbol)
    if not at or lit.tag != EXPR_LITERAL:
        return None
    ref column = columns[at.value()]
    if not _order_allowed(column, symbol):
        return None
    var text = _literal(column, lit.literal_value())
    if not text:
        return None
    return Optional(
        my_quote_identifier(column.name)
        + String(" ")
        + symbol
        + String(" ")
        + text.value()
    )


def _in_list(columns: List[MysqlColumnInfo], e: Expr) -> Optional[String]:
    var at = _column(columns, e.in_list_child_ref())
    if not at:
        return None
    ref column = columns[at.value()]
    ref literals = e.in_list_values_ref()
    if len(literals) == 0:
        return None
    var out = my_quote_identifier(column.name) + String(" IN (")
    for i in range(len(literals)):
        var text = _literal(column, literals[i])
        if not text:
            return None
        if i > 0:
            out += String(", ")
        out += text.value()
    return Optional(out + String(")"))


def mysql_pushed_conditions(
    columns: List[MysqlColumnInfo], predicate: Expr
) -> List[String]:
    """The WHERE conditions written for `predicate` over the table's
    `columns` (with the collations the read's metadata gave), one per conjunct
    that has the shape of the module header, in conjunct order."""
    var out = List[String]()
    var conj = flatten_and_conjuncts(predicate)
    for i in range(len(conj)):
        ref e = conj[i]
        var cond: Optional[String] = None
        if e.tag == EXPR_BINARY_OP:
            cond = _comparison(columns, e)
        elif e.tag == EXPR_IN_LIST:
            cond = _in_list(columns, e)
        if cond:
            out.append(cond.take())
    return out^


def mysql_pushed_limit(has_predicate: Bool, limit: Int64) -> Int:
    """The `LIMIT` to write for a request: its row limit when it has one and
    carries no predicate, else -1 (none). With a predicate the engine filters
    above the scan, so a limit under the filter would cut rows it keeps."""
    if has_predicate or limit < Int64(0):
        return -1
    return Int(limit)

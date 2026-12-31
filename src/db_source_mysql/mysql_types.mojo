# =============================================================================
# mysql_types — the types of a MySQL read: what a column is, learned from
# `information_schema` (a table) or from a column definition (a query), and
# the Arrow field it becomes.
# =============================================================================
#
# The design's "Column types, MySQL" table, from either side:
#
#   from information_schema                 from a column definition
#   (DATA_TYPE / COLUMN_TYPE)               (type code, flags, length)   komira
#   COLUMN_TYPE starts `tinyint(1)`         TINY, length 1               BOOLEAN
#   `bit` with COLUMN_TYPE `bit(1)`         BIT, length 1                BOOLEAN
#   tinyint smallint mediumint int bigint   TINY SHORT INT24 LONG        INT8 INT16
#                                           LONGLONG                     INT32 INT32
#                                                                        INT64
#   the same, COLUMN_TYPE holds ` unsigned` the UNSIGNED flag            UINT8 UINT16
#                                                                        UINT32 UINT32
#                                                                        UINT64
#   float, double                           DOUBLE (FLOAT: see below)    FLOAT32 FLOAT64
#   decimal, precision at most 38           NEWDECIMAL                   DECIMAL128(p, s)
#   char varchar tinytext text mediumtext   STRING VAR_STRING BLOB       STRING
#   longtext                                TINY_BLOB MEDIUM_BLOB
#                                           LONG_BLOB, character set not
#                                           binary
#   binary varbinary tinyblob blob          the same codes, character    BINARY
#   mediumblob longblob                     set binary
#   date                                    DATE, NEWDATE                DATE32
#   datetime                                DATETIME                     TIMESTAMP_US
#   timestamp                               TIMESTAMP                    TIMESTAMP_US
#   year                                    YEAR                         INT32
#
# A TIMESTAMP is a TIMESTAMP with no zone, as DuckDB's mysql extension types
# it: its value is the UTC time, because the session's time zone is UTC.
#
# A FLOAT in a query's result is refused: the text resultset writes a FLOAT
# rounded to 6 significant digits, so its value is not the column's. A
# table's FLOAT column is read whole, through a cast to DOUBLE in the
# SELECT (mysql_sql.mojo), which a query's text never gets.
#
# A table's definition gives `p` and `s` of a DECIMAL as NUMERIC_PRECISION and
# NUMERIC_SCALE; a query's as the column's length (which counts the sign and
# the point) and decimals. Every other type is refused by name with
# DATABASE_TYPE_UNSUPPORTED: json, a decimal wider than 38 digits, time,
# bit(n) for n above 1, enum, set, geometry (and every spatial type), and each
# type this module does not name. The message names the type and never an
# ENUM's or SET's values.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from db_source import DATABASE_TYPE_UNSUPPORTED
from mysql_wire import MysqlColumn, STORAGE_MALFORMED


comptime MY_COL_BOOLEAN_BIT = 1
"""A `bit(1)` column: BOOLEAN, its value the byte 0x00 or 0x01."""
comptime MY_COL_BOOLEAN_TINYINT = 0
"""A `tinyint(1)` column: BOOLEAN, its value the text `0` or `1`."""
comptime MY_COL_BINARY = 2
comptime MY_COL_DATE = 3
comptime MY_COL_DATETIME = 4
comptime MY_COL_DECIMAL = 5
comptime MY_COL_FLOAT32 = 6
comptime MY_COL_FLOAT64 = 7
comptime MY_COL_INT16 = 8
comptime MY_COL_INT32 = 9
comptime MY_COL_INT64 = 10
comptime MY_COL_INT8 = 11
comptime MY_COL_STRING = 12
comptime MY_COL_TIMESTAMP = 13
comptime MY_COL_UINT16 = 14
comptime MY_COL_UINT32 = 15
comptime MY_COL_UINT64 = 16
comptime MY_COL_UINT8 = 17
comptime MY_COL_YEAR = 18

# The type codes of a column definition (MYSQL_TYPE_*).
comptime _T_FLOAT = 4
comptime _T_DOUBLE = 5
comptime _T_NULL = 6
comptime _T_TIMESTAMP = 7
comptime _T_TINY = 1
comptime _T_SHORT = 2
comptime _T_LONG = 3
comptime _T_LONGLONG = 8
comptime _T_INT24 = 9
comptime _T_DATE = 10
comptime _T_TIME = 11
comptime _T_DATETIME = 12
comptime _T_YEAR = 13
comptime _T_NEWDATE = 14
comptime _T_BIT = 16
comptime _T_JSON = 245
comptime _T_NEWDECIMAL = 246
comptime _T_TINY_BLOB = 249
comptime _T_MEDIUM_BLOB = 250
comptime _T_LONG_BLOB = 251
comptime _T_BLOB = 252
comptime _T_VAR_STRING = 253
comptime _T_STRING = 254
comptime _T_GEOMETRY = 255

comptime _FLAG_UNSIGNED = 32
comptime _FLAG_ENUM = 256
comptime _FLAG_SET = 2048
comptime _CHARSET_BINARY = 63

comptime _MAX_PRECISION = 38


struct MysqlColumnInfo(Copyable, Movable):
    """One column a read knows: its `name`, its `kind` (a `MY_COL_*`), the
    `precision` and `scale` of a DECIMAL (0 for every other kind) and, for a
    column of a table, the `collation` MySQL names for it (empty when it has
    none, and for every column of a query)."""

    var name: String
    var kind: Int
    var precision: Int
    var scale: Int
    var collation: String

    def __init__(
        out self,
        var name: String,
        kind: Int,
        precision: Int = 0,
        scale: Int = 0,
        var collation: String = String(""),
    ):
        self.name = name^
        self.kind = kind
        self.precision = precision
        self.scale = scale
        self.collation = collation^

    def is_integer(self) -> Bool:
        """Whether the column holds an integer (or a year)."""
        return (
            self.kind == MY_COL_INT8
            or self.kind == MY_COL_INT16
            or self.kind == MY_COL_INT32
            or self.kind == MY_COL_INT64
            or self.kind == MY_COL_UINT8
            or self.kind == MY_COL_UINT16
            or self.kind == MY_COL_UINT32
            or self.kind == MY_COL_UINT64
            or self.kind == MY_COL_YEAR
        )

    def is_boolean(self) -> Bool:
        """Whether the column is a BOOLEAN of either source."""
        return (
            self.kind == MY_COL_BOOLEAN_TINYINT
            or self.kind == MY_COL_BOOLEAN_BIT
        )


def _unsupported(where: String, column: String, type_name: String) -> Error:
    return Error(
        String(DATABASE_TYPE_UNSUPPORTED)
        + String(": describe ")
        + where
        + String(" column=")
        + column
        + String(": MySQL type ")
        + type_name
        + String(", which komira does not read")
    )


def _malformed(where: String, column: String, reason: String) -> Error:
    return Error(
        String(STORAGE_MALFORMED)
        + String(": describe ")
        + where
        + String(" column=")
        + column
        + String(": ")
        + reason
    )


def _decimal_name(precision: Int, scale: Int) -> String:
    return (
        String("decimal(")
        + String(precision)
        + String(",")
        + String(scale)
        + String(")")
    )


def _decimal(
    where: String, name: String, precision: Int, scale: Int
) raises -> MysqlColumnInfo:
    if precision < 1 or precision > _MAX_PRECISION or scale < 0 or scale > precision:
        raise _unsupported(where, name, _decimal_name(precision, scale))
    return MysqlColumnInfo(name.copy(), MY_COL_DECIMAL, precision, scale)


def _bit_width(column_type: String) -> String:
    """The `n` of `bit(n)`, or the whole text when it has no parentheses."""
    var b = column_type.as_bytes()
    var open = -1
    for i in range(len(b)):
        if b[i] == UInt8(ord("(")):
            open = i
            break
    if open < 0:
        return column_type.copy()
    var close = len(b)
    for i in range(open + 1, len(b)):
        if b[i] == UInt8(ord(")")):
            close = i
            break
    return String(StringSlice(unsafe_from_utf8=b[open + 1 : close]))


def mysql_column_from_information_schema(
    where: String,
    var name: String,
    data_type: String,
    column_type: String,
    precision: Int,
    scale: Int,
    var collation: String,
) raises -> MysqlColumnInfo:
    """The column a row of `information_schema.COLUMNS` describes. `precision`
    and `scale` are NUMERIC_PRECISION and NUMERIC_SCALE (-1 for NULL),
    `collation` is COLLATION_NAME (empty for NULL). `where` is the location
    (and table) the refusal names.

    Raises:
        DATABASE_TYPE_UNSUPPORTED: the type is not one komira reads.
        STORAGE_MALFORMED: a DECIMAL without a precision.
    """
    var unsigned = " unsigned" in column_type
    var kind = -1
    if column_type.startswith("tinyint(1)"):
        kind = MY_COL_BOOLEAN_TINYINT
    elif data_type == "tinyint":
        kind = MY_COL_UINT8 if unsigned else MY_COL_INT8
    elif data_type == "smallint":
        kind = MY_COL_UINT16 if unsigned else MY_COL_INT16
    elif data_type == "mediumint" or data_type == "int":
        kind = MY_COL_UINT32 if unsigned else MY_COL_INT32
    elif data_type == "bigint":
        kind = MY_COL_UINT64 if unsigned else MY_COL_INT64
    elif data_type == "float":
        kind = MY_COL_FLOAT32
    elif data_type == "double":
        kind = MY_COL_FLOAT64
    elif data_type == "decimal":
        if precision < 0 or scale < 0:
            raise _malformed(
                where, name, String("the precision of a DECIMAL is missing")
            )
        return _decimal(where, name, precision, scale)
    elif (
        data_type == "char"
        or data_type == "varchar"
        or data_type == "tinytext"
        or data_type == "text"
        or data_type == "mediumtext"
        or data_type == "longtext"
    ):
        kind = MY_COL_STRING
    elif (
        data_type == "binary"
        or data_type == "varbinary"
        or data_type == "tinyblob"
        or data_type == "blob"
        or data_type == "mediumblob"
        or data_type == "longblob"
    ):
        kind = MY_COL_BINARY
    elif data_type == "date":
        kind = MY_COL_DATE
    elif data_type == "datetime":
        kind = MY_COL_DATETIME
    elif data_type == "timestamp":
        kind = MY_COL_TIMESTAMP
    elif data_type == "year":
        kind = MY_COL_YEAR
    elif data_type == "bit":
        if column_type != "bit(1)":
            raise _unsupported(
                where, name, String("bit(") + _bit_width(column_type) + String(")")
            )
        kind = MY_COL_BOOLEAN_BIT
    else:
        raise _unsupported(where, name, data_type)
    return MysqlColumnInfo(name^, kind, 0, 0, collation^)


def mysql_column_from_definition(
    where: String, column: MysqlColumn
) raises -> MysqlColumnInfo:
    """The column a result column definition describes (a query's column).
    `where` is the location the refusal names.

    Raises:
        DATABASE_TYPE_UNSUPPORTED: the type is not one komira reads.
    """
    var code = Int(column.type_code)
    var unsigned = (Int(column.flags) & _FLAG_UNSIGNED) != 0
    var name = column.name.copy()
    var kind = -1
    if code == _T_TINY:
        if column.length == 1:
            kind = MY_COL_BOOLEAN_TINYINT
        else:
            kind = MY_COL_UINT8 if unsigned else MY_COL_INT8
    elif code == _T_SHORT:
        kind = MY_COL_UINT16 if unsigned else MY_COL_INT16
    elif code == _T_INT24 or code == _T_LONG:
        kind = MY_COL_UINT32 if unsigned else MY_COL_INT32
    elif code == _T_LONGLONG:
        kind = MY_COL_UINT64 if unsigned else MY_COL_INT64
    elif code == _T_FLOAT:
        raise Error(
            String(DATABASE_TYPE_UNSUPPORTED)
            + String(": describe ")
            + where
            + String(" column=")
            + name
            + String(
                ": MySQL type float in a query's result, which MySQL sends"
                " rounded to 6 significant digits; cast it to DOUBLE in the"
                " query"
            )
        )
    elif code == _T_DOUBLE:
        kind = MY_COL_FLOAT64
    elif code == _T_NEWDECIMAL:
        var scale = Int(column.decimals)
        var precision = Int(column.length)
        if scale > 0:
            precision -= 1
        if not unsigned:
            precision -= 1
        return _decimal(where, name, precision, scale)
    elif (
        code == _T_STRING
        or code == _T_VAR_STRING
        or code == _T_BLOB
        or code == _T_TINY_BLOB
        or code == _T_MEDIUM_BLOB
        or code == _T_LONG_BLOB
    ):
        if code == _T_STRING and (Int(column.flags) & _FLAG_ENUM) != 0:
            raise _unsupported(where, name, String("enum"))
        if code == _T_STRING and (Int(column.flags) & _FLAG_SET) != 0:
            raise _unsupported(where, name, String("set"))
        if Int(column.charset) == _CHARSET_BINARY:
            kind = MY_COL_BINARY
        else:
            kind = MY_COL_STRING
    elif code == _T_DATE or code == _T_NEWDATE:
        kind = MY_COL_DATE
    elif code == _T_DATETIME:
        kind = MY_COL_DATETIME
    elif code == _T_TIMESTAMP:
        kind = MY_COL_TIMESTAMP
    elif code == _T_YEAR:
        kind = MY_COL_YEAR
    elif code == _T_BIT:
        if column.length != 1:
            raise _unsupported(
                where, name, String("bit(") + String(column.length) + String(")")
            )
        kind = MY_COL_BOOLEAN_BIT
    elif code == _T_JSON:
        raise _unsupported(where, name, String("json"))
    elif code == _T_TIME:
        raise _unsupported(where, name, String("time"))
    elif code == _T_GEOMETRY:
        raise _unsupported(where, name, String("geometry"))
    elif code == _T_NULL:
        raise _unsupported(where, name, String("null"))
    else:
        raise _unsupported(where, name, String("type ") + String(code))
    return MysqlColumnInfo(name^, kind)


def mysql_arrow_field(column: MysqlColumnInfo) raises -> Field:
    """The nullable Arrow field of `column`."""
    var k = column.kind
    var n = column.name.copy()
    if k == MY_COL_BOOLEAN_TINYINT or k == MY_COL_BOOLEAN_BIT:
        return Field(n, ArrowType.BOOL, True)
    if k == MY_COL_INT8:
        return Field(n, ArrowType.INT8, True)
    if k == MY_COL_INT16:
        return Field(n, ArrowType.INT16, True)
    if k == MY_COL_INT32 or k == MY_COL_YEAR:
        return Field(n, ArrowType.INT32, True)
    if k == MY_COL_INT64:
        return Field(n, ArrowType.INT64, True)
    if k == MY_COL_UINT8:
        return Field(n, ArrowType.UINT8, True)
    if k == MY_COL_UINT16:
        return Field(n, ArrowType.UINT16, True)
    if k == MY_COL_UINT32:
        return Field(n, ArrowType.UINT32, True)
    if k == MY_COL_UINT64:
        return Field(n, ArrowType.UINT64, True)
    if k == MY_COL_FLOAT32:
        return Field(n, ArrowType.FLOAT32, True)
    if k == MY_COL_FLOAT64:
        return Field(n, ArrowType.FLOAT64, True)
    if k == MY_COL_DECIMAL:
        return Field.decimal128(n, column.precision, column.scale, True)
    if k == MY_COL_BINARY:
        return Field(n, ArrowType.BINARY, True)
    if k == MY_COL_DATE:
        return Field(n, ArrowType.DATE32, True)
    if k == MY_COL_DATETIME or k == MY_COL_TIMESTAMP:
        return Field.timestamp(n, ArrowType.TIMESTAMP_US, "", True)
    return Field(n, ArrowType.STRING, True)


def mysql_columns_schema(columns: List[MysqlColumnInfo]) raises -> Schema:
    """The Arrow schema of `columns`, in order, every column nullable."""
    var sb = SchemaBuilder()
    for i in range(len(columns)):
        sb.add_field(mysql_arrow_field(columns[i]))
    return sb.build()

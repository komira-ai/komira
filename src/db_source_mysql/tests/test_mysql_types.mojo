# The type table of a MySQL read (docs/design/database_source.md, "Column
# types > MySQL"), from both sources: a row of `information_schema.COLUMNS`
# (a table) and a column definition of a result (a query). Every row of the
# table maps to its column kind and Arrow field, and every refused type is
# refused by name with its full message.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from db_source_mysql import (
    MysqlColumnInfo,
    mysql_column_from_definition,
    mysql_column_from_information_schema,
    mysql_columns_schema,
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
    mysql_arrow_field,
)
from mysql_wire import MysqlColumn

comptime _WHERE = "mysql://127.0.0.1:3306/shop table=t"
comptime _QUERY_WHERE = "mysql://127.0.0.1:3306/shop"


def _info(
    data_type: String,
    column_type: String,
    precision: Int = -1,
    scale: Int = -1,
    collation: String = "",
) raises -> MysqlColumnInfo:
    return mysql_column_from_information_schema(
        _WHERE, "c", data_type, column_type, precision, scale, collation
    )


def _definition(
    code: Int,
    flags: Int = 0,
    length: Int = 0,
    decimals: Int = 0,
    charset: Int = 255,
) raises -> MysqlColumnInfo:
    return mysql_column_from_definition(
        _QUERY_WHERE,
        MysqlColumn(
            "shop", "t", "t", "c", "c", UInt16(charset), UInt32(length),
            UInt8(code), UInt16(flags), UInt8(decimals),
        ),
    )


def _info_error(
    data_type: String,
    column_type: String,
    precision: Int = -1,
    scale: Int = -1,
) -> String:
    try:
        _ = mysql_column_from_information_schema(
            _WHERE, "c", data_type, column_type, precision, scale, ""
        )
    except e:
        return String(e)
    return String("<no error>")


def _definition_error(
    code: Int,
    flags: Int = 0,
    length: Int = 0,
    decimals: Int = 0,
    charset: Int = 255,
) -> String:
    try:
        _ = mysql_column_from_definition(
            _QUERY_WHERE,
            MysqlColumn(
                "shop", "t", "t", "c", "c", UInt16(charset), UInt32(length),
                UInt8(code), UInt16(flags), UInt8(decimals),
            ),
        )
    except e:
        return String(e)
    return String("<no error>")


def _unsupported(where: String, type_name: String) -> String:
    return (
        "DATABASE_TYPE_UNSUPPORTED: describe "
        + where
        + " column=c: MySQL type "
        + type_name
        + ", which komira does not read"
    )


def test_integers_from_information_schema_by_width_and_sign() raises:
    assert_equal(_info("tinyint", "tinyint").kind, MY_COL_INT8)
    assert_equal(_info("tinyint", "tinyint unsigned").kind, MY_COL_UINT8)
    assert_equal(_info("smallint", "smallint").kind, MY_COL_INT16)
    assert_equal(_info("smallint", "smallint unsigned").kind, MY_COL_UINT16)
    assert_equal(_info("mediumint", "mediumint").kind, MY_COL_INT32)
    assert_equal(_info("mediumint", "mediumint unsigned").kind, MY_COL_UINT32)
    assert_equal(_info("int", "int").kind, MY_COL_INT32)
    assert_equal(_info("int", "int unsigned").kind, MY_COL_UINT32)
    assert_equal(_info("int", "int(10) unsigned zerofill").kind, MY_COL_UINT32)
    assert_equal(_info("bigint", "bigint").kind, MY_COL_INT64)
    assert_equal(_info("bigint", "bigint unsigned").kind, MY_COL_UINT64)


def test_integers_from_a_definition_by_width_and_sign() raises:
    assert_equal(_definition(1, length=4).kind, MY_COL_INT8)
    assert_equal(_definition(1, flags=32, length=3).kind, MY_COL_UINT8)
    assert_equal(_definition(2).kind, MY_COL_INT16)
    assert_equal(_definition(2, flags=32).kind, MY_COL_UINT16)
    assert_equal(_definition(9).kind, MY_COL_INT32)
    assert_equal(_definition(9, flags=32).kind, MY_COL_UINT32)
    assert_equal(_definition(3).kind, MY_COL_INT32)
    assert_equal(_definition(3, flags=32).kind, MY_COL_UINT32)
    assert_equal(_definition(8).kind, MY_COL_INT64)
    assert_equal(_definition(8, flags=32).kind, MY_COL_UINT64)


def test_booleans_are_tinyint_1_and_bit_1_from_both_sources() raises:
    assert_equal(_info("tinyint", "tinyint(1)").kind, MY_COL_BOOLEAN_TINYINT)
    assert_equal(
        _info("tinyint", "tinyint(1) unsigned").kind, MY_COL_BOOLEAN_TINYINT
    )
    assert_equal(_info("tinyint", "tinyint(4)").kind, MY_COL_INT8)
    assert_equal(_info("bit", "bit(1)").kind, MY_COL_BOOLEAN_BIT)
    assert_equal(_definition(1, length=1).kind, MY_COL_BOOLEAN_TINYINT)
    assert_equal(_definition(16, length=1).kind, MY_COL_BOOLEAN_BIT)


def test_floats_and_year_from_both_sources() raises:
    assert_equal(_info("float", "float").kind, MY_COL_FLOAT32)
    assert_equal(_info("double", "double").kind, MY_COL_FLOAT64)
    assert_equal(_info("year", "year").kind, MY_COL_YEAR)
    assert_equal(_definition(5).kind, MY_COL_FLOAT64)
    assert_equal(_definition(13).kind, MY_COL_YEAR)


def test_a_float_in_a_querys_result_is_refused_naming_the_cast() raises:
    # The text resultset writes a FLOAT rounded to 6 significant digits, and
    # a query's text is never rewritten to widen it.
    assert_equal(
        _definition_error(4),
        "DATABASE_TYPE_UNSUPPORTED: describe mysql://127.0.0.1:3306/shop"
        " column=c: MySQL type float in a query's result, which MySQL sends"
        " rounded to 6 significant digits; cast it to DOUBLE in the query",
    )


def test_decimals_carry_precision_and_scale_from_both_sources() raises:
    var a = _info("decimal", "decimal(10,2)", 10, 2)
    assert_equal(a.kind, MY_COL_DECIMAL)
    assert_equal(a.precision, 10)
    assert_equal(a.scale, 2)
    var widest = _info("decimal", "decimal(38,10)", 38, 10)
    assert_equal(widest.precision, 38)
    assert_equal(widest.scale, 10)
    # A signed DECIMAL(10,2): length counts the sign and the point.
    var b = _definition(246, length=12, decimals=2)
    assert_equal(b.kind, MY_COL_DECIMAL)
    assert_equal(b.precision, 10)
    assert_equal(b.scale, 2)
    # An unsigned DECIMAL(10,2) counts the point only; a scale 0 no point.
    var c = _definition(246, flags=32, length=11, decimals=2)
    assert_equal(c.precision, 10)
    var d = _definition(246, length=11, decimals=0)
    assert_equal(d.precision, 10)
    assert_equal(d.scale, 0)
    var e = _definition(246, flags=32, length=10, decimals=0)
    assert_equal(e.precision, 10)


def test_text_and_binary_from_both_sources() raises:
    var texts: List[String] = [
        "char", "varchar", "tinytext", "text", "mediumtext", "longtext"
    ]
    for i in range(len(texts)):
        assert_equal(_info(texts[i], texts[i]).kind, MY_COL_STRING)
    var blobs: List[String] = [
        "binary", "varbinary", "tinyblob", "blob", "mediumblob", "longblob"
    ]
    for i in range(len(blobs)):
        assert_equal(_info(blobs[i], blobs[i]).kind, MY_COL_BINARY)
    var codes: List[Int] = [254, 253, 252, 249, 250, 251]
    for i in range(len(codes)):
        assert_equal(_definition(codes[i], charset=255).kind, MY_COL_STRING)
        assert_equal(_definition(codes[i], charset=45).kind, MY_COL_STRING)
        assert_equal(_definition(codes[i], charset=63).kind, MY_COL_BINARY)


def test_the_collation_of_a_table_column_is_kept_and_a_querys_is_empty() raises:
    var t = _info("varchar", "varchar(20)", collation="utf8mb4_0900_bin")
    assert_equal(t.collation, "utf8mb4_0900_bin")
    assert_equal(_definition(253).collation, "")


def test_dates_and_timestamps_from_both_sources() raises:
    assert_equal(_info("date", "date").kind, MY_COL_DATE)
    assert_equal(_info("datetime", "datetime(6)").kind, MY_COL_DATETIME)
    assert_equal(_info("timestamp", "timestamp").kind, MY_COL_TIMESTAMP)
    assert_equal(_definition(10).kind, MY_COL_DATE)
    assert_equal(_definition(14).kind, MY_COL_DATE)
    assert_equal(_definition(12).kind, MY_COL_DATETIME)
    assert_equal(_definition(7).kind, MY_COL_TIMESTAMP)


def test_the_arrow_field_of_every_kind() raises:
    var kinds: List[Int] = [
        MY_COL_BOOLEAN_TINYINT, MY_COL_BOOLEAN_BIT, MY_COL_INT8, MY_COL_INT16,
        MY_COL_INT32, MY_COL_INT64, MY_COL_UINT8, MY_COL_UINT16, MY_COL_UINT32,
        MY_COL_UINT64, MY_COL_FLOAT32, MY_COL_FLOAT64, MY_COL_STRING,
        MY_COL_BINARY, MY_COL_DATE, MY_COL_YEAR,
    ]
    var want: List[ArrowType] = [
        ArrowType.BOOL, ArrowType.BOOL, ArrowType.INT8, ArrowType.INT16,
        ArrowType.INT32, ArrowType.INT64, ArrowType.UINT8, ArrowType.UINT16,
        ArrowType.UINT32, ArrowType.UINT64, ArrowType.FLOAT32,
        ArrowType.FLOAT64, ArrowType.STRING, ArrowType.BINARY, ArrowType.DATE32,
        ArrowType.INT32,
    ]
    for i in range(len(kinds)):
        var f = mysql_arrow_field(MysqlColumnInfo("c", kinds[i]))
        assert_true(f.arrow_type == want[i], String(kinds[i]))
        assert_true(f.nullable)
    var dec = mysql_arrow_field(MysqlColumnInfo("c", MY_COL_DECIMAL, 12, 3))
    assert_true(dec.arrow_type == ArrowType.DECIMAL128)
    assert_equal(dec.decimal_precision, 12)
    assert_equal(dec.decimal_scale, 3)
    var dt = mysql_arrow_field(MysqlColumnInfo("c", MY_COL_DATETIME))
    assert_true(dt.arrow_type == ArrowType.TIMESTAMP_US)
    assert_equal(dt.timezone(), "")
    # A TIMESTAMP has no zone either, as DuckDB's mysql extension types it.
    var ts = mysql_arrow_field(MysqlColumnInfo("c", MY_COL_TIMESTAMP))
    assert_true(ts.arrow_type == ArrowType.TIMESTAMP_US)
    assert_equal(ts.timezone(), "")


def test_the_schema_of_columns_keeps_names_and_order() raises:
    var cols = List[MysqlColumnInfo]()
    cols.append(MysqlColumnInfo("b", MY_COL_INT64))
    cols.append(MysqlColumnInfo("a", MY_COL_STRING))
    var s = mysql_columns_schema(cols)
    assert_equal(s.num_columns(), 2)
    assert_equal(s.field_name(0), "b")
    assert_equal(s.field_name(1), "a")
    assert_true(s.field_arrow_type(0) == ArrowType.INT64)
    assert_true(s.field_arrow_type(1) == ArrowType.STRING)
    assert_true(s.field_nullable(0))


def test_a_type_komira_does_not_read_is_refused_by_name_from_information_schema() raises:
    assert_equal(_info_error("json", "json"), _unsupported(_WHERE, "json"))
    assert_equal(_info_error("time", "time(3)"), _unsupported(_WHERE, "time"))
    assert_equal(
        _info_error("enum", "enum('a','b')"), _unsupported(_WHERE, "enum")
    )
    assert_equal(_info_error("set", "set('a','b')"), _unsupported(_WHERE, "set"))
    assert_equal(
        _info_error("geometry", "geometry"), _unsupported(_WHERE, "geometry")
    )
    assert_equal(_info_error("point", "point"), _unsupported(_WHERE, "point"))
    assert_equal(
        _info_error("vector", "vector(4)"), _unsupported(_WHERE, "vector")
    )
    assert_equal(
        _info_error("bit", "bit(8)"), _unsupported(_WHERE, "bit(8)")
    )
    assert_equal(
        _info_error("bit", "bit(64)"), _unsupported(_WHERE, "bit(64)")
    )
    assert_equal(
        _info_error("decimal", "decimal(39,2)", 39, 2),
        _unsupported(_WHERE, "decimal(39,2)"),
    )
    assert_equal(
        _info_error("decimal", "decimal(65,30)", 65, 30),
        _unsupported(_WHERE, "decimal(65,30)"),
    )


def test_a_decimal_without_a_precision_is_malformed() raises:
    assert_equal(
        _info_error("decimal", "decimal(10,2)"),
        "STORAGE_MALFORMED: describe mysql://127.0.0.1:3306/shop table=t"
        " column=c: the precision of a DECIMAL is missing",
    )


def test_a_type_komira_does_not_read_is_refused_by_name_from_a_definition() raises:
    assert_equal(_definition_error(245), _unsupported(_QUERY_WHERE, "json"))
    assert_equal(_definition_error(11), _unsupported(_QUERY_WHERE, "time"))
    assert_equal(
        _definition_error(254, flags=256), _unsupported(_QUERY_WHERE, "enum")
    )
    assert_equal(
        _definition_error(254, flags=2048), _unsupported(_QUERY_WHERE, "set")
    )
    assert_equal(
        _definition_error(255), _unsupported(_QUERY_WHERE, "geometry")
    )
    assert_equal(_definition_error(6), _unsupported(_QUERY_WHERE, "null"))
    assert_equal(
        _definition_error(16, length=8), _unsupported(_QUERY_WHERE, "bit(8)")
    )
    assert_equal(
        _definition_error(246, length=41, decimals=2),
        _unsupported(_QUERY_WHERE, "decimal(39,2)"),
    )
    assert_equal(
        _definition_error(0), _unsupported(_QUERY_WHERE, "type 0")
    )
    assert_equal(
        _definition_error(242), _unsupported(_QUERY_WHERE, "type 242")
    )
    assert_equal(
        _definition_error(15), _unsupported(_QUERY_WHERE, "type 15")
    )


def test_a_query_refusal_names_no_table() raises:
    assert_equal(
        _definition_error(245),
        "DATABASE_TYPE_UNSUPPORTED: describe mysql://127.0.0.1:3306/shop"
        " column=c: MySQL type json, which komira does not read",
    )


def test_info_helpers_tell_kinds_apart() raises:
    assert_true(MysqlColumnInfo("c", MY_COL_UINT16).is_integer())
    assert_true(MysqlColumnInfo("c", MY_COL_YEAR).is_integer())
    assert_false(MysqlColumnInfo("c", MY_COL_FLOAT64).is_integer())
    assert_true(MysqlColumnInfo("c", MY_COL_BOOLEAN_BIT).is_boolean())
    assert_false(MysqlColumnInfo("c", MY_COL_INT8).is_boolean())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

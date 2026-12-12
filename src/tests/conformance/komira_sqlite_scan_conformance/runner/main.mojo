# =============================================================================
# types_writer -- writes the database `types.db` of the SQLite scan conformance
# =============================================================================
#
# The program behind the `:types_database` build action:
#
#   types_writer --out-dir <dir>
#
# writes `<dir>/types.db` through SqliteDatabase: one table `t` with a column
# for each row of the declared-type table of docs/design/database_source.md
# (and the declared types that fall to "anything else"), and five rows: a row
# of ordinary values, a row of limits (int64 and double extremes, a 16-byte
# BLOB, non-ASCII text), a row of NULLs, a row of the other sign and the empty
# string, and a row of text holding a TAB, a line feed and double quotes. Every
# value is one both komira's reader and DuckDB's `sqlite_scanner` read: a
# column holds values of the storage class its declared type takes (the
# BOOLEAN column the integers 0 and 1, as SQLite stores a boolean), and the
# columns that take a number are never given a whole-number REAL (SQLite would
# store it as an INTEGER there). A failed statement ends the program with an
# error, so the build action fails.

from std.os import makedirs
from std.sys import argv

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase

comptime RT = BlockingRuntime[NoopSink]


def _flag(name: String) raises -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    raise Error("types_writer: missing " + name + " <value>")


def _statements() -> List[String]:
    var out = List[String]()
    out.append(
        String(
            "CREATE TABLE t (id INTEGER, c_integer INTEGER, c_int INT,"
            " c_bigint BIGINT, c_tinyint TINYINT, c_varchar VARCHAR(10),"
            " c_character CHARACTER(5), c_nchar NCHAR(5), c_clob CLOB,"
            " c_text TEXT, c_blob BLOB, c_untyped, c_real REAL,"
            " c_float FLOAT, c_double DOUBLE, c_double_precision DOUBLE"
            " PRECISION, c_decimal DECIMAL(10,2), c_numeric NUMERIC,"
            " c_floating_point FLOATING POINT, c_date DATE,"
            " c_datetime DATETIME, c_timestamp TIMESTAMP, c_time TIME,"
            " c_boolean BOOLEAN, c_json JSON)"
        )
    )
    out.append(
        String(
            "INSERT INTO t VALUES (1, 1, 2, 3, 4, 'abc', 'hello', 'nchr',"
            " 'clob text', 'text value',"
            " X'00112233445566778899aabbccddeeff', X'cafe', 0.5, 1.5, 2.25,"
            " 3.75, 12.5, 7.25, 42, '2026-12-02', '2026-12-02 03:04:05',"
            " '2026-12-02 03:04:05', '2026-12-02 03:04:05', 1,"
            " '{\"a\":1}')"
        )
    )
    out.append(
        String(
            "INSERT INTO t VALUES (2, 2147483647, -2147483648,"
            " 9223372036854775807, 127, 'ten chars!', 'abcde', 'x', 'c',"
            " 'héllo wörld', X'ff00ff00ff00ff00ff00ff00ff00ff00',"
            " X'00', 1e10, -0.001, 1.7976931348623157e308, 1e-300,"
            " 99999999.99, -0.125, 9223372036854775807, '2000-02-29',"
            " '2000-02-29 23:59:59.123456', '1969-12-31 23:59:59.25',"
            " '2026-12-31 12:00:00.5', 0, '[1,2]')"
        )
    )
    out.append(
        String(
            "INSERT INTO t VALUES (3, NULL, NULL, NULL, NULL, NULL, NULL,"
            " NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,"
            " NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL)"
        )
    )
    out.append(
        String(
            "INSERT INTO t VALUES (4, -1, 0, -9223372036854775808, -128, '',"
            " '', '', '', '', X'0102030405060708090a0b0c0d0e0f10', X'7f',"
            " 0.0, -1.5, -2.5e-5, -3.25, -0.5, 0.5, 0, '1969-12-31',"
            " '1969-12-31 00:00:00', '1969-12-31 00:00:00',"
            " '1969-12-31 00:00:00', 0, '{}')"
        )
    )
    out.append(
        String(
            "INSERT INTO t VALUES (5, 100, 200, 300, 0, 'a b', 'z', 'n',"
            " 'a' || char(9) || 'b' || char(10) || '\"q\"', 'say \"hi\"',"
            " X'00000000000000000000000000000000', X'ab', 1234.5678, 0.1,"
            " 1e-7, 123456.789, 1234.56, -3.5, 7, '2026-12-05',"
            " '2026-12-05 00:00:01', '2026-12-05 00:00:01.000001',"
            " '2026-12-05 23:59:59', 1, '\"s\"')"
        )
    )
    return out^


def main() raises:
    var dir = _flag("--out-dir")
    makedirs(dir, exist_ok=True)
    var stmts = _statements()
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(dir + "/types.db")
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())

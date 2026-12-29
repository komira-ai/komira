# =============================================================================
# SQLite writes against the pinned DuckDB's sqlite extension
# =============================================================================
#
# The table `t` of four rows is written twice: by the pinned DuckDB through
# `ATTACH ... (TYPE sqlite)` and `CREATE TABLE ... AS` (:duck_written,
# oracle/written.sql), and by komira's SqliteTableWriter from an Arrow batch
# holding the same typed values (:komira_written, runner/written.mojo). The
# files are compared column by column.
#
#   * test_sqlite_types_match_duckdb: for each column, the declared type and
#     NOT NULL flag (`pragma_table_info`) and, for every row, the storage class
#     and the value (`typeof(c)`, `quote(c)`) equal DuckDB's.
#   * test_types_komira_refuses_on_purpose_are_refused: each type komira does
#     not write (the named list below, with its reason) is refused by the
#     writer with DATABASE_TYPE_UNSUPPORTED naming the column, before a file is
#     made.

from std.os import rmdir
from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from db_sqlite import (
    SqliteTableReader,
    SqliteTableWriter,
    TABLE_WRITE_CREATE,
)
from runtime_paths import data_path


def _cells(path: String, sql: String) raises -> List[List[String]]:
    """The rows of `sql` against `path`, each a list of the cells' text, with
    `<NULL>` for a NULL."""
    var out = List[List[String]]()
    var r = SqliteTableReader(path, query=sql, batch_rows=1000, busy_timeout_ms=0)
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        for row in range(batch.num_rows()):
            var line = List[String]()
            for c in range(batch.num_columns()):
                if batch.column_at(c).is_null_at(row):
                    line.append(String("<NULL>"))
                else:
                    line.append(
                        String(
                            unsafe_from_utf8=Span(
                                batch.column_at(c).as_binary().get(row)
                            )
                        )
                    )
            out.append(line^)
    return out^


def _join(row: List[String]) -> String:
    var s = String()
    for i in range(len(row)):
        if i > 0:
            s += " | "
        s += row[i]
    return s^


def test_sqlite_types_match_duckdb() raises:
    var duck = data_path("duck") + "/duck.db"
    var komira = data_path("komira.db")
    var info = String(
        "SELECT name, type, \"notnull\" FROM pragma_table_info('t') ORDER BY cid"
    )
    var duck_info = _cells(duck, info)
    var komira_info = _cells(komira, info)
    assert_equal(len(duck_info), 26, "the oracle table has every column")
    assert_equal(len(komira_info), len(duck_info))
    for i in range(len(duck_info)):
        assert_equal(
            _join(komira_info[i]),
            _join(duck_info[i]),
            "declared type of column " + String(i),
        )
    for i in range(len(duck_info)):
        var name = duck_info[i][0]
        var sql = (
            String('SELECT typeof("') + name + '"), quote("' + name
            + '") FROM t ORDER BY id'
        )
        var want = _cells(duck, sql)
        var got = _cells(komira, sql)
        assert_equal(len(want), 4)
        assert_equal(len(got), 4)
        for r in range(4):
            assert_equal(
                _join(got[r]),
                _join(want[r]),
                "storage class and value of " + name + ", row " + String(r + 1),
            )


struct _Refused(Copyable, Movable):
    """A type DuckDB writes to SQLite that komira refuses on purpose."""

    var column: String
    var arrow_type: ArrowType
    var arrow_name: String
    var reason: String

    def __init__(
        out self,
        column: String,
        arrow_type: ArrowType,
        arrow_name: String,
        reason: String,
    ):
        self.column = column
        self.arrow_type = arrow_type
        self.arrow_name = arrow_name
        self.reason = reason


def _refused_types() -> List[_Refused]:
    """Each type komira's writer refuses, with why: the design's table
    (docs/design/database_table_write.md, Types) refuses UBIGINT, HUGEINT,
    UHUGEINT, INTERVAL and nested types, and an Arrow type DuckDB has no
    counterpart for is refused rather than cast."""
    var out = List[_Refused]()
    out.append(
        _Refused(
            "c_ubigint",
            ArrowType.UINT64,
            "uint64",
            "UBIGINT: SQLite's INTEGER is signed 64-bit, so a value above"
            " 9223372036854775807 has no exact INTEGER",
        )
    )
    out.append(
        _Refused(
            "c_interval",
            ArrowType.INTERVAL_MONTH_DAY_NANO,
            "interval[month_day_nano]",
            "INTERVAL: the design refuses it for SQLite",
        )
    )
    out.append(
        _Refused(
            "c_list",
            ArrowType.LIST,
            "list",
            "nested types: SQLite has no list column",
        )
    )
    out.append(
        _Refused(
            "c_struct",
            ArrowType.STRUCT,
            "struct",
            "nested types: SQLite has no struct column",
        )
    )
    out.append(
        _Refused(
            "c_map",
            ArrowType.MAP,
            "map",
            "nested types: SQLite has no map column",
        )
    )
    out.append(
        _Refused(
            "c_null",
            ArrowType.NULL,
            "null",
            "the NULL type: a column of no type has no declared type to write",
        )
    )
    return out^


def test_types_komira_refuses_on_purpose_are_refused() raises:
    var refused = _refused_types()
    # One directory for every refusal: none creates a file, so it is empty at
    # the end and removed with `rmdir`, which refuses a directory that holds
    # anything.
    var dir = mkdtemp()
    for i in range(len(refused)):
        ref one = refused[i]
        assert_true(one.reason.byte_length() > 0, "a refusal has its reason")
        var path = dir + "/refused.db"
        var sb = SchemaBuilder()
        sb.add_field(Field("id", ArrowType.INT64, True))
        sb.add_field(Field(one.column, one.arrow_type, True))
        var msg = String()
        try:
            _ = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, sb.build(), 0)
        except e:
            msg = String(e)
        assert_equal(
            msg,
            "DATABASE_TYPE_UNSUPPORTED: write sqlite:" + path + " table=t column="
            + one.column + ": the type " + one.arrow_name
            + " cannot be written to SQLite",
        )
        assert_false(exists(path), one.reason)
    rmdir(dir)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

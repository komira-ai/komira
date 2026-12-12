# The pushed conditions and the written limit of SqliteTableReader
# (docs/design/database_source.md, "Pushdown"): `where=` conditions that are
# provably exact are written into the table read's SELECT, each value bound to
# its own `?n`, and `limit=` is written as `LIMIT n`; every other condition is
# left out, so the database returns every row komira would keep. `sql()` is the
# text of the statement the reader runs. Each database file is built in this
# run's scratch directory through SqliteDatabase.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import (
    SQLITE_OP_EQ,
    SQLITE_OP_GE,
    SQLITE_OP_GT,
    SQLITE_OP_LE,
    SQLITE_OP_LT,
    SQLITE_OP_NE,
    SQLITE_PUSHED_CONDITIONS_MAX,
    SQLITE_PUSHED_VALUES_MAX,
    SqliteArg,
    SqliteCondition,
    SqliteDatabase,
    SqliteTableReader,
)

comptime RT = BlockingRuntime[NoopSink]


def _db_file(name: String) raises -> String:
    return mkdtemp() + "/" + name


def _exec_all(path: String, stmts: List[String]) raises:
    """Run each statement on a fresh read-write connection, then close it."""
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _numbers(name: String) raises -> String:
    """The table `t (id INTEGER, label TEXT)`: ids -2 to 2, then the 64-bit
    limits, then a NULL id."""
    var path = _db_file(name)
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, label TEXT)"),
        String("INSERT INTO t VALUES (-2, 'm2')"),
        String("INSERT INTO t VALUES (-1, 'm1')"),
        String("INSERT INTO t VALUES (0, 'z')"),
        String("INSERT INTO t VALUES (1, 'p1')"),
        String("INSERT INTO t VALUES (2, 'p2')"),
        String("INSERT INTO t VALUES (-9223372036854775808, 'min')"),
        String("INSERT INTO t VALUES (9223372036854775807, 'max')"),
        String("INSERT INTO t VALUES (NULL, 'null')"),
    ]
    _exec_all(path, ddl)
    return path


def _words(name: String) raises -> String:
    """The table `w (id INTEGER, name TEXT, nc TEXT COLLATE NOCASE, rt
    VARCHAR(8) COLLATE RTRIM)`. The rows put byte order and the collations
    apart: 'B' sorts before 'a' by bytes, NOCASE folds 'A' to 'a', and RTRIM
    makes 'a ' equal to 'a'."""
    var path = _db_file(name)
    var ddl: List[String] = [
        String(
            "CREATE TABLE w (id INTEGER, name TEXT, nc TEXT COLLATE NOCASE,"
            " rt VARCHAR(8) COLLATE RTRIM)"
        ),
        String("INSERT INTO w VALUES (1, 'B', 'B', 'a ')"),
        String("INSERT INTO w VALUES (2, 'a', 'a', 'a')"),
        String("INSERT INTO w VALUES (3, 'b', 'A', 'b')"),
        String("INSERT INTO w VALUES (4, '', '', '')"),
        String("INSERT INTO w VALUES (5, 'é', 'é', 'é')"),
        String("INSERT INTO w VALUES (6, NULL, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    return path


def _reader(
    path: String,
    table: String,
    var where: List[SqliteCondition],
    limit: Int = -1,
    columns: Optional[List[String]] = None,
) raises -> SqliteTableReader:
    return SqliteTableReader(
        path,
        table=table,
        columns=columns.copy(),
        where=where^,
        limit=limit,
        batch_rows=3,
        busy_timeout_ms=0,
    )


def _one(column: String, op: Int, var value: SqliteArg) -> List[SqliteCondition]:
    var out = List[SqliteCondition]()
    out.append(SqliteCondition.compare(column, op, value^))
    return out^


def _ids(mut r: SqliteTableReader) raises -> String:
    """The first column of every row the reader yields, as int64, joined by
    commas; a NULL is `null`."""
    var out = String()
    var first = True
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        ref col = batch.column_at(0)
        var ints = col.as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if not first:
                out += ","
            first = False
            if col.is_null_at(i):
                out += "null"
            else:
                out += String(ints.get(i))
    return out^


def _read(
    path: String, table: String, var where: List[SqliteCondition]
) raises -> Tuple[String, String]:
    """The SQL of a read of `table` with `where`, and the ids it returns."""
    var r = _reader(path, table, where^)
    var sql = r.sql()
    return (sql^, _ids(r))


comptime _ALL_NUMBERS = "-2,-1,0,1,2,-9223372036854775808,9223372036854775807,null"
comptime _ALL_WORDS = "1,2,3,4,5,6"


# -----------------------------------------------------------------------------
# What is pushed: integer and text comparisons, IN lists, the limit
# -----------------------------------------------------------------------------
def test_each_integer_comparison_is_written_and_keeps_exactly_its_rows() raises:
    var path = _numbers("int_ops.db")
    var ops: List[Int] = [
        SQLITE_OP_EQ, SQLITE_OP_NE, SQLITE_OP_LT, SQLITE_OP_LE, SQLITE_OP_GT, SQLITE_OP_GE
    ]
    var spelled: List[String] = ["=", "<>", "<", "<=", ">", ">="]
    var kept: List[String] = [
        "0",
        "-2,-1,1,2,-9223372036854775808,9223372036854775807",
        "-2,-1,-9223372036854775808",
        "-2,-1,0,-9223372036854775808",
        "1,2,9223372036854775807",
        "0,1,2,9223372036854775807",
    ]
    for i in range(len(ops)):
        var got = _read(path, "t", _one("id", ops[i], SqliteArg.integer(0)))
        assert_equal(
            got[0], String('SELECT * FROM "t" WHERE "id" ') + spelled[i] + " ?1"
        )
        assert_equal(got[1], kept[i])


def test_the_64_bit_integer_limits_are_bound_exactly() raises:
    var path = _numbers("int_limits.db")
    var lo = _read(
        path, "t", _one("id", SQLITE_OP_LE, SqliteArg.integer(Int64.MIN))
    )
    assert_equal(lo[0], 'SELECT * FROM "t" WHERE "id" <= ?1')
    assert_equal(lo[1], "-9223372036854775808")
    var hi = _read(
        path, "t", _one("id", SQLITE_OP_GE, SqliteArg.integer(Int64.MAX))
    )
    assert_equal(hi[1], "9223372036854775807")


def test_an_integer_in_list_binds_one_parameter_per_value() raises:
    var path = _numbers("int_in.db")
    var values: List[SqliteArg] = [
        SqliteArg.integer(2), SqliteArg.integer(-1), SqliteArg.integer(7)
    ]
    var where = List[SqliteCondition]()
    where.append(SqliteCondition.one_of("id", values^))
    var got = _read(path, "t", where^)
    assert_equal(got[0], 'SELECT * FROM "t" WHERE "id" IN (?1, ?2, ?3)')
    assert_equal(got[1], "-1,2")


def test_each_text_comparison_names_the_binary_collation_and_orders_by_bytes() raises:
    var path = _words("text_ops.db")
    var ops: List[Int] = [
        SQLITE_OP_EQ, SQLITE_OP_NE, SQLITE_OP_LT, SQLITE_OP_LE, SQLITE_OP_GT, SQLITE_OP_GE
    ]
    var spelled: List[String] = ["=", "<>", "<", "<=", ">", ">="]
    # By bytes: '' < 'B' < 'a' < 'b' < 'é' (0xC3 0xA9).
    var kept: List[String] = ["2", "1,3,4,5", "1,4", "1,2,4", "3,5", "2,3,5"]
    for i in range(len(ops)):
        var got = _read(path, "w", _one("name", ops[i], SqliteArg.text("a")))
        assert_equal(
            got[0],
            String('SELECT * FROM "w" WHERE "name" COLLATE BINARY ')
            + spelled[i]
            + " ?1",
        )
        assert_equal(got[1], kept[i])


def test_a_text_range_on_a_nocase_column_keeps_every_row_bytes_keep() raises:
    """Under the column's NOCASE, 'B' < 'b' is false and 'A' = 'a'; komira
    orders by bytes, so it keeps 'B' and 'A' for `nc < 'b'`, and so does the
    pushed comparison, which names BINARY."""
    var path = _words("nocase.db")
    var got = _read(path, "w", _one("nc", SQLITE_OP_LT, SqliteArg.text("b")))
    assert_equal(got[0], 'SELECT * FROM "w" WHERE "nc" COLLATE BINARY < ?1')
    assert_equal(got[1], "1,2,3,4")
    var eq = _read(path, "w", _one("nc", SQLITE_OP_EQ, SqliteArg.text("a")))
    assert_equal(eq[1], "2")
    var ne = _read(path, "w", _one("nc", SQLITE_OP_NE, SqliteArg.text("a")))
    assert_equal(ne[1], "1,3,4,5")


def test_a_text_range_on_an_rtrim_column_keeps_trailing_spaces() raises:
    """Under the column's RTRIM, 'a ' > 'a' is false; by bytes it is true."""
    var path = _words("rtrim.db")
    var got = _read(path, "w", _one("rt", SQLITE_OP_GT, SqliteArg.text("a")))
    assert_equal(got[0], 'SELECT * FROM "w" WHERE "rt" COLLATE BINARY > ?1')
    assert_equal(got[1], "1,3,5")
    var eq = _read(path, "w", _one("rt", SQLITE_OP_EQ, SqliteArg.text("a")))
    assert_equal(eq[1], "2")


def test_a_text_in_list_names_the_binary_collation() raises:
    var path = _words("text_in.db")
    var values: List[SqliteArg] = [SqliteArg.text("a"), SqliteArg.text("")]
    var where = List[SqliteCondition]()
    where.append(SqliteCondition.one_of("nc", values^))
    var got = _read(path, "w", where^)
    assert_equal(got[0], 'SELECT * FROM "w" WHERE "nc" COLLATE BINARY IN (?1, ?2)')
    assert_equal(got[1], "2,4")


def test_several_conditions_are_joined_by_and_and_numbered_in_order() raises:
    var path = _words("and.db")
    var where = List[SqliteCondition]()
    where.append(SqliteCondition.compare("id", SQLITE_OP_GT, SqliteArg.integer(1)))
    where.append(SqliteCondition.compare("name", SQLITE_OP_GE, SqliteArg.text("a")))
    var values: List[SqliteArg] = [SqliteArg.integer(3), SqliteArg.integer(5)]
    where.append(SqliteCondition.one_of("id", values^))
    var got = _read(path, "w", where^)
    assert_equal(
        got[0],
        'SELECT * FROM "w" WHERE "id" > ?1 AND "name" COLLATE BINARY >= ?2'
        ' AND "id" IN (?3, ?4)',
    )
    assert_equal(got[1], "3,5")


def test_a_text_value_is_bound_and_never_written_into_the_text() raises:
    var path = _db_file("bound.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, s TEXT)"),
        String("INSERT INTO t VALUES (1, 'it''s ?1 \"x\" --')"),
        String("INSERT INTO t VALUES (2, 'its')"),
    ]
    _exec_all(path, ddl)
    var got = _read(
        path, "t", _one("s", SQLITE_OP_EQ, SqliteArg.text("it's ?1 \"x\" --"))
    )
    assert_equal(got[0], 'SELECT * FROM "t" WHERE "s" COLLATE BINARY = ?1')
    assert_equal(got[1], "1")


def test_a_column_name_with_a_double_quote_is_quoted_in_the_condition() raises:
    var path = _db_file("quoted.db")
    var ddl: List[String] = [
        String('CREATE TABLE t ("we""ird" INTEGER)'),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES (2)"),
    ]
    _exec_all(path, ddl)
    var got = _read(path, "t", _one('we"ird', SQLITE_OP_EQ, SqliteArg.integer(2)))
    assert_equal(got[0], 'SELECT * FROM "t" WHERE "we""ird" = ?1')
    assert_equal(got[1], "2")


def test_the_limit_is_written_into_the_select() raises:
    var path = _numbers("limit.db")
    var r = _reader(path, "t", List[SqliteCondition](), limit=2)
    assert_equal(r.sql(), 'SELECT * FROM "t" LIMIT 2')
    assert_equal(_ids(r), "-2,-1")
    var cols: List[String] = ["id", "label"]
    var p = _reader(
        path,
        "t",
        _one("id", SQLITE_OP_GT, SqliteArg.integer(0)),
        limit=1,
        columns=Optional(cols^),
    )
    assert_equal(p.sql(), 'SELECT "id","label" FROM "t" WHERE "id" > ?1 LIMIT 1')
    assert_equal(_ids(p), "1")
    var zero = _reader(path, "t", List[SqliteCondition](), limit=0)
    assert_equal(zero.sql(), 'SELECT * FROM "t" LIMIT 0')
    assert_equal(_ids(zero), "")


def test_a_read_with_no_condition_and_no_limit_is_the_bare_select() raises:
    var path = _numbers("bare.db")
    var r = _reader(path, "t", List[SqliteCondition]())
    assert_equal(r.sql(), 'SELECT * FROM "t"')
    assert_equal(_ids(r), String(_ALL_NUMBERS))


def test_a_query_reports_its_own_text_as_its_sql() raises:
    var path = _numbers("query_sql.db")
    var text = String("SELECT id FROM t WHERE id > 0 -- komira writes nothing here")
    var r = SqliteTableReader(
        path, query=text, limit=1, batch_rows=3, busy_timeout_ms=0
    )
    assert_equal(r.sql(), text)


def test_where_with_a_query_is_refused() raises:
    var path = _numbers("query_where.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            query=String("SELECT id FROM t"),
            where=_one("id", SQLITE_OP_EQ, SqliteArg.integer(1)),
            batch_rows=3,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(refused, "SqliteTableReader: where= applies to table= only")


# -----------------------------------------------------------------------------
# What is not pushed: the database would keep different rows than komira
# -----------------------------------------------------------------------------
def test_a_column_without_text_affinity_takes_no_text_condition() raises:
    """`JSON` gives the column NUMERIC affinity, so SQLite would turn the
    bound '5' into the integer 5 and compare '+' (a TEXT, greater than every
    number) as not less than it; by bytes '+' < '5'. The condition is left
    out and komira's filter keeps '+'."""
    var path = _db_file("numeric_affinity.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER, j JSON)"),
        String("INSERT INTO t VALUES (1, '+')"),
        String("INSERT INTO t VALUES (2, 'abc')"),
    ]
    _exec_all(path, ddl)
    var got = _read(path, "t", _one("j", SQLITE_OP_LT, SqliteArg.text("5")))
    assert_equal(got[0], 'SELECT * FROM "t"')
    assert_equal(got[1], "1,2")
    var eq = _read(path, "t", _one("j", SQLITE_OP_EQ, SqliteArg.text("+")))
    assert_equal(eq[0], 'SELECT * FROM "t"')


def test_real_date_timestamp_and_blob_columns_take_no_condition() raises:
    var path = _db_file("other_types.db")
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (id INTEGER, price REAL, d DATE, ts TIMESTAMP,"
            " raw BLOB, untyped)"
        ),
        String(
            "INSERT INTO t VALUES (1, 1.0, '2026-10-01', '2026-10-01 10:00:00',"
            " x'01', 1)"
        ),
        String(
            "INSERT INTO t VALUES (2, 2.0, '2026-10-02', '2026-10-02 10:00:00',"
            " x'02', 2)"
        ),
    ]
    _exec_all(path, ddl)
    var columns: List[String] = ["price", "d", "ts", "raw", "untyped"]
    for i in range(len(columns)):
        var as_int = _read(
            path, "t", _one(columns[i], SQLITE_OP_EQ, SqliteArg.integer(1))
        )
        assert_equal(as_int[0], 'SELECT * FROM "t"')
        assert_equal(as_int[1], "1,2")
        var as_text = _read(
            path, "t", _one(columns[i], SQLITE_OP_EQ, SqliteArg.text("2026-10-01"))
        )
        assert_equal(as_text[0], 'SELECT * FROM "t"')


def test_a_value_of_another_class_than_the_column_is_not_pushed() raises:
    var path = _words("other_class.db")
    var cases = List[List[SqliteCondition]]()
    cases.append(_one("id", SQLITE_OP_EQ, SqliteArg.text("1")))
    cases.append(_one("name", SQLITE_OP_EQ, SqliteArg.integer(1)))
    cases.append(_one("id", SQLITE_OP_EQ, SqliteArg.real(1.0)))
    cases.append(_one("name", SQLITE_OP_EQ, SqliteArg.blob(List[UInt8]())))
    var mixed: List[SqliteArg] = [SqliteArg.integer(1), SqliteArg.text("2")]
    var in_mixed = List[SqliteCondition]()
    in_mixed.append(SqliteCondition.one_of("id", mixed^))
    cases.append(in_mixed^)
    for i in range(len(cases)):
        var got = _read(path, "w", cases[i].copy())
        assert_equal(got[0], 'SELECT * FROM "w"')
        assert_equal(got[1], String(_ALL_WORDS))


def test_an_empty_in_list_is_not_pushed() raises:
    var path = _words("empty_in.db")
    var where = List[SqliteCondition]()
    where.append(SqliteCondition.one_of("id", List[SqliteArg]()))
    var got = _read(path, "w", where^)
    assert_equal(got[0], 'SELECT * FROM "w"')


def test_a_condition_on_a_column_the_table_lacks_is_not_pushed() raises:
    var path = _words("lacks.db")
    var where = _one("gone", SQLITE_OP_EQ, SqliteArg.integer(1))
    where.append(SqliteCondition.compare("ID", SQLITE_OP_EQ, SqliteArg.integer(1)))
    where.append(SqliteCondition.compare("id", SQLITE_OP_EQ, SqliteArg.integer(4)))
    var got = _read(path, "w", where^)
    assert_equal(got[0], 'SELECT * FROM "w" WHERE "id" = ?1')
    assert_equal(got[1], "4")


def test_a_utf16_database_takes_text_equality_but_no_text_range() raises:
    """In a UTF-16le file BINARY compares UTF-16 bytes: U+0100 (00 01) sorts
    before U+00FF (FF 00), while by UTF-8 bytes (C4 80, C3 BF) it sorts after.
    Equality and inequality are the same in both encodings."""
    var path = _db_file("utf16.db")
    var ddl: List[String] = [
        String("PRAGMA encoding = 'UTF-16le'"),
        String("CREATE TABLE t (id INTEGER, s TEXT)"),
        String("INSERT INTO t VALUES (1, 'ÿ')"),
        String("INSERT INTO t VALUES (2, 'Ā')"),
    ]
    _exec_all(path, ddl)
    var lt = _read(path, "t", _one("s", SQLITE_OP_LT, SqliteArg.text("Ā")))
    assert_equal(lt[0], 'SELECT * FROM "t"')
    assert_equal(lt[1], "1,2")
    var eq = _read(path, "t", _one("s", SQLITE_OP_EQ, SqliteArg.text("Ā")))
    assert_equal(eq[0], 'SELECT * FROM "t" WHERE "s" COLLATE BINARY = ?1')
    assert_equal(eq[1], "2")
    var ne = _read(path, "t", _one("s", SQLITE_OP_NE, SqliteArg.text("Ā")))
    assert_equal(ne[0], 'SELECT * FROM "t" WHERE "s" COLLATE BINARY <> ?1')
    assert_equal(ne[1], "1")
    var values: List[SqliteArg] = [SqliteArg.text("ÿ")]
    var in_list = List[SqliteCondition]()
    in_list.append(SqliteCondition.one_of("s", values^))
    var inl = _read(path, "t", in_list^)
    assert_equal(inl[0], 'SELECT * FROM "t" WHERE "s" COLLATE BINARY IN (?1)')
    assert_equal(inl[1], "1")


def test_a_view_takes_no_condition_but_takes_the_limit() raises:
    var path = _numbers("view.db")
    var ddl: List[String] = [
        String("CREATE VIEW v AS SELECT id, label FROM t"),
    ]
    _exec_all(path, ddl)
    var r = _reader(
        path, "v", _one("id", SQLITE_OP_EQ, SqliteArg.integer(1)), limit=3
    )
    assert_equal(r.sql(), 'SELECT * FROM "v" LIMIT 3')
    assert_equal(_ids(r), "-2,-1,0")


def test_conditions_past_the_count_cap_are_left_out() raises:
    var path = _numbers("count_cap.db")
    var where = List[SqliteCondition]()
    var want = String('SELECT * FROM "t" WHERE ')
    for i in range(SQLITE_PUSHED_CONDITIONS_MAX + 1):
        where.append(
            SqliteCondition.compare("id", SQLITE_OP_GE, SqliteArg.integer(Int64(-i)))
        )
        if i < SQLITE_PUSHED_CONDITIONS_MAX:
            if i > 0:
                want += " AND "
            want += String('"id" >= ?') + String(i + 1)
    var got = _read(path, "t", where^)
    assert_equal(got[0], want)
    assert_equal(got[1], "0,1,2,9223372036854775807")


def test_an_in_list_past_the_value_cap_is_left_out_and_later_ones_still_go() raises:
    var path = _numbers("value_cap.db")
    var at_cap = List[SqliteArg]()
    var past_cap = List[SqliteArg]()
    for i in range(SQLITE_PUSHED_VALUES_MAX + 1):
        if i < SQLITE_PUSHED_VALUES_MAX:
            at_cap.append(SqliteArg.integer(Int64(i)))
        past_cap.append(SqliteArg.integer(Int64(i)))
    var where = List[SqliteCondition]()
    where.append(SqliteCondition.one_of("id", past_cap^))
    where.append(SqliteCondition.compare("id", SQLITE_OP_LT, SqliteArg.integer(2)))
    var got = _read(path, "t", where^)
    assert_equal(got[0], 'SELECT * FROM "t" WHERE "id" < ?1')
    assert_equal(got[1], "-2,-1,0,1,-9223372036854775808")
    var fits = List[SqliteCondition]()
    fits.append(SqliteCondition.one_of("id", at_cap^))
    var r = _reader(path, "t", fits^)
    var sql = r.sql()
    assert_true(sql.startswith('SELECT * FROM "t" WHERE "id" IN (?1, ?2, '), sql)
    assert_true(
        sql.endswith(String(", ?") + String(SQLITE_PUSHED_VALUES_MAX) + ")"), sql
    )
    assert_equal(_ids(r), "0,1,2")
    var more = List[SqliteCondition]()
    var one: List[SqliteArg] = [SqliteArg.integer(0)]
    more.append(SqliteCondition.one_of("id", _values_at_cap()))
    more.append(SqliteCondition.one_of("id", one^))
    var both = _reader(path, "t", more^)
    assert_false("?1000" in both.sql(), both.sql())
    assert_equal(_ids(both), "0,1,2")


def _values_at_cap() -> List[SqliteArg]:
    var out = List[SqliteArg]()
    for i in range(SQLITE_PUSHED_VALUES_MAX):
        out.append(SqliteArg.integer(Int64(i)))
    return out^


def test_a_row_the_pushed_condition_excludes_is_never_read() raises:
    """The one way a push changes an outcome (the design's "Pushdown"): a
    text value in an INTEGER column is refused when read, and a pushed
    condition that excludes its row means it is never read."""
    var path = _db_file("never_read.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (id INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES ('not a number')"),
    ]
    _exec_all(path, ddl)
    var got = _read(path, "t", _one("id", SQLITE_OP_EQ, SqliteArg.integer(1)))
    assert_equal(got[1], "1")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

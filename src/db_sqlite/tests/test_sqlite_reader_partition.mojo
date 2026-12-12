# A query read split on an integer column (`partition=`): the ranges are read
# one after another on one connection inside one read transaction, and
# together they are exactly the rows of one read of the query: NULLs, values
# below and above the range, the int64 limits, more partitions than values,
# an empty result and a column of only NULLs. The cut points, the statement
# of each range and the MIN/MAX statement are asserted as text. One read is
# one snapshot across every range (a WAL writer's commit between two ranges
# is not seen; a rollback-journal writer waits until the last range ends).
# Every refusal is asserted by its full message. Database files are built in
# this run's scratch directory; every busy timeout is 0, so nothing waits on a
# clock.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteArg, SqliteDatabase, SqlitePartition, SqliteTableReader
from db_sqlite.partition import (
    _bounds_sql,
    _partition_count,
    _partition_cut,
    _partition_sql,
)

comptime RT = BlockingRuntime[NoopSink]

comptime I64_MIN = Int64.MIN
comptime I64_MAX = Int64.MAX


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _table(rows: List[String]) raises -> String:
    """A file holding `t (a INTEGER, s TEXT)`, one row per value of `rows` in
    that order (a value is SQL text: `NULL`, `-5`), `s` its text."""
    var path = mkdtemp() + "/t.db"
    var ddl = List[String]()
    ddl.append(String("CREATE TABLE t (a INTEGER, s TEXT)"))
    for i in range(len(rows)):
        ddl.append(
            String("INSERT INTO t VALUES (")
            + rows[i]
            + ", 'r"
            + String(i)
            + "')"
        )
    _exec_all(path, ddl)
    return path^


def _values(mut r: SqliteTableReader) raises -> String:
    """The rest of the read's values of column 0 (int64), comma-separated,
    `null` for a NULL, in the order read."""
    var out = String()
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            if col.is_null(i):
                out += "null"
            else:
                out += String(col.get(i))
    return out^


def _next_rows(mut r: SqliteTableReader) raises -> Int:
    """The number of rows of the reader's next batch, which must exist."""
    var next = r.next_batch()
    return next.take().num_rows()


def _batch_sizes(mut r: SqliteTableReader) raises -> String:
    var out = String()
    while True:
        var b = r.next_batch()
        if not b:
            break
        if out.byte_length() > 0:
            out += ","
        out += String(b.take().num_rows())
    return out^


def _read(
    path: String,
    query: String,
    var partition: Optional[SqlitePartition],
    batch_rows: Int = 3,
    limit: Int = -1,
) raises -> String:
    var r = SqliteTableReader(
        path,
        query=query,
        partition=partition^,
        limit=limit,
        batch_rows=batch_rows,
        busy_timeout_ms=0,
    )
    return _values(r)


def _error(path: String, query: String, var partition: SqlitePartition) -> String:
    try:
        var r = SqliteTableReader(
            path,
            query=query,
            partition=Optional(partition^),
            limit=0,
            batch_rows=10,
            busy_timeout_ms=0,
        )
        _ = r.next_batch()
    except e:
        return String(e)
    return String("<no error>")


def _partition_error(
    column: String, num: Int, lo: Optional[Int64], hi: Optional[Int64]
) -> String:
    try:
        _ = SqlitePartition(column, num, lo=lo, hi=hi)
    except e:
        return String(e)
    return String("<no error>")


comptime ROWS = "7,NULL,-5,3,100,0,NULL,9,5"


def _rows() -> List[String]:
    var out = List[String]()
    for v in String(ROWS).split(","):
        out.append(String(v))
    return out^


# ---- the cut points and the statements, as text ------------------------------


def test_the_range_is_cut_into_equal_parts_by_integer_division() raises:
    # (0, 9) holds 10 values: 3 parts cut at 0 + 10*1//3 and 0 + 10*2//3.
    assert_equal(_partition_count(0, 9, 3), 3)
    assert_equal(_partition_cut(0, 9, 3, 1), Int64(3))
    assert_equal(_partition_cut(0, 9, 3, 2), Int64(6))
    # A range of one value is one part, whatever was asked.
    assert_equal(_partition_count(4, 4, 8), 1)


def test_more_parts_than_values_cut_at_every_value() raises:
    # (0, 2) holds 3 values: 10 parts asked, 3 cut, at 1 and 2.
    assert_equal(_partition_count(0, 2, 10), 3)
    assert_equal(_partition_cut(0, 2, 3, 1), Int64(1))
    assert_equal(_partition_cut(0, 2, 3, 2), Int64(2))


def test_the_int64_limits_are_cut_without_overflow() raises:
    # The whole int64 range holds 2**64 values; 4 parts are 2**62 wide.
    assert_equal(_partition_count(I64_MIN, I64_MAX, 4), 4)
    assert_equal(_partition_cut(I64_MIN, I64_MAX, 4, 1), Int64(-4611686018427387904))
    assert_equal(_partition_cut(I64_MIN, I64_MAX, 4, 2), Int64(0))
    assert_equal(_partition_cut(I64_MIN, I64_MAX, 4, 3), Int64(4611686018427387904))
    # As many parts as an Int holds stays that many: the range is wider.
    assert_equal(_partition_count(I64_MIN, I64_MAX, Int(I64_MAX)), Int(I64_MAX))
    assert_equal(
        _partition_cut(I64_MIN, I64_MAX, Int(I64_MAX), Int(I64_MAX) - 1),
        Int64(9223372036854775805),
    )


def test_each_range_wraps_the_query_with_its_condition() raises:
    var q = String("SELECT a FROM t -- a trailing comment")
    assert_equal(
        _partition_sql(q, "a", 0, 9, 3, 0),
        "SELECT * FROM (SELECT a FROM t -- a trailing comment\n) AS p WHERE"
        ' "a" < 3 OR "a" IS NULL',
    )
    assert_equal(
        _partition_sql(q, "a", 0, 9, 3, 1),
        "SELECT * FROM (SELECT a FROM t -- a trailing comment\n) AS p WHERE"
        ' "a" >= 3 AND "a" < 6',
    )
    assert_equal(
        _partition_sql(q, "a", 0, 9, 3, 2),
        'SELECT * FROM (SELECT a FROM t -- a trailing comment\n) AS p WHERE "a" >= 6',
    )
    # One range is the query as written.
    assert_equal(_partition_sql(q, "a", 0, 9, 1, 0), q)
    # A column name is quoted, its double quotes doubled.
    assert_equal(
        _partition_sql(String("SELECT 1"), 'my "a"', I64_MIN, I64_MAX, 2, 1),
        'SELECT * FROM (SELECT 1\n) AS p WHERE "my ""a""" >= 0',
    )
    assert_equal(
        _bounds_sql(q, 'my "a"'),
        'SELECT MIN("my ""a"""), MAX("my ""a""") FROM (SELECT a FROM t -- a'
        " trailing comment\n) AS p",
    )


# ---- the rows of the ranges are the rows of one read -----------------------------


def test_ranges_read_every_row_once_with_nulls_and_values_outside_the_range() raises:
    var path = _table(_rows())
    var q = String("SELECT a, s FROM t")
    # One read, in the table's order.
    assert_equal(_read(path, q, None), "7,null,-5,3,100,0,null,9,5")
    # Three ranges of (0, 9): below 3 with the NULLs, [3, 6), from 6 up. -5
    # is below the range and 100 above it: the first and last ranges are open.
    assert_equal(
        _read(path, q, Optional(SqlitePartition("a", 3, lo=Int64(0), hi=Int64(9)))),
        "null,-5,0,null,3,5,7,100,9",
    )
    # A range far from every value puts every row in the first or last part.
    assert_equal(
        _read(
            path,
            q,
            Optional(SqlitePartition("a", 4, lo=Int64(1000), hi=Int64(2000))),
        ),
        "7,null,-5,3,100,0,null,9,5",
    )


def test_without_a_range_the_minimum_and_maximum_are_read_first() raises:
    var path = _table(_rows())
    # MIN -5 and MAX 100 hold 106 values: 2 parts cut at -5 + 106//2 = 48.
    assert_equal(
        _read(path, "SELECT a FROM t", Optional(SqlitePartition("a", 2))),
        "7,null,-5,3,0,null,9,5,100",
    )


def test_one_partition_reads_the_query_as_written() raises:
    var path = _table(_rows())
    assert_equal(
        _read(path, "SELECT a FROM t", Optional(SqlitePartition("a", 1))),
        "7,null,-5,3,100,0,null,9,5",
    )


def test_the_int64_limits_are_read_once_each() raises:
    var rows = List[String]()
    rows.append(String(I64_MAX))
    rows.append(String("0"))
    rows.append(String("-9223372036854775807 - 1"))
    rows.append(String("NULL"))
    var path = _table(rows)
    assert_equal(
        _read(path, "SELECT a FROM t", Optional(SqlitePartition("a", 4))),
        "-9223372036854775808,null,0,9223372036854775807",
    )
    assert_equal(
        _read(
            path,
            "SELECT a FROM t",
            Optional(SqlitePartition("a", 3, lo=I64_MIN, hi=I64_MAX)),
        ),
        "-9223372036854775808,null,0,9223372036854775807",
    )


def test_more_partitions_than_values_read_each_value_once() raises:
    var path = _table(_rows())
    assert_equal(
        _read(path, "SELECT a FROM t", Optional(SqlitePartition("a", 50, lo=Int64(0), hi=Int64(2)))),
        "null,-5,0,null,7,3,100,9,5",
    )


def test_an_empty_result_and_a_column_of_only_nulls_read_as_one_read() raises:
    var path = _table(_rows())
    assert_equal(
        _read(path, "SELECT a FROM t WHERE a > 1000", Optional(SqlitePartition("a", 3))),
        "",
    )
    var nulls = List[String]()
    nulls.append(String("NULL"))
    nulls.append(String("NULL"))
    var only_nulls = _table(nulls)
    assert_equal(
        _read(only_nulls, "SELECT a FROM t", Optional(SqlitePartition("a", 3))),
        "null,null",
    )


def test_a_limit_counts_rows_across_the_ranges() raises:
    var path = _table(_rows())
    var p = SqlitePartition("a", 3, lo=Int64(0), hi=Int64(9))
    assert_equal(
        _read(path, "SELECT a FROM t", Optional(p.copy()), batch_rows=1, limit=5),
        "null,-5,0,null,3",
    )
    # A limit of 0 never steps a statement: no row, no batch.
    assert_equal(_read(path, "SELECT a FROM t", Optional(p^), limit=0), "")


def test_a_batch_holds_rows_of_several_ranges() raises:
    var path = _table(_rows())
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 3, lo=Int64(0), hi=Int64(9))),
        batch_rows=4,
        busy_timeout_ms=0,
    )
    assert_equal(_batch_sizes(r), "4,4,1")
    assert_false(Bool(r.next_batch()), "an ended read stays ended")


def test_the_querys_values_are_bound_in_every_range_and_in_the_bounds_query() raises:
    var path = _table(_rows())
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(-5))
    args.append(SqliteArg.text("r8"))
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t WHERE a > ? AND s <> ?"),
        args=args^,
        partition=Optional(SqlitePartition("a", 2)),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    # MIN 0, MAX 100 of the rows the query keeps: cut at 50.
    assert_equal(_values(r), "7,3,0,9,100")


def test_every_column_keeps_its_type_through_the_ranges() raises:
    var path = mkdtemp() + "/types.db"
    var ddl: List[String] = [
        String(
            "CREATE TABLE t (a INTEGER, s TEXT, f REAL, b BLOB, d DATE,"
            " ts TIMESTAMP)"
        ),
        String(
            "INSERT INTO t VALUES (1, 'x', 1.5, x'00', '2026-12-01',"
            " '2026-12-01 10:00:00')"
        ),
        String("INSERT INTO t VALUES (2, NULL, NULL, NULL, NULL, NULL)"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path,
        query=String("SELECT * FROM t"),
        partition=Optional(SqlitePartition("a", 2)),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var plain = SqliteTableReader(
        path, query=String("SELECT * FROM t"), batch_rows=10, busy_timeout_ms=0
    )
    assert_equal(String(r.schema()), String(plain.schema()))
    var first = r.next_batch()
    var batch = first.take()
    assert_equal(batch.num_rows(), 2)
    assert_equal(batch.column_at(1).as_string().get(0), "x")
    assert_equal(batch.column_at(2).as_primitive[DType.float64]().get(0), 1.5)
    assert_true(batch.column_at(5).is_null_at(1))


def test_a_value_of_the_wrong_class_in_a_later_range_fails_the_read() raises:
    var rows = List[String]()
    rows.append(String("1"))
    rows.append(String("'ten'"))
    var path = _table(rows)
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 2, lo=Int64(0), hi=Int64(9))),
        batch_rows=1,
        busy_timeout_ms=0,
    )
    assert_equal(_batch_sizes_until_error(r), "1;" + _mismatch(path))
    assert_false(Bool(r.next_batch()), "a failed read stays ended")


def _mismatch(path: String) -> String:
    return (
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " column=a: declared as 'INTEGER' (BIGINT), found a value of storage"
        " class TEXT"
    )


def _batch_sizes_until_error(mut r: SqliteTableReader) -> String:
    var out = String()
    try:
        while True:
            var b = r.next_batch()
            if not b:
                break
            out += String(b.take().num_rows())
    except e:
        return out + ";" + String(e)
    return out


# ---- one snapshot ---------------------------------------------------------------


def _fill(mut db: SqliteDatabase, mut reactor: Reactor[RT.Sink], n: Int) raises:
    _ = db.execute[RT](reactor, "CREATE TABLE t (a INTEGER)", List[DbValue]())
    for i in range(n):
        _ = db.execute[RT](
            reactor,
            String("INSERT INTO t VALUES (") + String(i) + ")",
            List[DbValue](),
        )


def test_a_wal_commit_between_two_ranges_is_not_seen() raises:
    var path = mkdtemp() + "/wal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    w.arm_for_concurrent_use[RT](reactor, 0)
    _fill(w, reactor, 6)
    # MIN 0, MAX 5: three ranges, cut at 2 and 4, read in order.
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 3)),
        batch_rows=2,
        busy_timeout_ms=0,
    )
    assert_equal(_next_rows(r), 2)
    # The first range is read; the writer commits into the later ones.
    _ = w.execute[RT](reactor, "INSERT INTO t VALUES (3)", List[DbValue]())
    _ = w.execute[RT](reactor, "DELETE FROM t WHERE a = 5", List[DbValue]())
    assert_equal(_values(r), "2,3,4,5")
    var again = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 3)),
        batch_rows=2,
        busy_timeout_ms=0,
    )
    assert_equal(_values(again), "0,1,2,3,4,3")


def test_a_rollback_journal_writer_waits_until_the_last_range_ends() raises:
    var path = mkdtemp() + "/journal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 6)
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 3, lo=Int64(0), hi=Int64(5))),
        batch_rows=2,
        busy_timeout_ms=0,
    )
    # The first range, and the second, whose statement has not ended yet.
    assert_equal(_next_rows(r), 2)
    assert_equal(_next_rows(r), 2)
    # Mid-read, the read holds its lock.
    var refused = String("<no error>")
    try:
        _ = w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]())
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "execute: step failed for [INSERT INTO t VALUES (100)]: database is"
        " locked (sqlite extended rc=5)",
    )
    assert_equal(_values(r), "4,5")
    # The read has ended its transaction and released its lock.
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]()),
        UInt64(1),
    )


def test_dropping_a_reader_between_ranges_releases_its_lock() raises:
    var path = mkdtemp() + "/drop.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 4)
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t"),
        partition=Optional(SqlitePartition("a", 2, lo=Int64(0), hi=Int64(3))),
        batch_rows=2,
        busy_timeout_ms=0,
    )
    assert_equal(_next_rows(r), 2)
    _ = r^
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (9)", List[DbValue]()),
        UInt64(1),
    )


# ---- refusals -------------------------------------------------------------------


def test_a_column_that_is_not_in_the_result_is_refused() raises:
    var path = _table(_rows())
    assert_equal(
        _error(path, "SELECT a FROM t", SqlitePartition("A", 2)),
        String("DATABASE_PARTITION_UNSUPPORTED: read sqlite:")
        + path
        + " column=A: partition_on names no column of the query's result",
    )


def test_a_column_that_does_not_read_as_an_integer_is_refused() raises:
    var path = _table(_rows())
    assert_equal(
        _error(path, "SELECT a, s FROM t", SqlitePartition("s", 2)),
        String("DATABASE_PARTITION_UNSUPPORTED: read sqlite:")
        + path
        + " column=s: partition_on needs a column whose declared type reads"
        " as BIGINT, and its declared type is 'TEXT'",
    )
    # An expression has no declared type.
    assert_equal(
        _error(path, "SELECT a + 1 AS b FROM t", SqlitePartition("b", 2)),
        String("DATABASE_PARTITION_UNSUPPORTED: read sqlite:")
        + path
        + " column=b: partition_on needs a column whose declared type reads"
        " as BIGINT, and its declared type is ''",
    )


def test_a_query_that_cannot_be_a_subquery_is_refused() raises:
    var path = _table(_rows())
    var why = (
        " column=a: partition_on reads the query as SELECT * FROM (<query>) AS"
        " p, and SQLite cannot prepare it so: write the query as one SELECT"
        " with no ';' at its end"
    )
    assert_equal(
        _error(path, "SELECT a FROM t;", SqlitePartition("a", 2)),
        String("DATABASE_PARTITION_UNSUPPORTED: read sqlite:") + path + why,
    )


def test_a_partition_of_a_table_read_is_refused() raises:
    var path = _table(_rows())
    var msg = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            table=String("t"),
            partition=Optional(SqlitePartition("a", 2)),
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        msg = String(e)
    assert_equal(msg, "SqliteTableReader: partition= applies to query= only")


def test_a_partition_that_names_no_parts_is_refused() raises:
    assert_equal(
        _partition_error("", 2, None, None),
        "SqlitePartition: column must name a column",
    )
    assert_equal(
        _partition_error("a", 0, None, None),
        "SqlitePartition: num must be at least 1, got 0",
    )
    assert_equal(
        _partition_error("a", 2, Optional(Int64(0)), None),
        "SqlitePartition: give both lo and hi, or neither",
    )
    assert_equal(
        _partition_error("a", 2, None, Optional(Int64(0))),
        "SqlitePartition: give both lo and hi, or neither",
    )
    assert_equal(
        _partition_error("a", 2, Optional(Int64(5)), Optional(Int64(4))),
        "SqlitePartition: lo 5 is above hi 4",
    )
    assert_equal(
        _partition_error("a", 2, Optional(Int64(4)), Optional(Int64(4))),
        "<no error>",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# The projection, bound arguments and row limit of SqliteTableReader
# (docs/design/database_source.md, "The plan"): `columns=` reads only the
# listed columns of a table in the given order, `args=` binds each SqliteArg
# kind to its parameter, and `limit=` cuts the rows read, 0 without a step.
# Each database file is built in this run's scratch directory through
# SqliteDatabase.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteArg, SqliteDatabase, SqliteTableReader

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


def _shop(name: String) raises -> String:
    """A database with the table `t (a INTEGER, b TEXT, c REAL)` of three rows."""
    var path = _db_file(name)
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT, c REAL)"),
        String("INSERT INTO t VALUES (1, 'x', 0.5)"),
        String("INSERT INTO t VALUES (2, 'y', 1.5)"),
        String("INSERT INTO t VALUES (3, 'z', 2.5)"),
    ]
    _exec_all(path, ddl)
    return path


def _names(r: SqliteTableReader) -> List[String]:
    var s = r.schema()
    var out = List[String]()
    for i in range(s.num_columns()):
        out.append(s.field_name(i))
    return out^


def _cols(*names: String) -> Optional[List[String]]:
    var out = List[String]()
    for i in range(len(names)):
        out.append(String(names[i]))
    return Optional[List[String]](out^)


def _assert_same_schema(a: Schema, b: Schema) raises:
    assert_equal(a.num_columns(), b.num_columns())
    for i in range(a.num_columns()):
        assert_equal(a.field_name(i), b.field_name(i))
        assert_true(a.field_arrow_type(i) == b.field_arrow_type(i))


def _row_counts(mut r: SqliteTableReader) raises -> List[Int]:
    """The row count of each batch the reader yields, until it ends."""
    var out = List[Int]()
    while True:
        var b = r.next_batch()
        if not b:
            break
        out.append(b.take().num_rows())
    return out^


def _text_of(batch: RecordBatch, col: Int) raises -> String:
    """The bytes of the first row's BLOB-kind cell `col`, as text."""
    var v = batch.column_at(col).as_binary().get(0)
    return String(unsafe_from_utf8=Span(v))


def _one_row(path: String, sql: String, var args: List[SqliteArg]) raises -> RecordBatch:
    var r = SqliteTableReader(
        path, query=sql, args=args^, batch_rows=10, busy_timeout_ms=0
    )
    var b = r.next_batch()
    assert_true(Bool(b), "the query returns a row")
    return b.take()


# -----------------------------------------------------------------------------
# columns=
# -----------------------------------------------------------------------------
def test_projection_reads_only_the_given_columns_in_the_given_order() raises:
    var path = _shop("proj.db")
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols("c", "a"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var names = _names(r)
    assert_equal(len(names), 2)
    assert_equal(names[0], "c")
    assert_equal(names[1], "a")
    var s = r.schema()
    assert_true(s.field_arrow_type(0) == ArrowType.FLOAT64)
    assert_true(s.field_arrow_type(1) == ArrowType.INT64)
    var b = r.next_batch()
    var batch = b.take()
    assert_equal(batch.num_rows(), 3)
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.column_at(0).as_primitive[DType.float64]().get(2), Float64(2.5))
    assert_equal(batch.column_at(1).as_primitive[DType.int64]().get(0), Int64(1))
    assert_false(Bool(r.next_batch()))


def test_projection_does_not_read_the_columns_it_leaves_out() raises:
    """A value no projected column holds is never checked: a storage-class
    mismatch in column `a` does not fail the read of `b`."""
    var path = _db_file("leftout.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT)"),
        String("INSERT INTO t VALUES ('not an integer', 'kept')"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols("b"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    assert_equal(b.take().column_at(0).as_string().get(0), "kept")


def test_projection_quotes_a_column_name_with_a_double_quote() raises:
    var path = _db_file("quote.db")
    var ddl: List[String] = [
        String('CREATE TABLE t ("we""ird" INTEGER, b TEXT)'),
        String("INSERT INTO t VALUES (9, 'x')"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols('we"ird'),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    assert_equal(_names(r)[0], 'we"ird')
    var b = r.next_batch()
    assert_equal(b.take().column_at(0).as_primitive[DType.int64]().get(0), Int64(9))


def test_projection_may_name_a_column_twice() raises:
    var path = _shop("twice.db")
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols("a", "a"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    var batch = b.take()
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.column_at(1).as_primitive[DType.int64]().get(2), Int64(3))


def test_unknown_projection_column_is_refused_by_name() raises:
    var path = _shop("unknown.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            table=String("t"),
            columns=_cols("a", "missing"),
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + " table=t column=missing: the column is not in the table",
    )


def test_projection_column_names_match_with_case() raises:
    var path = _shop("case.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            table=String("t"),
            columns=_cols("A"),
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + " table=t column=A: the column is not in the table",
    )


def test_projection_with_a_query_is_refused() raises:
    var path = _shop("colsq.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            query=String("SELECT a FROM t"),
            columns=_cols("a"),
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(refused, "SqliteTableReader: columns= applies to table= only")


def test_an_empty_projection_is_refused() raises:
    var path = _shop("colsempty.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            table=String("t"),
            columns=Optional[List[String]](List[String]()),
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(refused, "SqliteTableReader: columns= must name at least one column")


def test_source_schema_is_every_column_whatever_the_projection() raises:
    var path = _shop("source.db")
    var projected = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols("c"),
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var schema = projected.schema()
    var source = projected.source_schema()
    assert_equal(schema.num_columns(), 1)
    assert_equal(schema.field_name(0), "c")
    assert_equal(source.num_columns(), 3)
    assert_equal(source.field_name(0), "a")
    assert_equal(source.field_name(1), "b")
    assert_equal(source.field_name(2), "c")
    assert_true(source.field_arrow_type(0) == ArrowType.INT64)
    assert_true(source.field_arrow_type(1) == ArrowType.STRING)
    assert_true(source.field_arrow_type(2) == ArrowType.FLOAT64)

    var whole = SqliteTableReader(
        path, table=String("t"), batch_rows=10, busy_timeout_ms=0
    )
    _assert_same_schema(whole.schema(), whole.source_schema())
    assert_equal(whole.source_schema().num_columns(), 3)

    var query = SqliteTableReader(
        path, query=String("SELECT b FROM t"), batch_rows=10, busy_timeout_ms=0
    )
    assert_equal(query.source_schema().num_columns(), 1)
    assert_equal(query.source_schema().field_name(0), "b")
    _assert_same_schema(query.schema(), query.source_schema())


# -----------------------------------------------------------------------------
# args=
# -----------------------------------------------------------------------------
def test_every_arg_kind_binds_as_its_own_storage_class() raises:
    var path = _shop("kinds.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(-7)))
    args.append(SqliteArg.real(Float64(2.5)))
    args.append(SqliteArg.text(String("héllo")))
    var raw: List[UInt8] = [UInt8(0), UInt8(255), UInt8(1)]
    args.append(SqliteArg.blob(raw^))
    var batch = _one_row(
        path,
        "SELECT typeof(?1), typeof(?2), typeof(?3), typeof(?4), ?1, ?2, ?3",
        args^,
    )
    assert_equal(_text_of(batch, 0), "integer")
    assert_equal(_text_of(batch, 1), "real")
    assert_equal(_text_of(batch, 2), "text")
    assert_equal(_text_of(batch, 3), "blob")
    assert_equal(_text_of(batch, 4), "-7")
    assert_equal(_text_of(batch, 5), "2.5")
    assert_equal(_text_of(batch, 6), "héllo")


def test_a_blob_arg_reads_back_byte_for_byte() raises:
    var path = _shop("blob.db")
    var args = List[SqliteArg]()
    var raw: List[UInt8] = [UInt8(0), UInt8(255), UInt8(1), UInt8(0)]
    args.append(SqliteArg.blob(raw^))
    var batch = _one_row(path, "SELECT ?1", args^)
    var v = batch.column_at(0).as_binary().get(0)
    assert_equal(len(v), 4)
    assert_equal(v[0], UInt8(0))
    assert_equal(v[1], UInt8(255))
    assert_equal(v[2], UInt8(1))
    assert_equal(v[3], UInt8(0))


def test_an_empty_text_and_an_empty_blob_are_values_not_null() raises:
    var path = _shop("empty.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.text(String("")))
    args.append(SqliteArg.blob(List[UInt8]()))
    var batch = _one_row(
        path, "SELECT typeof(?1), typeof(?2), length(?1), length(?2)", args^
    )
    assert_equal(_text_of(batch, 0), "text")
    assert_equal(_text_of(batch, 1), "blob")
    assert_equal(_text_of(batch, 2), "0")
    assert_equal(_text_of(batch, 3), "0")


def test_the_extreme_integers_bind_exactly() raises:
    var path = _shop("extreme.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(9223372036854775807)))
    args.append(SqliteArg.integer(Int64(-9223372036854775807) - 1))
    var batch = _one_row(path, "SELECT ?1, ?2", args^)
    assert_equal(_text_of(batch, 0), "9223372036854775807")
    assert_equal(_text_of(batch, 1), "-9223372036854775808")


def test_args_bind_to_parameters_in_order_and_filter_rows() raises:
    var path = _shop("filter.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(1)))
    args.append(SqliteArg.text(String("z")))
    var r = SqliteTableReader(
        path,
        query=String("SELECT a, b FROM t WHERE a > ?1 AND b = ?2"),
        args=args^,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    var batch = b.take()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(3))
    assert_equal(batch.column_at(1).as_string().get(0), "z")
    assert_false(Bool(r.next_batch()))


def test_a_real_arg_compares_against_a_real_column() raises:
    var path = _shop("real.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.real(Float64(1.5)))
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t WHERE c >= ?1"),
        args=args^,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    assert_equal(b.take().num_rows(), 2)


def test_a_blob_arg_compares_against_a_blob_column() raises:
    var path = _db_file("blobcmp.db")
    var ddl: List[String] = [
        String("CREATE TABLE k (id INTEGER, h BLOB)"),
        String("INSERT INTO k VALUES (1, x'00ff')"),
        String("INSERT INTO k VALUES (2, x'ff00')"),
    ]
    _exec_all(path, ddl)
    var args = List[SqliteArg]()
    var raw: List[UInt8] = [UInt8(255), UInt8(0)]
    args.append(SqliteArg.blob(raw^))
    var r = SqliteTableReader(
        path,
        query=String("SELECT id FROM k WHERE h = ?1"),
        args=args^,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    var batch = b.take()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(2))


def test_a_parameter_used_twice_takes_one_arg() raises:
    var path = _shop("twice_param.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(2)))
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t WHERE a = ?1 OR a + 1 = ?1"),
        args=args^,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    assert_equal(b.take().num_rows(), 2)


def _count_error(path: String, sql: String, var args: List[SqliteArg]) -> String:
    try:
        _ = SqliteTableReader(
            path, query=sql, args=args^, batch_rows=10, busy_timeout_ms=0
        )
    except e:
        return String(e)
    return String("<no error>")


def test_too_few_args_are_refused() raises:
    var path = _shop("few.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(1)))
    assert_equal(
        _count_error(path, "SELECT a FROM t WHERE a > ?1 AND b = ?2", args^),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 2 parameters and 1 values were given",
    )
    assert_equal(
        _count_error(path, "SELECT a FROM t WHERE a > ?1", List[SqliteArg]()),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 1 parameters and 0 values were given",
    )


def test_too_many_args_are_refused() raises:
    var path = _shop("many.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(1)))
    args.append(SqliteArg.integer(Int64(2)))
    args.append(SqliteArg.integer(Int64(3)))
    assert_equal(
        _count_error(path, "SELECT a FROM t WHERE a > ?1", args^),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 1 parameters and 3 values were given",
    )
    var one = List[SqliteArg]()
    one.append(SqliteArg.integer(Int64(1)))
    assert_equal(
        _count_error(path, "SELECT a FROM t", one^),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 0 parameters and 1 values were given",
    )


def test_the_parameter_count_is_the_largest_index() raises:
    """`?3` alone makes three parameters, so two values are too few."""
    var path = _shop("largest.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(1)))
    args.append(SqliteArg.integer(Int64(2)))
    assert_equal(
        _count_error(path, "SELECT ?3", args^),
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + ": the query has 3 parameters and 2 values were given",
    )


def test_an_arg_with_a_table_is_refused() raises:
    var path = _shop("tablearg.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(1)))
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path,
            table=String("t"),
            args=args^,
            batch_rows=10,
            busy_timeout_ms=0,
        )
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_SERVER_ERROR: read sqlite:")
        + path
        + " table=t: the query has 0 parameters and 1 values were given",
    )


# -----------------------------------------------------------------------------
# limit=
# -----------------------------------------------------------------------------
def _bad_first_row(name: String) raises -> String:
    """A table whose first row holds TEXT in an INTEGER column."""
    var path = _db_file(name)
    var ddl: List[String] = [
        String("CREATE TABLE t (c INTEGER)"),
        String("INSERT INTO t VALUES ('two')"),
        String("INSERT INTO t VALUES (3)"),
    ]
    _exec_all(path, ddl)
    return path


def test_limit_zero_never_steps_the_statement() raises:
    """With no limit the first row is refused; with 0 it is never read."""
    var path = _bad_first_row("zero.db")
    var unlimited = SqliteTableReader(
        path, table=String("t"), limit=-1, batch_rows=10, busy_timeout_ms=0
    )
    var refused = String("<no error>")
    try:
        _ = unlimited.next_batch()
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + " table=t column=c: declared as 'INTEGER' (BIGINT), found a value of"
        " storage class text",
    )

    var none = SqliteTableReader(
        path, table=String("t"), limit=0, batch_rows=10, busy_timeout_ms=0
    )
    assert_equal(none.schema().num_columns(), 1)
    assert_equal(none.schema().field_name(0), "c")
    assert_true(none.schema().field_arrow_type(0) == ArrowType.INT64)
    assert_false(Bool(none.next_batch()))
    assert_false(Bool(none.next_batch()))


def test_limit_zero_of_a_query_never_steps_it() raises:
    var path = _bad_first_row("zeroq.db")
    var r = SqliteTableReader(
        path,
        query=String("SELECT c FROM t"),
        limit=0,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    assert_equal(r.schema().field_name(0), "c")
    assert_false(Bool(r.next_batch()))


def test_limit_zero_with_a_projection_learns_both_schemas() raises:
    var path = _shop("zerop.db")
    var r = SqliteTableReader(
        path,
        table=String("t"),
        columns=_cols("b"),
        limit=0,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    assert_equal(r.schema().num_columns(), 1)
    assert_equal(r.source_schema().num_columns(), 3)
    assert_false(Bool(r.next_batch()))


def test_limit_cuts_the_rows_across_batches() raises:
    var path = _shop("limit.db")
    var three = SqliteTableReader(
        path, table=String("t"), limit=3, batch_rows=2, busy_timeout_ms=0
    )
    var counts = _row_counts(three)
    assert_equal(len(counts), 2)
    assert_equal(counts[0], 2)
    assert_equal(counts[1], 1)

    # The limit falls inside the second batch of a five-row table.
    var path5 = _db_file("limit5.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER)"),
        String("INSERT INTO t VALUES (1), (2), (3), (4), (5)"),
    ]
    _exec_all(path5, ddl)
    var four = SqliteTableReader(
        path5, table=String("t"), limit=3, batch_rows=2, busy_timeout_ms=0
    )
    var rows = List[Int64]()
    while True:
        var b = four.next_batch()
        if not b:
            break
        var batch = b.take()
        for i in range(batch.num_rows()):
            rows.append(batch.column_at(0).as_primitive[DType.int64]().get(i))
    assert_equal(len(rows), 3)
    assert_equal(rows[0], Int64(1))
    assert_equal(rows[2], Int64(3))


def test_limit_equal_to_the_batch_size_ends_after_one_batch() raises:
    var path = _shop("limit_eq.db")
    var r = SqliteTableReader(
        path, table=String("t"), limit=2, batch_rows=2, busy_timeout_ms=0
    )
    var counts = _row_counts(r)
    assert_equal(len(counts), 1)
    assert_equal(counts[0], 2)
    assert_false(Bool(r.next_batch()))


def test_limit_beyond_the_rows_reads_every_row() raises:
    var path = _shop("limit_big.db")
    var r = SqliteTableReader(
        path, table=String("t"), limit=100, batch_rows=2, busy_timeout_ms=0
    )
    var counts = _row_counts(r)
    assert_equal(len(counts), 2)
    assert_equal(counts[0], 2)
    assert_equal(counts[1], 1)


def test_limit_does_not_read_the_row_after_the_last() raises:
    """The row past the limit is never stepped, so its bad value is never
    checked."""
    var path = _db_file("limit_after.db")
    var ddl: List[String] = [
        String("CREATE TABLE t (c INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
        String("INSERT INTO t VALUES ('two')"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path, table=String("t"), limit=1, batch_rows=10, busy_timeout_ms=0
    )
    var counts = _row_counts(r)
    assert_equal(len(counts), 1)
    assert_equal(counts[0], 1)


def test_limit_applies_to_a_query_with_args() raises:
    var path = _shop("limit_q.db")
    var args = List[SqliteArg]()
    args.append(SqliteArg.integer(Int64(0)))
    var r = SqliteTableReader(
        path,
        query=String("SELECT a FROM t WHERE a > ?1"),
        args=args^,
        limit=2,
        batch_rows=10,
        busy_timeout_ms=0,
    )
    var counts = _row_counts(r)
    assert_equal(len(counts), 1)
    assert_equal(counts[0], 2)


def test_a_limit_below_minus_one_is_refused() raises:
    var path = _shop("limit_neg.db")
    var refused = String("<no error>")
    try:
        _ = SqliteTableReader(
            path, table=String("t"), limit=-2, batch_rows=10, busy_timeout_ms=0
        )
    except e:
        refused = String(e)
    assert_equal(
        refused, "SqliteTableReader: limit must be -1 or at least 0, got -2"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

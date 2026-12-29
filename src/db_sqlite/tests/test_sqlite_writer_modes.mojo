# SqliteTableWriter's four write modes on a database file in this run's scratch
# directory: what each does to a missing file, a missing table and an existing
# table, the rows it returns, one prepared INSERT reused over several batches
# with NULLs bound, the rollback of a writer that is dropped before its commit,
# and a locked file. Each file is read back through SqliteTableReader's
# queries; no fixture file is committed.

from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import (
    SqliteDatabase,
    SqliteTableReader,
    SqliteTableWriter,
    TABLE_WRITE_APPEND_OR_CREATE,
    TABLE_WRITE_CREATE,
    TABLE_WRITE_DELETE_ROWS_OR_CREATE,
    TABLE_WRITE_REPLACE,
)

comptime RT = BlockingRuntime[NoopSink]


def _db_file(name: String) raises -> String:
    return mkdtemp() + "/" + name


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    sb.add_field(Field("name", ArrowType.STRING, True))
    return sb.build()


def _batch(ids: List[Int], names: List[String], null_names: List[Int]) raises -> RecordBatch:
    """Rows (id, name); the rows listed in `null_names` have a NULL name."""
    var ib = ColumnBuilder[DType.int64].with_capacity(len(ids))
    var sb = ArrowStringBuilder()
    for r in range(len(ids)):
        ib.append(Int64(ids[r]))
        var is_null = False
        for k in range(len(null_names)):
            if null_names[k] == r:
                is_null = True
        if is_null:
            sb.push_null()
        else:
            sb.push_bytes(Span(names[r].as_bytes()))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    rbb.add_column(sb^.build())
    return rbb.build(_schema())


def _rows(path: String, sql: String) raises -> List[String]:
    """The rows of `sql`, each as its columns' bytes joined by `|`, with
    `NULL` for a NULL."""
    var out = List[String]()
    var r = SqliteTableReader(path, query=sql, batch_rows=1000, busy_timeout_ms=0)
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        for row in range(batch.num_rows()):
            var line = String()
            for c in range(batch.num_columns()):
                if c > 0:
                    line += "|"
                if batch.column_at(c).is_null_at(row):
                    line += "NULL"
                else:
                    var at = batch.schema.field_arrow_type(c)
                    if at == ArrowType.INT64:
                        line += String(
                            Int(batch.column_at(c).as_primitive[DType.int64]().get(row))
                        )
                    elif at == ArrowType.STRING:
                        line += batch.column_at(c).as_string().get(row)
                    else:
                        line += String(
                            unsafe_from_utf8=Span(batch.column_at(c).as_binary().get(row))
                        )
            out.append(line^)
    return out^


def _join(rows: List[String]) -> String:
    var s = String()
    for i in range(len(rows)):
        s += rows[i] + "\n"
    return s^


def _file_bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _write(
    path: String, table: String, mode: Int, batch: RecordBatch
) raises -> Int:
    var w = SqliteTableWriter.begin(path, table, mode, batch.schema.copy(), 0)
    w.append(batch)
    return w.commit()


def _begin_error(path: String, table: String, mode: Int, schema: Schema) raises -> String:
    try:
        var w = SqliteTableWriter.begin(path, table, mode, schema, 0)
        _ = w.commit()
    except e:
        return String(e)
    return String("<no error>")


def test_create_on_a_missing_file_makes_the_file_and_the_table_and_counts_rows() raises:
    var path = _db_file("create.db")
    assert_false(exists(path))
    var n = _write(
        path,
        "t",
        TABLE_WRITE_CREATE,
        _batch([1, 2, 3], ["a", "b", "c"], [1]),
    )
    assert_equal(n, 3)
    assert_equal(
        _join(_rows(path, "SELECT id, name FROM t ORDER BY id")),
        _join([String("1|a"), String("2|NULL"), String("3|c")]),
    )
    assert_equal(
        _join(_rows(path, "SELECT name, type FROM pragma_table_info('t') ORDER BY cid")),
        _join([String("id|BIGINT"), String("name|VARCHAR")]),
    )


def test_create_on_an_existing_table_is_refused_and_the_file_is_unchanged() raises:
    var path = _db_file("exists.db")
    _exec_all(
        path,
        [String("CREATE TABLE t (id BIGINT, name VARCHAR)"), String("INSERT INTO t VALUES (9, 'old')")],
    )
    var before = _file_bytes(path)
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_TABLE_EXISTS: write sqlite:" + path + " table=t: the table already exists",
    )
    assert_true(_file_bytes(path) == before, "the file is byte for byte as it was")
    assert_equal(
        _begin_error(path, "T", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_TABLE_EXISTS: write sqlite:" + path + " table=T: the table already exists",
    )


def test_create_in_an_existing_file_adds_a_new_table_and_keeps_the_others() raises:
    var path = _db_file("other.db")
    _exec_all(path, [String("CREATE TABLE keep (x INTEGER)"), String("INSERT INTO keep VALUES (5)")])
    assert_equal(_write(path, "t", TABLE_WRITE_CREATE, _batch([1], ["a"], [])), 1)
    assert_equal(_rows(path, "SELECT x FROM keep")[0], "5")
    assert_equal(_rows(path, "SELECT id FROM t")[0], "1")


def test_replace_drops_the_old_table_and_writes_the_frame() raises:
    var path = _db_file("replace.db")
    _exec_all(
        path,
        [
            String("CREATE TABLE t (old_column TEXT, id INTEGER)"),
            String("INSERT INTO t VALUES ('x', 9)"),
        ],
    )
    var n = _write(path, "t", TABLE_WRITE_REPLACE, _batch([1, 2], ["a", "b"], []))
    assert_equal(n, 2)
    assert_equal(
        _join(_rows(path, "SELECT name FROM pragma_table_info('t') ORDER BY cid")),
        _join([String("id"), String("name")]),
    )
    assert_equal(
        _join(_rows(path, "SELECT id, name FROM t ORDER BY id")),
        _join([String("1|a"), String("2|b")]),
    )


def test_replace_creates_the_table_when_it_is_missing() raises:
    var path = _db_file("replace_new.db")
    assert_equal(_write(path, "t", TABLE_WRITE_REPLACE, _batch([1], ["a"], [])), 1)
    assert_equal(_rows(path, "SELECT id, name FROM t")[0], "1|a")


def test_append_adds_rows_to_an_existing_table_in_the_frames_column_order() raises:
    var path = _db_file("append.db")
    _exec_all(
        path,
        [
            String("CREATE TABLE t (name TEXT, extra TEXT DEFAULT 'd', id INTEGER)"),
            String("INSERT INTO t VALUES ('old', 'e', 0)"),
        ],
    )
    var n = _write(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _batch([1, 2], ["a", "b"], []))
    assert_equal(n, 2)
    assert_equal(
        _join(_rows(path, "SELECT id, name, extra FROM t ORDER BY id")),
        _join([String("0|old|e"), String("1|a|d"), String("2|b|d")]),
    )


def test_append_creates_a_missing_table_and_a_missing_file() raises:
    var path = _db_file("append_new.db")
    assert_equal(_write(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _batch([1], ["a"], [])), 1)
    assert_equal(_rows(path, "SELECT id, name FROM t")[0], "1|a")
    assert_equal(_write(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _batch([2], ["b"], [])), 1)
    assert_equal(
        _join(_rows(path, "SELECT id, name FROM t ORDER BY id")),
        _join([String("1|a"), String("2|b")]),
    )


def test_append_names_a_table_as_sqlite_does_without_case() raises:
    var path = _db_file("case.db")
    _exec_all(path, [String("CREATE TABLE Orders (id INTEGER, name TEXT)")])
    assert_equal(_write(path, "orders", TABLE_WRITE_APPEND_OR_CREATE, _batch([1], ["a"], [])), 1)
    assert_equal(_rows(path, "SELECT id, name FROM Orders")[0], "1|a")


def test_delete_rows_empties_the_table_keeps_its_definition_and_writes() raises:
    var path = _db_file("delete_rows.db")
    _exec_all(
        path,
        [
            String("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, kept TEXT DEFAULT 'k')"),
            String("INSERT INTO t (id, name) VALUES (1, 'old'), (7, 'older')"),
        ],
    )
    var n = _write(path, "t", TABLE_WRITE_DELETE_ROWS_OR_CREATE, _batch([1, 2], ["a", "b"], []))
    assert_equal(n, 2)
    assert_equal(
        _join(_rows(path, "SELECT id, name, kept FROM t ORDER BY id")),
        _join([String("1|a|k"), String("2|b|k")]),
    )
    assert_equal(
        _rows(path, "SELECT pk FROM pragma_table_info('t') WHERE name = 'id'")[0], "1"
    )


def test_delete_rows_creates_a_missing_table() raises:
    var path = _db_file("delete_rows_new.db")
    assert_equal(_write(path, "t", TABLE_WRITE_DELETE_ROWS_OR_CREATE, _batch([1], ["a"], [])), 1)
    assert_equal(_rows(path, "SELECT id, name FROM t")[0], "1|a")


def test_one_prepared_insert_takes_many_batches_and_binds_every_null() raises:
    var path = _db_file("many.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    for b in range(3):
        var ids = List[Int]()
        var names = List[String]()
        var nulls = List[Int]()
        for r in range(1000):
            ids.append(b * 1000 + r)
            names.append("n" + String(b * 1000 + r))
            if r % 10 == 0:
                nulls.append(r)
        w.append(_batch(ids, names, nulls))
        assert_equal(w.rows(), (b + 1) * 1000)
    assert_equal(w.commit(), 3000)
    assert_equal(_rows(path, "SELECT count(*), count(name) FROM t")[0], "3000|2700")
    assert_equal(_rows(path, "SELECT name FROM t WHERE id = 2001")[0], "n2001")
    assert_equal(_rows(path, "SELECT typeof(name) FROM t WHERE id = 2000")[0], "null")


def test_empty_and_long_values_round_trip_and_an_empty_string_is_not_null() raises:
    var path = _db_file("values.db")
    var long = String()
    for _ in range(5000):
        long += "ab"
    var n = _write(
        path, "t", TABLE_WRITE_CREATE, _batch([1, 2], ["", long], [])
    )
    assert_equal(n, 2)
    assert_equal(_rows(path, "SELECT typeof(name), length(name) FROM t WHERE id = 1")[0], "text|0")
    assert_equal(_rows(path, "SELECT length(name) FROM t WHERE id = 2")[0], "10000")


def test_append_range_inserts_only_the_rows_asked_for() raises:
    var path = _db_file("range.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    var batch = _batch([1, 2, 3, 4, 5], ["a", "b", "c", "d", "e"], [])
    w.append_range(batch, 1, 2)
    w.append_range(batch, 4, 1)
    w.append_range(batch, 0, 0)
    assert_equal(w.commit(), 3)
    assert_equal(
        _join(_rows(path, "SELECT id FROM t ORDER BY id")),
        _join([String("2"), String("3"), String("5")]),
    )


def test_a_range_outside_the_batch_is_refused() raises:
    var path = _db_file("range_bad.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    var batch = _batch([1, 2], ["a", "b"], [])
    var starts: List[Int] = [-1, 0, 2, 1]
    var counts: List[Int] = [1, 3, 1, -1]
    for i in range(4):
        var msg = String()
        try:
            w.append_range(batch, starts[i], counts[i])
        except e:
            msg = String(e)
        assert_equal(
            msg,
            "SqliteTableWriter: rows " + String(starts[i]) + " to "
            + String(starts[i] + counts[i]) + " are not in a batch of 2 rows",
        )


def test_a_batch_that_is_not_the_begun_schema_is_refused() raises:
    var path = _db_file("schema.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    var ib = ColumnBuilder[DType.int64].with_capacity(1)
    ib.append(Int64(1))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    var other = rbb.build(sb.build())
    var msg = String()
    try:
        w.append(other)
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "SqliteTableWriter: a batch for sqlite:" + path
        + " table=t does not hold the columns and types begin was given",
    )


def test_a_writer_dropped_before_commit_rolls_back_an_existing_table() raises:
    var path = _db_file("drop_existing.db")
    _exec_all(
        path,
        [String("CREATE TABLE t (id INTEGER, name TEXT)"), String("INSERT INTO t VALUES (9, 'old')")],
    )
    var before = _file_bytes(path)
    _begin_and_drop(path, TABLE_WRITE_DELETE_ROWS_OR_CREATE)
    assert_equal(_rows(path, "SELECT id, name FROM t")[0], "9|old")
    assert_true(_file_bytes(path) == before, "the file is byte for byte as it was")
    _begin_and_drop(path, TABLE_WRITE_REPLACE)
    assert_equal(_rows(path, "SELECT id, name FROM t")[0], "9|old")
    assert_false(exists(path + "-journal"))


def _begin_and_drop(path: String, mode: Int) raises:
    """Write a batch and drop the writer, with no commit."""
    var w = SqliteTableWriter.begin(path, "t", mode, _schema(), 0)
    w.append(_batch([1, 2], ["a", "b"], []))
    assert_equal(w.rows(), 2)


def test_a_writer_dropped_before_commit_removes_the_file_it_created() raises:
    var path = _db_file("drop_new.db")
    _begin_and_drop(path, TABLE_WRITE_CREATE)
    assert_false(exists(path))
    assert_false(exists(path + "-journal"))


def test_a_writer_dropped_before_commit_keeps_a_file_it_did_not_create() raises:
    var path = _db_file("drop_kept.db")
    _exec_all(path, [String("CREATE TABLE other (x INTEGER)")])
    _begin_and_drop(path, TABLE_WRITE_CREATE)
    assert_true(exists(path))
    assert_equal(_rows(path, "SELECT name FROM sqlite_schema")[0], "other")


def test_a_refusal_in_begin_after_the_file_was_created_removes_it() raises:
    var path = _db_file("begin_refused.db")
    # SQLite reserves the prefix `sqlite_`: the CREATE fails after the file
    # was made, and the file goes.
    var msg = _begin_error(path, "sqlite_x", TABLE_WRITE_CREATE, _schema())
    assert_equal(
        msg,
        "DATABASE_SERVER_ERROR: write sqlite:" + path + " table=sqlite_x rc=1",
    )
    assert_false(exists(path))


def test_a_closed_writer_takes_no_more_rows_and_no_second_commit() raises:
    var path = _db_file("closed.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    w.append(_batch([1], ["a"], []))
    assert_equal(w.commit(), 1)
    var want = (
        "SqliteTableWriter: the write to sqlite:" + path + " table=t"
        + " is no longer open"
    )
    var m1 = String()
    try:
        w.append(_batch([2], ["b"], []))
    except e:
        m1 = String(e)
    assert_equal(m1, want)
    var m2 = String()
    try:
        _ = w.commit()
    except e:
        m2 = String(e)
    assert_equal(m2, want)
    assert_equal(_rows(path, "SELECT count(*) FROM t")[0], "1")


def test_a_view_of_the_name_is_refused_in_every_mode() raises:
    var path = _db_file("view.db")
    _exec_all(path, [String("CREATE TABLE base (id INTEGER, name TEXT)"), String("CREATE VIEW v AS SELECT * FROM base")])
    var modes: List[Int] = [
        TABLE_WRITE_CREATE,
        TABLE_WRITE_REPLACE,
        TABLE_WRITE_APPEND_OR_CREATE,
        TABLE_WRITE_DELETE_ROWS_OR_CREATE,
    ]
    for i in range(4):
        var mode = modes[i]
        assert_equal(
            _begin_error(path, "v", mode, _schema()),
            "DATABASE_TABLE_EXISTS: write sqlite:" + path
            + " table=v: the name is a view, which is not written",
        )


def test_a_name_that_needs_quoting_is_written_as_an_identifier() raises:
    var path = _db_file("quote.db")
    var sb = SchemaBuilder()
    sb.add_field(Field('we"ird', ArrowType.INT64, True))
    var ib = ColumnBuilder[DType.int64].with_capacity(1)
    ib.append(Int64(4))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    var batch = rbb.build(sb.build())
    assert_equal(_write(path, 'my "table"', TABLE_WRITE_CREATE, batch), 1)
    assert_equal(_rows(path, 'SELECT "we""ird" FROM "my ""table"""')[0], "4")


def test_a_locked_file_is_database_busy_and_the_file_is_unchanged() raises:
    var path = _db_file("busy.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER, name TEXT)")])
    var before = _file_bytes(path)
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var holder = SqliteDatabase(path)
    holder.begin[RT](reactor)
    _ = holder.execute[RT](reactor, "INSERT INTO t VALUES (1, 'x')", List[DbValue]())
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _schema()),
        "DATABASE_BUSY: write sqlite:" + path
        + " table=t: the database stayed locked past the busy timeout of 0 ms",
    )
    holder.rollback[RT](reactor)
    assert_true(_file_bytes(path) == before, "the file is byte for byte as it was")


def test_a_mode_that_is_not_a_constant_and_an_empty_table_name_are_refused() raises:
    var path = _db_file("args.db")
    assert_equal(
        _begin_error(path, "t", 0, _schema()),
        "SqliteTableWriter: mode must be one of the TABLE_WRITE_* constants, got 0",
    )
    assert_equal(
        _begin_error(path, "t", 5, _schema()),
        "SqliteTableWriter: mode must be one of the TABLE_WRITE_* constants, got 5",
    )
    assert_equal(
        _begin_error(path, "", TABLE_WRITE_CREATE, _schema()),
        "SqliteTableWriter: the table name is empty",
    )
    assert_false(exists(path))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

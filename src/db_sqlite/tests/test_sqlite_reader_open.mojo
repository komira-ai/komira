# How SqliteTableReader opens a file and prepares its one statement, and every
# refusal on the way, each asserted by its full message: a `file:` path, a
# missing file (never created), a file that is not a database, a missing
# table, a table named in another case, a query with two statements or with
# no result set, a locked file (the busy timeout is passed in as 0, so nothing
# waits), a WAL database in a read-only directory, and the classification of
# every SQLite result code the reader names.

from std.ffi import external_call
from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase, SqliteTableReader
from db_sqlite.reader_support import _open_failure, _read_failure

comptime RT = BlockingRuntime[NoopSink]


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _table_error(path: String, table: String) raises -> String:
    try:
        var r = SqliteTableReader(
            path, table=table, batch_rows=10, busy_timeout_ms=0
        )
        _ = r.next_batch()
    except e:
        return String(e)
    return String("<no error>")


def _query_error(path: String, sql: String) raises -> String:
    try:
        var r = SqliteTableReader(path, query=sql, batch_rows=10, busy_timeout_ms=0)
        _ = r.next_batch()
    except e:
        return String(e)
    return String("<no error>")


def _row_count(path: String, table: String) raises -> Int:
    var r = SqliteTableReader(path, table=table, batch_rows=100, busy_timeout_ms=0)
    var n = 0
    while True:
        var b = r.next_batch()
        if not b:
            break
        n += b.take().num_rows()
    return n


def _chmod(path: String, mode: Int) raises:
    var p = path
    # SAFETY: `p` owns the NUL-terminated path and outlives this synchronous
    # call; chmod reads it and keeps no pointer.
    var rc = external_call["chmod", Int32](
        p.as_c_string_slice().unsafe_ptr(), Int32(mode)
    )
    if rc != 0:
        raise Error("test: chmod failed for '" + path + "'")


def _writable(path: String) -> Bool:
    var p = path
    # SAFETY: as in `_chmod`; access reads the path and keeps no pointer.
    # 2 is W_OK.
    return (
        external_call["access", Int32](p.as_c_string_slice().unsafe_ptr(), Int32(2))
        == 0
    )


def test_file_uri_path_is_refused() raises:
    var msg = _table_error("file:shop.db?mode=rwc", "t")
    assert_equal(
        msg,
        "DATABASE_LOCATION_REFUSED: open sqlite:file:shop.db?mode=rwc: a path"
        " that starts with 'file:' is a SQLite URI, which komira does not read",
    )
    assert_false(exists("file:shop.db"))
    assert_false(exists("shop.db"))


def test_missing_file_is_not_found_and_not_created() raises:
    var path = mkdtemp() + "/absent.db"
    assert_equal(
        _table_error(path, "t"),
        String("STORAGE_NOT_FOUND: open sqlite:") + path + ": the file does not exist",
    )
    assert_false(exists(path), "a read never creates the file")
    assert_equal(
        _query_error(path, "SELECT 1"),
        String("STORAGE_NOT_FOUND: open sqlite:") + path + ": the file does not exist",
    )
    assert_false(exists(path))


def test_file_of_another_format_is_not_a_database() raises:
    var path = mkdtemp() + "/notes.txt"
    with open(path, "w") as f:
        f.write(
            "These are plain notes, long enough to be read as a page header, and"
            " not a SQLite database file at all.\n"
        )
    assert_equal(
        _table_error(path, "t"),
        String("DATABASE_FILE_NOT_A_DATABASE: read sqlite:")
        + path
        + " table=t: the file is not a SQLite database",
    )


def test_zero_byte_file_is_an_empty_database() raises:
    """SQLite reads an empty file as a database with no tables."""
    var path = mkdtemp() + "/empty.db"
    with open(path, "w") as f:
        f.write("")
    assert_equal(
        _table_error(path, "t"),
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:") + path + " table=t",
    )


def test_missing_table_names_only_the_asked_table() raises:
    var path = mkdtemp() + "/shop.db"
    var ddl: List[String] = [
        String("CREATE TABLE orders (id INTEGER)"),
        String("CREATE VIEW recent AS SELECT id FROM orders"),
        String("CREATE INDEX order_ids ON orders (id)"),
    ]
    _exec_all(path, ddl)
    assert_equal(
        _table_error(path, "customers"),
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:") + path + " table=customers",
    )
    # An index is not a table.
    assert_equal(
        _table_error(path, "order_ids"),
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:") + path + " table=order_ids",
    )
    # A view reads like a table.
    assert_equal(_row_count(path, "recent"), 0)


def test_table_name_in_another_case_reads_the_one_table() raises:
    """SQLite's names ignore case, so it cannot hold two tables that differ
    only in case: the second CREATE is refused, and a name in any case reads
    the one table. No read can be ambiguous."""
    var path = mkdtemp() + "/case.db"
    var ddl: List[String] = [
        String("CREATE TABLE Orders (id INTEGER)"),
        String("INSERT INTO Orders VALUES (1)"),
    ]
    _exec_all(path, ddl)
    var second: List[String] = [String("CREATE TABLE orders (id INTEGER)")]
    var refused = String("<no error>")
    try:
        _exec_all(path, second)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "prepare failed for [CREATE TABLE orders (id INTEGER)]: table orders"
        " already exists (sqlite extended rc=1)",
    )
    assert_equal(_row_count(path, "ORDERS"), 1)
    assert_equal(_row_count(path, "orders"), 1)


def test_table_name_case_folds_ascii_only() raises:
    """As in SQLite, only A-Z fold: "Été" and "été" are two tables, and a
    name matches the one whose non-ASCII letters it spells the same. "ÉTÉ"
    spells its last letter differently from both, so it matches neither."""
    var path = mkdtemp() + "/accents.db"
    var ddl: List[String] = [
        String('CREATE TABLE "Été" (a INTEGER)'),
        String('INSERT INTO "Été" VALUES (1)'),
        String('CREATE TABLE "été" (a INTEGER)'),
        String('INSERT INTO "été" VALUES (1)'),
        String('INSERT INTO "été" VALUES (2)'),
    ]
    _exec_all(path, ddl)
    assert_equal(_row_count(path, "ÉTé"), 1)
    assert_equal(_row_count(path, "éTé"), 2)
    assert_equal(
        _table_error(path, "ÉTÉ"),
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:") + path + " table=ÉTÉ",
    )
    assert_equal(
        _table_error(path, "ete"),
        String("DATABASE_TABLE_NOT_FOUND: read sqlite:") + path + " table=ete",
    )


def test_table_name_with_quotes_is_read_as_a_name() raises:
    var path = mkdtemp() + "/quoted.db"
    var ddl: List[String] = [
        String('CREATE TABLE "we""ird name" (a INTEGER)'),
        String('INSERT INTO "we""ird name" VALUES (1)'),
        String('INSERT INTO "we""ird name" VALUES (2)'),
    ]
    _exec_all(path, ddl)
    assert_equal(_row_count(path, 'we"ird name'), 2)


def test_query_with_two_statements_is_refused() raises:
    var path = mkdtemp() + "/two.db"
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER)")]
    _exec_all(path, ddl)
    var want = (
        String("DATABASE_QUERY_NOT_ONE_RESULT: read sqlite:")
        + path
        + ": the query text holds more than one statement"
    )
    assert_equal(_query_error(path, "SELECT a FROM t; SELECT a FROM t"), want)
    assert_equal(_query_error(path, "SELECT a FROM t; DROP TABLE t"), want)
    # Text after the statement that is not a statement is refused too.
    assert_equal(_query_error(path, "SELECT a FROM t; garbage"), want)
    # A trailing semicolon, blank space and comments are not a statement.
    assert_equal(_query_error(path, "SELECT a FROM t;  -- done\n /* end */ "), "<no error>")


def test_query_without_a_result_set_is_refused() raises:
    var path = mkdtemp() + "/none.db"
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER)")]
    _exec_all(path, ddl)
    var want = (
        String("DATABASE_QUERY_NOT_ONE_RESULT: read sqlite:")
        + path
        + ": the query returns no result set"
    )
    assert_equal(_query_error(path, "DELETE FROM t"), want)
    assert_equal(_query_error(path, "-- nothing"), want)


def test_query_that_writes_is_refused_by_the_read_only_open() raises:
    var path = mkdtemp() + "/ro.db"
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
    ]
    _exec_all(path, ddl)
    assert_equal(
        _query_error(path, "INSERT INTO t VALUES (2) RETURNING a"),
        String("DATABASE_SERVER_ERROR: read sqlite:") + path + " rc=8",
    )
    assert_equal(_row_count(path, "t"), 1)


def test_query_reads_rows() raises:
    var path = mkdtemp() + "/q.db"
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT)"),
        String("INSERT INTO t VALUES (1, 'x')"),
        String("INSERT INTO t VALUES (2, 'y')"),
    ]
    _exec_all(path, ddl)
    var r = SqliteTableReader(
        path, query=String("SELECT b, a FROM t WHERE a > 1"), batch_rows=5, busy_timeout_ms=0
    )
    assert_equal(r.schema().field_name(0), "b")
    assert_true(r.schema().field_arrow_type(1) == ArrowType.INT64)
    var b = r.next_batch()
    var batch = b.take()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.column_at(0).as_string().get(0), "y")
    assert_false(Bool(r.next_batch()))


def test_locked_file_is_busy_without_waiting() raises:
    var path = mkdtemp() + "/locked.db"
    var ddl: List[String] = [
        String("CREATE TABLE t (a INTEGER)"),
        String("INSERT INTO t VALUES (1)"),
    ]
    _exec_all(path, ddl)
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var writer = SqliteDatabase(path)
    _ = writer.execute[RT](reactor, "BEGIN EXCLUSIVE", List[DbValue]())
    assert_equal(
        _table_error(path, "t"),
        String("DATABASE_BUSY: read sqlite:")
        + path
        + " table=t: the database stayed locked past the busy timeout of 0 ms",
    )
    assert_equal(
        _query_error(path, "SELECT a FROM t"),
        String("DATABASE_BUSY: read sqlite:")
        + path
        + ": the database stayed locked past the busy timeout of 0 ms",
    )
    writer.rollback[RT](reactor)
    assert_equal(_row_count(path, "t"), 1)


def test_wal_database_in_read_only_directory_is_refused() raises:
    """A WAL database whose -wal and -shm files are gone, in a directory komira
    may not write, is refused by name rather than read as immutable."""
    var dir = mkdtemp()
    var path = dir + "/wal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    w.arm_for_concurrent_use[RT](reactor, 0)
    _ = w.execute[RT](reactor, "CREATE TABLE t (a INTEGER)", List[DbValue]())
    _ = w.execute[RT](reactor, "INSERT INTO t VALUES (1)", List[DbValue]())
    _ = w^  # the last connection's close checkpoints and removes -wal and -shm
    assert_false(exists(path + "-shm"))
    assert_false(exists(path + "-wal"))
    _chmod(dir, 0o555)
    try:
        if _writable(dir):
            print(
                "[test_sqlite_reader_open] read-only directory NOT FORCEABLE:"
                " the process is privileged (mode 555 still writable);"
                " asserting the read succeeds instead"
            )
            assert_equal(_row_count(path, "t"), 1)
        else:
            assert_equal(
                _table_error(path, "t"),
                String("STORAGE_ACCESS_DENIED: read sqlite:")
                + path
                + " table=t: the WAL database's shared-memory file '"
                + path
                + "-shm' does not exist and cannot be created: its directory"
                + " is read-only",
            )
            assert_false(exists(path + "-shm"))
    finally:
        _chmod(dir, 0o755)
    # With the directory writable again the same file reads.
    assert_equal(_row_count(path, "t"), 1)


def test_every_result_code_the_reader_names() raises:
    """The classification of each SQLite result code, by full message."""
    var p = String("shop/orders.db")
    var t = Optional[String](String("orders"))
    var none = Optional[String]()
    var busy = (
        String("DATABASE_BUSY: read sqlite:shop/orders.db table=orders: the")
        + " database stayed locked past the busy timeout of 5000 ms"
    )
    assert_equal(String(_read_failure(p, t, Int32(5), 5000)), busy)  # BUSY
    assert_equal(String(_read_failure(p, t, Int32(261), 5000)), busy)  # BUSY_RECOVERY
    assert_equal(String(_read_failure(p, t, Int32(6), 5000)), busy)  # LOCKED
    assert_equal(
        String(_read_failure(p, none, Int32(26), 0)),
        "DATABASE_FILE_NOT_A_DATABASE: read sqlite:shop/orders.db: the file is"
        " not a SQLite database",
    )
    var shm = (
        String("STORAGE_ACCESS_DENIED: read sqlite:shop/orders.db: the WAL")
        + " database's shared-memory file 'shop/orders.db-shm' does not exist"
        + " and cannot be created: its directory is read-only"
    )
    assert_equal(String(_read_failure(p, none, Int32(1544), 0)), shm)  # READONLY_DIRECTORY
    assert_equal(String(_read_failure(p, none, Int32(1288), 0)), shm)  # READONLY_CANTINIT
    assert_equal(String(_read_failure(p, none, Int32(14), 0)), shm)  # CANTOPEN
    assert_equal(String(_read_failure(p, none, Int32(526), 0)), shm)  # CANTOPEN_ISDIR
    assert_equal(
        String(_read_failure(p, none, Int32(8), 0)),
        "DATABASE_SERVER_ERROR: read sqlite:shop/orders.db rc=8",
    )
    assert_equal(
        String(_read_failure(p, t, Int32(11), 0)),
        "DATABASE_SERVER_ERROR: read sqlite:shop/orders.db table=orders rc=11",
    )
    assert_equal(
        String(_open_failure(p, Int32(14))),
        "STORAGE_ACCESS_DENIED: open sqlite:shop/orders.db: the file cannot be"
        " opened for reading (rc=14)",
    )


def test_arguments_name_one_source_and_a_batch_size() raises:
    var path = mkdtemp() + "/args.db"
    var ddl: List[String] = [String("CREATE TABLE t (a INTEGER)")]
    _exec_all(path, ddl)
    var both = String("<no error>")
    try:
        _ = SqliteTableReader(
            path, table=String("t"), query=String("SELECT 1"), batch_rows=1, busy_timeout_ms=0
        )
    except e:
        both = String(e)
    assert_equal(both, "SqliteTableReader: name exactly one of table= and query=")
    var neither = String("<no error>")
    try:
        _ = SqliteTableReader(path, batch_rows=1, busy_timeout_ms=0)
    except e:
        neither = String(e)
    assert_equal(neither, "SqliteTableReader: name exactly one of table= and query=")
    var zero = String("<no error>")
    try:
        _ = SqliteTableReader(path, table=String("t"), batch_rows=0, busy_timeout_ms=0)
    except e:
        zero = String(e)
    assert_equal(zero, "SqliteTableReader: batch_rows must be at least 1, got 0")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

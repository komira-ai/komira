# Every refusal and failure of SqliteTableWriter by its whole message: a path
# that is refused, a type SQLite cannot hold (refused before the file is
# created), a frame the existing table does not fit, a STRICT table's cast
# failure, a constraint violated at row N, a file that cannot be opened for
# writing, and `_write_failure`, the pure mapping of SQLite's result codes. No
# message holds a value of a row.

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
from db_sqlite.ffi import (
    SQLITE_AUTH,
    SQLITE_BUSY,
    SQLITE_CANTOPEN,
    SQLITE_CONSTRAINT_CHECK,
    SQLITE_CONSTRAINT_DATATYPE,
    SQLITE_CONSTRAINT_FOREIGNKEY,
    SQLITE_CONSTRAINT_NOTNULL,
    SQLITE_CONSTRAINT_PRIMARYKEY,
    SQLITE_CONSTRAINT_UNIQUE,
    SQLITE_IOERR,
    SQLITE_LOCKED,
    SQLITE_NOTADB,
    SQLITE_OK,
    SQLITE_PERM,
    SQLITE_READONLY,
    SQLITE_READONLY_DIRECTORY,
)
from db_sqlite.table_writer import _removes_file
from db_sqlite.writer_support import _column_in_message, _write_failure

comptime RT = BlockingRuntime[NoopSink]


def _db_file(name: String) raises -> String:
    return mkdtemp() + "/" + name


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _schema(first: String = "id", second: String = "name") -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(first, ArrowType.INT64, True))
    sb.add_field(Field(second, ArrowType.STRING, True))
    return sb.build()


def _empty_schema() -> Schema:
    var sb = SchemaBuilder()
    return sb.build()


def _batch(
    ids: List[Int], names: List[String], null_ids: List[Int] = List[Int]()
) raises -> RecordBatch:
    var ib = ColumnBuilder[DType.int64].with_capacity(len(ids))
    var sb = ArrowStringBuilder()
    for r in range(len(ids)):
        var is_null = False
        for k in range(len(null_ids)):
            if null_ids[k] == r:
                is_null = True
        if is_null:
            ib.append_null()
        else:
            ib.append(Int64(ids[r]))
        sb.push_bytes(Span(names[r].as_bytes()))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    rbb.add_column(sb^.build())
    return rbb.build(_schema())


def _count(path: String, table: String) raises -> Int:
    var r = SqliteTableReader(
        path, query="SELECT count(*) FROM " + table, batch_rows=10, busy_timeout_ms=0
    )
    var b = r.next_batch()
    var batch = b.take()
    return Int(
        String(unsafe_from_utf8=Span(batch.column_at(0).as_binary().get(0)))
    )


def _begin_error(
    path: String, table: String, mode: Int, schema: Schema
) raises -> String:
    try:
        var w = SqliteTableWriter.begin(path, table, mode, schema, 0)
        _ = w.commit()
    except e:
        return String(e)
    return String("<no error>")


def _write_error(
    path: String, table: String, mode: Int, batch: RecordBatch
) raises -> String:
    """The message of a write of `batch` that fails in `append` or `commit`;
    the writer is dropped before this returns."""
    try:
        var w = SqliteTableWriter.begin(path, table, mode, batch.schema.copy(), 0)
        w.append(batch)
        _ = w.commit()
    except e:
        return String(e)
    return String("<no error>")


# --- the location ---------------------------------------------------------------
def test_a_path_the_writer_never_opens_is_refused_before_a_file_exists() raises:
    var dir = mkdtemp()
    assert_equal(
        _begin_error("file:" + dir + "/x.db?mode=rwc", "t", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_LOCATION_REFUSED: write sqlite:file:" + dir
        + "/x.db?mode=rwc table=t: a path that starts with 'file:' is a SQLite"
        + " URI, which komira does not write",
    )
    assert_equal(
        _begin_error("", "t", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_LOCATION_REFUSED: write sqlite: table=t: the path is empty",
    )
    assert_equal(
        _begin_error("s3://bucket/x.db", "t", TABLE_WRITE_CREATE, _schema()),
        "STORAGE_URL_REFUSED: write sqlite:s3://bucket/x.db table=t: only a"
        + " local file path is written",
    )
    var nul_bytes: List[UInt8] = [97, 0, 98]
    var with_nul = String(unsafe_from_utf8=Span(nul_bytes))
    assert_equal(
        _begin_error(with_nul, "t", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_LOCATION_REFUSED: write sqlite:" + with_nul
        + " table=t: the path holds a NUL byte",
    )
    assert_false(exists(dir + "/x.db?mode=rwc"))


def test_a_file_that_cannot_be_created_is_privilege_denied() raises:
    var path = mkdtemp() + "/missing_dir/x.db"
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_CREATE, _schema()),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:" + path
        + " table=t: the database file cannot be written (rc=14)",
    )
    assert_false(exists(path))


def test_a_file_that_is_not_a_database_is_refused_and_left_alone() raises:
    var path = _db_file("junk.db")
    with open(path, "w") as f:
        f.write(String("this is not a database, ") * 20)
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _schema()),
        "DATABASE_FILE_NOT_A_DATABASE: write sqlite:" + path
        + " table=t: the file is not a SQLite database",
    )
    assert_true(exists(path))


# --- the types ------------------------------------------------------------------
def _refused_type(at: ArrowType, zoned: Bool = False) raises -> String:
    var path = _db_file("types.db")
    var sb = SchemaBuilder()
    sb.add_field(Field("ok", ArrowType.INT64, True))
    if zoned:
        sb.add_field(Field.timestamp("c", at, "UTC", True))
    else:
        sb.add_field(Field("c", at, True))
    var msg = _begin_error(path, "t", TABLE_WRITE_CREATE, sb.build())
    assert_false(exists(path), "a refused type is found before the file is made")
    return msg


def test_a_type_sqlite_cannot_hold_is_refused_by_column_and_type_before_the_file() raises:
    var types: List[ArrowType] = [
        ArrowType.UINT64,
        ArrowType.FLOAT16,
        ArrowType.DECIMAL256,
        ArrowType.DATE64,
        ArrowType.TIME64_NS,
        ArrowType.DURATION_US,
        ArrowType.INTERVAL_MONTH_DAY_NANO,
        ArrowType.LIST,
        ArrowType.STRUCT,
        ArrowType.MAP,
        ArrowType.NULL,
        ArrowType.FIXED_SIZE_BINARY,
        ArrowType.UTF8_VIEW,
        ArrowType.UNION_DENSE,
    ]
    var names: List[String] = [
        "uint64",
        "float16",
        "decimal256",
        "date64",
        "time64[ns]",
        "duration[us]",
        "interval[month_day_nano]",
        "list",
        "struct",
        "map",
        "null",
        "fixed_size_binary",
        "utf8_view",
        "union[dense]",
    ]
    for i in range(len(types)):
        var msg = _refused_type(types[i])
        assert_true(
            msg.startswith("DATABASE_TYPE_UNSUPPORTED: write sqlite:"),
            "refused with its code: " + msg,
        )
        assert_true(
            msg.endswith(
                " table=t column=c: the type " + names[i] + " cannot be written to SQLite"
            ),
            "names the column and the type: " + msg,
        )


def test_a_zoned_timestamp_of_seconds_or_nanoseconds_is_refused() raises:
    var s = _refused_type(ArrowType.TIMESTAMP_S, True)
    assert_true(
        s.endswith(
            " table=t column=c: the type timestamp[s] with a time zone cannot be"
            " written to SQLite"
        )
    )
    var n = _refused_type(ArrowType.TIMESTAMP_NS, True)
    assert_true(
        n.endswith(
            " table=t column=c: the type timestamp[ns] with a time zone cannot be"
            " written to SQLite"
        )
    )


def test_a_frame_with_no_column_or_two_columns_of_one_name_is_a_column_mismatch() raises:
    var path = _db_file("columns.db")
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_CREATE, _empty_schema()),
        "DATABASE_COLUMN_MISMATCH: write sqlite:" + path
        + " table=t: the frame has no columns",
    )
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_CREATE, _schema("Id", "iD")),
        "DATABASE_COLUMN_MISMATCH: write sqlite:" + path
        + " table=t column=iD: the frame has two columns of this name, which"
        + " SQLite takes as one",
    )
    assert_false(exists(path))


# --- the existing table ---------------------------------------------------------
def test_a_frame_column_the_table_lacks_is_a_column_mismatch_and_the_file_is_unchanged() raises:
    var path = _db_file("lacks.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER)")])
    var modes: List[Int] = [
        TABLE_WRITE_APPEND_OR_CREATE,
        TABLE_WRITE_DELETE_ROWS_OR_CREATE,
    ]
    for i in range(2):
        assert_equal(
            _begin_error(path, "t", modes[i], _schema()),
            "DATABASE_COLUMN_MISMATCH: write sqlite:" + path
            + " table=t column=name: the table has no such column",
        )
    assert_equal(_count(path, "t"), 0)


def test_a_not_null_column_without_a_default_that_the_frame_omits_is_a_column_mismatch() raises:
    var path = _db_file("omitted.db")
    _exec_all(
        path,
        [
            String(
                "CREATE TABLE t (id INTEGER, name TEXT, need TEXT NOT NULL, ok TEXT"
                " NOT NULL DEFAULT 'd', free TEXT)"
            )
        ],
    )
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _schema()),
        "DATABASE_COLUMN_MISMATCH: write sqlite:" + path
        + " table=t column=need: the column is NOT NULL without a default and"
        + " the frame does not give it",
    )


# --- failures of a row ----------------------------------------------------------
def test_a_strict_table_that_cannot_cast_a_value_is_cast_failed_at_that_row() raises:
    var path = _db_file("strict.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER, name INTEGER) STRICT")])
    assert_equal(
        _write_error(
            path, "t", TABLE_WRITE_APPEND_OR_CREATE, _batch([1, 2], ["7", "SECRET-VALUE"])
        ),
        "DATABASE_CAST_FAILED: write sqlite:" + path
        + " table=t column=name: row 2 holds a value that does not cast to the"
        + " column's type",
    )
    assert_equal(_count(path, "t"), 0)


def test_not_null_unique_primary_key_and_check_name_the_kind_and_the_row() raises:
    var path = _db_file("constraints.db")
    _exec_all(
        path,
        [
            String("CREATE TABLE nn (id INTEGER NOT NULL, name TEXT)"),
            String("CREATE TABLE uq (id INTEGER UNIQUE, name TEXT)"),
            String("CREATE TABLE pk (id INTEGER PRIMARY KEY, name TEXT)"),
            String("CREATE TABLE ck (id INTEGER CHECK (id < 3), name TEXT)"),
            String("INSERT INTO uq VALUES (2, 'old')"),
            String("INSERT INTO pk VALUES (2, 'old')"),
        ],
    )
    assert_equal(
        _write_error(
            path, "nn", TABLE_WRITE_APPEND_OR_CREATE,
            _batch([1, 2, 3], ["a", "b", "c"], [2]),
        ),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=nn: row 3 violates a NOT NULL constraint",
    )
    assert_equal(
        _write_error(
            path, "uq", TABLE_WRITE_APPEND_OR_CREATE, _batch([1, 2], ["a", "b"])
        ),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=uq: row 2 violates a UNIQUE constraint",
    )
    assert_equal(
        _write_error(
            path, "pk", TABLE_WRITE_APPEND_OR_CREATE, _batch([1, 2], ["a", "b"])
        ),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=pk: row 2 violates a PRIMARY KEY constraint",
    )
    assert_equal(
        _write_error(
            path, "ck", TABLE_WRITE_APPEND_OR_CREATE, _batch([1, 2, 3], ["a", "b", "c"])
        ),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=ck: row 3 violates a CHECK constraint",
    )
    assert_equal(_count(path, "nn"), 0)
    assert_equal(_count(path, "uq"), 1)
    assert_equal(_count(path, "pk"), 1)
    assert_equal(_count(path, "ck"), 0)


def test_a_violation_in_a_later_batch_counts_rows_across_batches() raises:
    var path = _db_file("later.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER NOT NULL, name TEXT)")])
    var msg = String()
    try:
        var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_APPEND_OR_CREATE, _schema(), 0)
        w.append(_batch([1, 2, 3], ["a", "b", "c"]))
        w.append(_batch([4, 5], ["d", "e"], [1]))
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=t: row 5 violates a NOT NULL constraint",
    )
    assert_equal(_count(path, "t"), 0)


def test_a_failed_row_rolls_back_the_rows_before_it_and_the_writer_takes_no_more() raises:
    var path = _db_file("rollback.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER NOT NULL, name TEXT)")])
    var failed = String()
    var closed = String()
    try:
        var w = SqliteTableWriter.begin(
            path, "t", TABLE_WRITE_APPEND_OR_CREATE, _schema(), 0
        )
        try:
            w.append(_batch([1, 2, 3], ["a", "b", "c"], [2]))
        except e:
            failed = String(e)
        w.append(_batch([4], ["d"]))
    except e:
        closed = String(e)
    assert_equal(
        failed,
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=t: row 3 violates a NOT NULL constraint",
    )
    assert_equal(
        closed,
        "SqliteTableWriter: the write to sqlite:" + path
        + " table=t is no longer open",
    )
    assert_equal(_count(path, "t"), 0)


def test_the_message_of_a_failed_row_holds_no_value_of_the_row() raises:
    var path = _db_file("novalue.db")
    _exec_all(path, [String("CREATE TABLE t (id INTEGER UNIQUE, name TEXT)")])
    var batch = _batch([7, 7], ["MARKER-ONE", "MARKER-TWO"])
    var msg = _write_error(path, "t", TABLE_WRITE_APPEND_OR_CREATE, batch)
    assert_equal(
        msg,
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:" + path
        + " table=t: row 2 violates a UNIQUE constraint",
    )
    assert_false(msg.find("MARKER").or_else(-1) >= 0)


# --- the pure mapping -----------------------------------------------------------
def _failure(rc: Int32, row: Int = 0, committing: Bool = False) -> String:
    return String(
        _write_failure(
            "/d/x.db", "t", rc, row, Optional[String](), committing, 250
        )
    )


def test_every_constraint_kind_is_named_and_an_unknown_one_is_just_a_constraint() raises:
    var rows = "write sqlite:/d/x.db table=t: row 4 violates a "
    assert_equal(
        _failure(SQLITE_CONSTRAINT_NOTNULL, 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "NOT NULL constraint",
    )
    assert_equal(
        _failure(SQLITE_CONSTRAINT_UNIQUE, 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "UNIQUE constraint",
    )
    assert_equal(
        _failure(SQLITE_CONSTRAINT_PRIMARYKEY, 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "PRIMARY KEY constraint",
    )
    assert_equal(
        _failure(SQLITE_CONSTRAINT_CHECK, 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "CHECK constraint",
    )
    assert_equal(
        _failure(SQLITE_CONSTRAINT_FOREIGNKEY, 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "FOREIGN KEY constraint",
    )
    assert_equal(
        _failure(Int32(19), 4),
        "DATABASE_CONSTRAINT_VIOLATED: " + rows + "constraint",
    )


def test_a_datatype_refusal_is_cast_failed_with_or_without_a_known_column() raises:
    assert_equal(
        String(
            _write_failure(
                "/d/x.db", "t", SQLITE_CONSTRAINT_DATATYPE, 9,
                Optional[String]("c"), False, 250,
            )
        ),
        "DATABASE_CAST_FAILED: write sqlite:/d/x.db table=t column=c: row 9"
        " holds a value that does not cast to the column's type",
    )
    assert_equal(
        _failure(SQLITE_CONSTRAINT_DATATYPE, 9),
        "DATABASE_CAST_FAILED: write sqlite:/d/x.db table=t: row 9 holds a"
        " value that does not cast to the column's type",
    )


def test_readonly_perm_auth_and_cantopen_are_privilege_denied() raises:
    assert_equal(
        _failure(SQLITE_READONLY),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:/d/x.db table=t: the database"
        " file cannot be written (rc=8)",
    )
    assert_equal(
        _failure(SQLITE_READONLY_DIRECTORY),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:/d/x.db table=t: the database"
        " file cannot be written (rc=1544)",
    )
    assert_equal(
        _failure(SQLITE_PERM),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:/d/x.db table=t: the database"
        " file cannot be written (rc=3)",
    )
    assert_equal(
        _failure(SQLITE_AUTH),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:/d/x.db table=t: the database"
        " file cannot be written (rc=23)",
    )
    assert_equal(
        _failure(SQLITE_CANTOPEN),
        "DATABASE_PRIVILEGE_DENIED: write sqlite:/d/x.db table=t: the database"
        " file cannot be written (rc=14)",
    )


def test_an_io_error_while_committing_is_commit_unknown_and_otherwise_a_server_error() raises:
    assert_equal(
        _failure(SQLITE_IOERR, 0, True),
        "DATABASE_COMMIT_UNKNOWN: write sqlite:/d/x.db table=t: the commit"
        " failed with an I/O error (rc=10), so the rows may or may not be in"
        " the file",
    )
    assert_equal(
        _failure(Int32(10 | (2 << 8)), 0, True),
        "DATABASE_COMMIT_UNKNOWN: write sqlite:/d/x.db table=t: the commit"
        " failed with an I/O error (rc=522), so the rows may or may not be in"
        " the file",
    )
    assert_equal(
        _failure(SQLITE_IOERR, 3, False),
        "DATABASE_SERVER_ERROR: write sqlite:/d/x.db table=t rc=10",
    )


def test_a_nul_byte_in_the_table_or_a_column_name_is_refused_before_a_file_exists() raises:
    var dir = mkdtemp()
    var path = dir + "/nul.db"
    var nul_bytes: List[UInt8] = [97, 0, 98]
    var with_nul = String(unsafe_from_utf8=Span(nul_bytes))
    assert_equal(
        _begin_error(path, with_nul, TABLE_WRITE_CREATE, _schema()),
        "SqliteTableWriter: the table name holds a NUL byte",
    )
    assert_false(exists(path))
    assert_equal(
        _begin_error(path, "t", TABLE_WRITE_CREATE, _schema("id", with_nul)),
        "DATABASE_COLUMN_MISMATCH: write sqlite:" + path
        + " table=t: column 2 of the frame has a NUL byte in its name",
    )
    assert_false(exists(path))


def test_a_dropped_writer_keeps_the_file_it_created_only_after_an_io_error_commit() raises:
    # A COMMIT that fails with an I/O error cannot be provoked without a
    # faulty disk, so the decision `__deinit__` takes is held here. The last
    # argument is the code the COMMIT answered, SQLITE_OK when none was tried.
    assert_true(_removes_file(True, False, SQLITE_OK))
    assert_true(_removes_file(True, False, SQLITE_BUSY))
    assert_true(_removes_file(True, False, Int32(5 | (2 << 8))))
    assert_true(_removes_file(True, False, SQLITE_LOCKED))
    assert_true(_removes_file(True, False, SQLITE_READONLY))
    assert_true(_removes_file(True, False, Int32(13)))
    assert_false(_removes_file(True, False, SQLITE_IOERR))
    assert_false(_removes_file(True, False, Int32(10 | (2 << 8))))
    assert_false(_removes_file(True, True, SQLITE_OK))
    assert_false(_removes_file(False, False, SQLITE_OK))
    assert_false(_removes_file(False, False, SQLITE_BUSY))


def test_a_commit_refused_as_busy_rolls_back_and_removes_the_file_it_created() raises:
    var path = _db_file("busy_commit.db")
    var w = SqliteTableWriter.begin(path, "t", TABLE_WRITE_CREATE, _schema(), 0)
    w.append(_batch([1, 2], ["a", "b"]))
    # A second connection reads the file inside a transaction of its own and
    # so holds a shared lock until it ends: the writer's COMMIT cannot take
    # the file, and its busy timeout of 0 refuses it at once.
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var reader = SqliteDatabase(path)
    _ = reader.execute[RT](reactor, "BEGIN", List[DbValue]())
    _ = reader.query[RT](
        reactor, "SELECT count(*) FROM sqlite_master", List[DbValue]()
    )
    var message = String("<no error>")
    try:
        _ = w.commit()
    except e:
        message = String(e)
    assert_equal(
        message,
        "DATABASE_BUSY: write sqlite:" + path + " table=t: the database"
        + " stayed locked past the busy timeout of 0 ms",
    )
    _ = w^
    assert_false(exists(path), "a COMMIT refused as busy left its file")
    assert_false(exists(path + "-journal"), "a busy COMMIT left its journal")
    _ = reader.execute[RT](reactor, "ROLLBACK", List[DbValue]())


def test_a_constraint_refusing_the_delete_of_the_rows_says_so_not_a_row() raises:
    assert_equal(
        _failure(SQLITE_CONSTRAINT_FOREIGNKEY, 0),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:/d/x.db table=t: deleting"
        " the table's rows violates a FOREIGN KEY constraint",
    )
    assert_equal(
        _failure(Int32(19), 0),
        "DATABASE_CONSTRAINT_VIOLATED: write sqlite:/d/x.db table=t: deleting"
        " the table's rows violates a constraint",
    )


def test_busy_locked_and_not_a_database_are_the_read_sides_codes() raises:
    var busy = (
        "DATABASE_BUSY: write sqlite:/d/x.db table=t: the database stayed locked"
        " past the busy timeout of 250 ms"
    )
    assert_equal(_failure(SQLITE_BUSY), busy)
    assert_equal(_failure(SQLITE_LOCKED), busy)
    assert_equal(_failure(Int32(5 | (2 << 8))), busy)
    assert_equal(
        _failure(SQLITE_NOTADB),
        "DATABASE_FILE_NOT_A_DATABASE: write sqlite:/d/x.db table=t: the file"
        " is not a SQLite database",
    )


def test_any_other_code_is_a_server_error_with_its_result_code() raises:
    assert_equal(
        _failure(Int32(1)),
        "DATABASE_SERVER_ERROR: write sqlite:/d/x.db table=t rc=1",
    )
    assert_equal(
        _failure(Int32(13)),
        "DATABASE_SERVER_ERROR: write sqlite:/d/x.db table=t rc=13",
    )


def test_the_column_of_a_strict_refusal_is_the_longest_name_the_text_ends_with() raises:
    var names: List[String] = ["a", "b.c", "c", "id"]
    assert_equal(
        _column_in_message("cannot store TEXT value in INTEGER column t.b.c", names).value(),
        "b.c",
    )
    assert_equal(
        _column_in_message("cannot store TEXT value in INTEGER column t.c", names).value(),
        "c",
    )
    assert_false(Bool(_column_in_message("cannot store TEXT value in INTEGER column t.zzz", names)))
    assert_false(Bool(_column_in_message("c", names)))
    assert_false(Bool(_column_in_message("NOT NULL constraint failed", names)))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

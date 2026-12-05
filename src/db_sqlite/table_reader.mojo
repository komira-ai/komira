# =============================================================================
# db_sqlite/table_reader.mojo — SqliteTableReader: a SQLite table or query
# result, read read-only, into Arrow record batches.
# =============================================================================
#
# The read path of docs/design/database_source.md ("SQLite: through the
# library, not the file"): open the file with SQLITE_OPEN_READONLY (never
# CREATE, never URI), prepare one SELECT, step a batch of rows into Arrow
# column builders, finalize. The statement and connection handles are private
# fields of private structs here; the public surface takes and returns Strings,
# Ints, a Schema and RecordBatches, never a pointer (rule M1). The FFI is in
# ffi.mojo, the module that owns libsqlite3 (rule M9).
#
# TYPES. A column's type is fixed when the statement is prepared, from its
# declared type (`sqlite3_column_decltype`), by the first row of this table
# whose words the upper-cased declared type contains:
#
#   INT                          -> BIGINT    (Arrow int64)
#   CHAR, CLOB or TEXT           -> VARCHAR   (Arrow utf8)
#   BLOB, or no declared type    -> BLOB      (Arrow binary)
#   REAL, FLOA, DOUB, DEC or NUM -> DOUBLE    (Arrow float64)
#   DATE (and not TIME)          -> DATE      (Arrow date32)
#   TIME                         -> TIMESTAMP (Arrow timestamp[us], no zone)
#   anything else                -> VARCHAR
#
# An expression column of a query has no declared type, so it reads as BLOB.
# Each value's storage class is checked against its column's type: BIGINT
# takes INTEGER; DOUBLE takes REAL or INTEGER; VARCHAR, DATE and TIMESTAMP
# take TEXT; BLOB takes every class, read as SQLite's bytes of the value. Any
# other class is DATABASE_VALUE_TYPE_MISMATCH, naming the column, its declared
# type and the class found, never the value. A TEXT value that is not UTF-8, a
# DATE that is not YYYY-MM-DD, and a TIMESTAMP that is not
# YYYY-MM-DD[ HH:MM[:SS[.ffffff]]] (a `T` may stand for the space) are
# DATABASE_VALUE_UNREPRESENTABLE.
#
# SNAPSHOT. The reader runs one statement, and SQLite holds that statement's
# read transaction from its first step until it is finalized, so the batches
# of one reader are the table at one moment. The statement is finalized when
# it reaches its end, or when the reader is destroyed.
#
# MESSAGES. `<CODE>: <operation> sqlite:<path> [table=<t>] [column=<c>]`, then
# a reason. A message carries SQLite's result code, never SQLite's error text
# and never a value of a row.
# =============================================================================

from std.memory import UnsafePointer
from std.os.path import exists

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion
from datetime import days_from_date

from db_sqlite.ffi import (
    SqliteHandle,
    sqlite_null_handle,
    _ffi_null_byte,
    _FfiByte,
    _FFI_ORIGIN,
    SQLITE_OK,
    SQLITE_ROW,
    SQLITE_DONE,
    SQLITE_BUSY,
    SQLITE_LOCKED,
    SQLITE_CANTOPEN,
    SQLITE_NOTADB,
    SQLITE_READONLY_CANTINIT,
    SQLITE_READONLY_DIRECTORY,
    SQLITE_OPEN_READONLY,
    SQLITE_INTEGER,
    SQLITE_FLOAT,
    SQLITE_TEXT,
    SQLITE_NULL_TYPE,
    sqlite3_open_v2,
    sqlite3_close_v2,
    sqlite3_extended_errcode,
    sqlite3_busy_timeout,
    sqlite3_prepare_v2,
    sqlite3_step,
    sqlite3_finalize,
    sqlite3_column_count,
    sqlite3_column_type,
    sqlite3_column_int64,
    sqlite3_column_double,
    sqlite3_column_bytes,
    sqlite3_column_text,
    sqlite3_column_blob,
    sqlite3_column_name,
    sqlite3_column_decltype,
)


# The komira type a declared type selects (the table in the header).
comptime _BIGINT = 0
comptime _VARCHAR = 1
comptime _BLOB = 2
comptime _DOUBLE = 3
comptime _DATE = 4
comptime _TIMESTAMP = 5

comptime _MICROS_PER_DAY: Int64 = 86_400_000_000


# =============================================================================
# SqliteTableReader
# =============================================================================
struct SqliteTableReader(Movable):
    """Reads one SQLite table, or one query's result, into Arrow record
    batches, through a read-only connection that never creates the file.

    Name exactly one source: `table=` (read every column of that table or
    view, its name matched as SQLite matches names, without case) or `query=`
    (one SELECT statement, in SQLite's own SQL). `batch_rows` is the most rows
    one batch holds. `busy_timeout_ms` is how long a locked file is waited on
    before the read fails with DATABASE_BUSY.

    `schema()` is known as soon as the reader is constructed, before any row
    is read. `next_batch()` returns the next batch, or None once every row has
    been read; an empty result yields no batch at all.
    """

    # The statement is declared, and so destroyed, before its connection.
    var _stmt: _Statement
    var _conn: _Connection
    var _path: String
    var _table: Optional[String]
    var _names: List[String]
    var _decls: List[String]
    var _kinds: List[Int]
    var _schema: Schema
    var _batch_rows: Int
    var _busy_timeout_ms: Int

    def __init__(
        out self,
        path: String,
        *,
        table: Optional[String] = None,
        query: Optional[String] = None,
        batch_rows: Int,
        busy_timeout_ms: Int,
    ) raises:
        """Open `path` read-only and prepare the read of `table` or `query`.

        Raises:
            DATABASE_LOCATION_REFUSED: `path` starts with `file:`.
            STORAGE_NOT_FOUND: no file is at `path` (none is created).
            STORAGE_ACCESS_DENIED: the file cannot be opened for reading, or
                it is a WAL database whose -shm file is missing in a read-only
                directory.
            DATABASE_FILE_NOT_A_DATABASE, DATABASE_BUSY,
            DATABASE_TABLE_NOT_FOUND, DATABASE_QUERY_NOT_ONE_RESULT,
            DATABASE_SERVER_ERROR: see the module header.
        """
        if Bool(table) == Bool(query):
            raise Error("SqliteTableReader: name exactly one of table= and query=")
        if batch_rows < 1:
            raise Error(
                String("SqliteTableReader: batch_rows must be at least 1, got ")
                + String(batch_rows)
            )
        if path.startswith("file:"):
            raise Error(
                String("DATABASE_LOCATION_REFUSED: open sqlite:")
                + path
                + ": a path that starts with 'file:' is a SQLite URI, which"
                + " komira does not read"
            )
        if not exists(path):
            raise Error(
                String("STORAGE_NOT_FOUND: open sqlite:")
                + path
                + ": the file does not exist"
            )
        var conn = _Connection.open_read_only(path)
        _ = sqlite3_busy_timeout(conn.handle, Int32(busy_timeout_ms))

        var sql: String
        if table:
            var name = _resolve_table(conn, path, table, busy_timeout_ms)
            sql = String("SELECT * FROM ") + _quote_identifier(name)
        else:
            sql = query.value()
        var stmt = _prepare_one(conn, sql, path, table, busy_timeout_ms)
        var ncols = Int(sqlite3_column_count(stmt.handle))
        if stmt.finished() or ncols == 0:
            raise Error(
                String("DATABASE_QUERY_NOT_ONE_RESULT: read ")
                + _location(path, table)
                + ": the query returns no result set"
            )

        var names = List[String]()
        var decls = List[String]()
        var kinds = List[Int]()
        var sb = SchemaBuilder()
        for c in range(ncols):
            var name = _c_string(sqlite3_column_name(stmt.handle, Int32(c)))
            var decl = _c_string(sqlite3_column_decltype(stmt.handle, Int32(c)))
            var kind = _kind_of_declared_type(decl)
            sb.add_field(Field(name, _arrow_type(kind), True))
            names.append(name^)
            decls.append(decl^)
            kinds.append(kind)

        self._conn = conn^
        self._stmt = stmt^
        self._path = path
        self._table = table.copy()
        self._names = names^
        self._decls = decls^
        self._kinds = kinds^
        self._schema = sb.build()
        self._batch_rows = batch_rows
        self._busy_timeout_ms = busy_timeout_ms

    def schema(self) -> Schema:
        """The columns of the read: names as SQLite reports them, types by the
        declared-type table, every column nullable."""
        return self._schema.copy()

    def next_batch(mut self) raises -> Optional[RecordBatch]:
        """The next at most `batch_rows` rows, or None once every row has been
        read. A failing value or step ends the read: its statement is
        finalized, its lock released, and every later call returns None.

        Raises:
            DATABASE_VALUE_TYPE_MISMATCH, DATABASE_VALUE_UNREPRESENTABLE,
            DATABASE_BUSY, DATABASE_SERVER_ERROR: see the module header.
        """
        if self._stmt.finished():
            return None
        var ncols = len(self._kinds)
        var cols = List[_ColumnValues]()
        for c in range(ncols):
            cols.append(_ColumnValues(self._kinds[c]))
        var rows = 0
        while rows < self._batch_rows:
            var rc = sqlite3_step(self._stmt.handle)
            if rc == SQLITE_DONE:
                self._stmt.finalize()
                break
            if rc != SQLITE_ROW:
                var code = sqlite3_extended_errcode(self._conn.handle)
                self._stmt.finalize()
                raise _read_failure(
                    self._path, self._table, code, self._busy_timeout_ms
                )
            try:
                for c in range(ncols):
                    self._read_value(cols[c], c)
            except e:
                self._stmt.finalize()
                raise e^
            rows += 1
        if rows == 0:
            return None
        var rbb = RecordBatchBuilder()
        for c in range(ncols):
            rbb.add_column(cols[c].build())
        return Optional[RecordBatch](rbb.build(self._schema.copy()))

    def _read_value(self, mut dst: _ColumnValues, c: Int) raises:
        """Append the current row's value of column `c` to `dst`."""
        var stmt = self._stmt.handle
        var col = Int32(c)
        var cls = sqlite3_column_type(stmt, col)
        if cls == SQLITE_NULL_TYPE:
            dst.append_null()
            return
        var kind = dst.kind
        if kind == _BLOB:
            # Any storage class: SQLite's bytes of the value (an INTEGER or a
            # REAL as its text). The pointer is read before the length.
            var p = sqlite3_column_blob(stmt, col)
            dst.append_bytes(_copy_bytes(p, Int(sqlite3_column_bytes(stmt, col))))
        elif kind == _BIGINT:
            if cls != SQLITE_INTEGER:
                raise self._mismatch(c, cls)
            dst.append_int(sqlite3_column_int64(stmt, col))
        elif kind == _DOUBLE:
            if cls != SQLITE_FLOAT and cls != SQLITE_INTEGER:
                raise self._mismatch(c, cls)
            dst.append_float(sqlite3_column_double(stmt, col))
        else:
            # VARCHAR, DATE and TIMESTAMP take TEXT only.
            if cls != SQLITE_TEXT:
                raise self._mismatch(c, cls)
            var p = sqlite3_column_text(stmt, col)
            var raw = _copy_bytes(p, Int(sqlite3_column_bytes(stmt, col)))
            if kind == _VARCHAR:
                try:
                    _ = StringSlice(from_utf8=Span(raw))
                except:
                    raise self._unrepresentable(c, "a TEXT value is not valid UTF-8")
                dst.append_bytes(raw^)
            elif kind == _DATE:
                var days = _parse_date(raw) if len(raw) == 10 else Optional[Int]()
                if not days:
                    raise self._unrepresentable(
                        c, "a DATE value is not a date written YYYY-MM-DD"
                    )
                dst.append_day(Int32(days.value()))
            else:
                var micros = _parse_timestamp(raw)
                if not micros:
                    raise self._unrepresentable(
                        c,
                        "a TIMESTAMP value is not a timestamp written"
                        " YYYY-MM-DD[ HH:MM[:SS[.ffffff]]]",
                    )
                dst.append_int(micros.value())

    def _mismatch(self, c: Int, cls: Int32) -> Error:
        return Error(
            String("DATABASE_VALUE_TYPE_MISMATCH: read ")
            + _location(self._path, self._table)
            + " column="
            + self._names[c]
            + ": declared as '"
            + self._decls[c]
            + "' ("
            + _type_name(self._kinds[c])
            + "), found a value of storage class "
            + _storage_class_name(cls)
        )

    def _unrepresentable(self, c: Int, reason: String) -> Error:
        return Error(
            String("DATABASE_VALUE_UNREPRESENTABLE: read ")
            + _location(self._path, self._table)
            + " column="
            + self._names[c]
            + ": "
            + reason
        )


# =============================================================================
# The connection and the statement, each closed exactly once by its destructor
# (also when a constructor raises part-way: a local is destroyed as the error
# leaves its scope).
# =============================================================================
struct _Connection(Movable):
    # SAFETY (FFI-POD opaque handle): `handle` is a `sqlite3*`, never
    # dereferenced on the Mojo side, only passed back to libsqlite3; the
    # concrete `_FFI_ORIGIN`, as in SqliteDatabase. It is never NULL once
    # `open_read_only` returns, and `__deinit__` closes it exactly once (a
    # moved-from value is not destroyed).
    var handle: SqliteHandle

    def __init__(out self, handle: SqliteHandle):
        self.handle = handle

    @staticmethod
    def open_read_only(path: String) raises -> _Connection:
        """Open `path` with SQLITE_OPEN_READONLY alone: no CREATE, no URI."""
        var path_buf = _nul_terminated(path)
        var handle_local = sqlite_null_handle()
        # SAFETY: `path_buf` is a local NUL-terminated buffer kept alive past
        # the call by the keepalive below; `handle_local` is a stack out-slot
        # the call writes once. Both are erased to the concrete `_FFI_ORIGIN`;
        # sqlite reads the path synchronously and keeps no pointer to it.
        var rc = sqlite3_open_v2(
            path_buf.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
                _FFI_ORIGIN
            ](),
            UnsafePointer(to=handle_local).unsafe_mut_cast[False]().unsafe_origin_cast[
                _FFI_ORIGIN
            ](),
            SQLITE_OPEN_READONLY,
            _ffi_null_byte(),  # the default VFS
        )
        _ = path_buf
        # Owned from here, so the handle sqlite allocates even for a failed
        # open is closed when this value is destroyed.
        var conn = _Connection(handle_local)
        if rc != SQLITE_OK:
            raise _open_failure(path, rc)
        return conn^

    def __deinit__(deinit self):
        if Int(self.handle) != 0:
            _ = sqlite3_close_v2(self.handle)


struct _Statement(Movable):
    # SAFETY (FFI-POD opaque handle): `handle` is a `sqlite3_stmt*`, never
    # dereferenced on the Mojo side. `live` says whether it holds a statement
    # to finalize: it is set only from a handle sqlite wrote (non-NULL after a
    # successful prepare), and `finalize` and `__deinit__` finalize a live
    # handle exactly once. The handle's value is never read once `live` is
    # False, so no NULL sentinel is relied on.
    var handle: SqliteHandle
    var live: Bool

    def __init__(out self):
        """A statement slot that holds no statement yet."""
        self.handle = sqlite_null_handle()
        self.live = False

    def finished(self) -> Bool:
        return not self.live

    def finalize(mut self):
        if self.live:
            _ = sqlite3_finalize(self.handle)
            self.live = False

    def __deinit__(deinit self):
        if self.live:
            _ = sqlite3_finalize(self.handle)


def _prepare(
    conn: _Connection, sql_buf: List[UInt8], start: Int, mut stmt: _Statement
) -> Tuple[Int32, Int]:
    """Prepare the first statement of `sql_buf[start:]` (the buffer ends in a
    NUL that is not counted) into `stmt`, which must hold no statement.
    Returns the result code and the offset in `sql_buf` where the text after
    the statement starts. `stmt` stays empty when the text holds only blank
    space and comments, or when the prepare fails."""
    var stmt_local = sqlite_null_handle()
    var tail_local = _ffi_null_byte()
    var base = sql_buf.unsafe_ptr()
    # SAFETY: `sql_buf` is borrowed for the whole call, so `base + start` and
    # the `len - 1 - start` bytes after it are live; sqlite writes the tail
    # out-slot with a pointer into that same range, read back here only as an
    # address. The out-slots are stack locals written once. All are erased to
    # the concrete `_FFI_ORIGIN`; sqlite keeps no pointer into the SQL text.
    var rc = sqlite3_prepare_v2(
        conn.handle,
        (base + start).unsafe_mut_cast[False]().unsafe_origin_cast[_FFI_ORIGIN](),
        Int32(len(sql_buf) - 1 - start),
        UnsafePointer(to=stmt_local).unsafe_mut_cast[False]().unsafe_origin_cast[
            _FFI_ORIGIN
        ](),
        UnsafePointer(to=tail_local).unsafe_mut_cast[False]().unsafe_origin_cast[
            _FFI_ORIGIN
        ](),
    )
    # sqlite writes the out-slot on every call: the statement, or NULL for blank
    # text and for a failure.
    stmt.handle = stmt_local
    stmt.live = rc == SQLITE_OK and Int(stmt_local) != 0
    if rc != SQLITE_OK:
        return (rc, start)
    return (rc, Int(tail_local) - Int(base))


def _prepare_one(
    conn: _Connection,
    sql: String,
    path: String,
    table: Optional[String],
    busy_timeout_ms: Int,
) raises -> _Statement:
    """Prepare `sql`, which must hold exactly one statement: anything after the
    first statement except blank space, semicolons and comments is refused."""
    var sql_buf = _nul_terminated(sql)
    var first = _Statement()
    var at = _prepare(conn, sql_buf, 0, first)
    if at[0] != SQLITE_OK:
        raise _read_failure(
            path, table, sqlite3_extended_errcode(conn.handle), busy_timeout_ms
        )
    var rest = _Statement()
    var after = _prepare(conn, sql_buf, at[1], rest)
    if after[0] != SQLITE_OK or not rest.finished():
        raise Error(
            String("DATABASE_QUERY_NOT_ONE_RESULT: read ")
            + _location(path, table)
            + ": the query text holds more than one statement"
        )
    return first^


def _resolve_table(
    conn: _Connection,
    path: String,
    table: Optional[String],
    busy_timeout_ms: Int,
) raises -> String:
    """The name `table` has in the database. SQLite matches a table or view
    name ignoring ASCII case (and so cannot hold two that differ only in
    case); the names are compared here the same way, byte for byte."""
    var stmt = _prepare_one(
        conn,
        "SELECT name FROM sqlite_schema WHERE type IN ('table', 'view')",
        path,
        table,
        busy_timeout_ms,
    )
    var want = table.value()
    var rc = sqlite3_step(stmt.handle)
    while rc == SQLITE_ROW:
        var p = sqlite3_column_text(stmt.handle, Int32(0))
        var raw = _copy_bytes(p, Int(sqlite3_column_bytes(stmt.handle, Int32(0))))
        if _same_name(raw, want):
            return String(unsafe_from_utf8=Span(raw))
        rc = sqlite3_step(stmt.handle)
    if rc == SQLITE_DONE:
        raise Error(
            String("DATABASE_TABLE_NOT_FOUND: read ") + _location(path, table)
        )
    raise _read_failure(
        path, table, sqlite3_extended_errcode(conn.handle), busy_timeout_ms
    )


def _same_name(stored: List[UInt8], asked: String) -> Bool:
    """SQLite's name rule: equal bytes after folding ASCII A-Z to a-z."""
    var b = asked.as_bytes()
    if len(stored) != len(b):
        return False
    for i in range(len(b)):
        if _ascii_lower(stored[i]) != _ascii_lower(b[i]):
            return False
    return True


def _ascii_lower(c: UInt8) -> UInt8:
    if c >= UInt8(ord("A")) and c <= UInt8(ord("Z")):
        return c + UInt8(32)
    return c


# =============================================================================
# One column's values of one batch.
# =============================================================================
struct _ColumnValues(Copyable, Movable):
    var kind: Int
    var ints: List[Int64]  # BIGINT, TIMESTAMP
    var days: List[Int32]  # DATE
    var floats: List[Float64]  # DOUBLE
    var valid: List[Bool]  # BIGINT, TIMESTAMP, DATE, DOUBLE
    var bytes: ArrowStringBuilder  # VARCHAR, BLOB (it tracks its own nulls)

    def __init__(out self, kind: Int):
        self.kind = kind
        self.ints = List[Int64]()
        self.days = List[Int32]()
        self.floats = List[Float64]()
        self.valid = List[Bool]()
        self.bytes = ArrowStringBuilder()

    def append_null(mut self):
        if self.kind == _VARCHAR or self.kind == _BLOB:
            self.bytes.push_null()
            return
        self.valid.append(False)
        if self.kind == _DATE:
            self.days.append(Int32(0))
        elif self.kind == _DOUBLE:
            self.floats.append(Float64(0))
        else:
            self.ints.append(Int64(0))

    def append_int(mut self, v: Int64):
        self.valid.append(True)
        self.ints.append(v)

    def append_day(mut self, v: Int32):
        self.valid.append(True)
        self.days.append(v)

    def append_float(mut self, v: Float64):
        self.valid.append(True)
        self.floats.append(v)

    def append_bytes(mut self, v: List[UInt8]):
        self.bytes.push_bytes(Span(v))

    def build(self) raises -> Column[HeapRegion]:
        if self.kind == _VARCHAR:
            return self.bytes.copy().build()
        if self.kind == _BLOB:
            return self.bytes.copy().build_binary()
        if self.kind == _DATE:
            var b = ColumnBuilder[DType.int32].with_capacity(len(self.valid))
            for i in range(len(self.valid)):
                if self.valid[i]:
                    b.append(self.days[i])
                else:
                    b.append_null()
            var col = b^.materialize()
            col.arrow_type = ArrowType.DATE32
            return col^
        if self.kind == _DOUBLE:
            var b = ColumnBuilder[DType.float64].with_capacity(len(self.valid))
            for i in range(len(self.valid)):
                if self.valid[i]:
                    b.append(self.floats[i])
                else:
                    b.append_null()
            return b^.materialize()
        var b = ColumnBuilder[DType.int64].with_capacity(len(self.valid))
        for i in range(len(self.valid)):
            if self.valid[i]:
                b.append(self.ints[i])
            else:
                b.append_null()
        var col = b^.materialize()
        if self.kind == _TIMESTAMP:
            col.arrow_type = ArrowType.TIMESTAMP_US
        return col^


# =============================================================================
# Pure helpers.
# =============================================================================
def _kind_of_declared_type(decl: String) -> Int:
    """The komira type of a declared type, by the first matching row of the
    module header's table."""
    var t = decl.upper()
    if "INT" in t:
        return _BIGINT
    if "CHAR" in t or "CLOB" in t or "TEXT" in t:
        return _VARCHAR
    if "BLOB" in t or t.byte_length() == 0:
        return _BLOB
    if "REAL" in t or "FLOA" in t or "DOUB" in t or "DEC" in t or "NUM" in t:
        return _DOUBLE
    if "TIME" in t:
        return _TIMESTAMP
    if "DATE" in t:
        return _DATE
    return _VARCHAR


def _arrow_type(kind: Int) -> ArrowType:
    if kind == _BIGINT:
        return ArrowType.INT64
    if kind == _BLOB:
        return ArrowType.BINARY
    if kind == _DOUBLE:
        return ArrowType.FLOAT64
    if kind == _DATE:
        return ArrowType.DATE32
    if kind == _TIMESTAMP:
        return ArrowType.TIMESTAMP_US
    return ArrowType.STRING


def _type_name(kind: Int) -> String:
    if kind == _BIGINT:
        return "BIGINT"
    if kind == _DOUBLE:
        return "DOUBLE"
    if kind == _DATE:
        return "DATE"
    if kind == _TIMESTAMP:
        return "TIMESTAMP"
    return "VARCHAR"  # BLOB takes every storage class, so is never named


def _storage_class_name(cls: Int32) -> String:
    if cls == SQLITE_INTEGER:
        return "integer"
    if cls == SQLITE_FLOAT:
        return "real"
    if cls == SQLITE_TEXT:
        return "text"
    return "blob"  # NULL is never a mismatch


def _location(path: String, table: Optional[String]) -> String:
    var s = String("sqlite:") + path
    if table:
        s += String(" table=") + table.value()
    return s^


def _open_failure(path: String, rc: Int32) -> Error:
    """The file exists (checked before the open) and SQLite could not open it
    read-only."""
    return Error(
        String("STORAGE_ACCESS_DENIED: open sqlite:")
        + path
        + ": the file cannot be opened for reading (rc="
        + String(Int(rc))
        + ")"
    )


def _read_failure(
    path: String, table: Optional[String], rc: Int32, busy_timeout_ms: Int
) -> Error:
    """Name a failed prepare or step by its extended result code `rc`.

    After a successful read-only open, CANTOPEN, READONLY_DIRECTORY and
    READONLY_CANTINIT come from the WAL side files: a WAL database read-only
    needs its -shm (and -wal) file to exist or to be creatable, and komira
    does not fall back to reading it as immutable."""
    var primary = rc & 0xFF
    var op = String("read ") + _location(path, table)
    if primary == SQLITE_BUSY or primary == SQLITE_LOCKED:
        return Error(
            String("DATABASE_BUSY: ")
            + op
            + ": the database stayed locked past the busy timeout of "
            + String(busy_timeout_ms)
            + " ms"
        )
    if primary == SQLITE_NOTADB:
        return Error(
            String("DATABASE_FILE_NOT_A_DATABASE: ")
            + op
            + ": the file is not a SQLite database"
        )
    if (
        primary == SQLITE_CANTOPEN
        or rc == SQLITE_READONLY_DIRECTORY
        or rc == SQLITE_READONLY_CANTINIT
    ):
        return Error(
            String("STORAGE_ACCESS_DENIED: ")
            + op
            + ": the WAL database's shared-memory file '"
            + path
            + "-shm' does not exist and cannot be created: its directory is"
            + " read-only"
        )
    return Error(
        String("DATABASE_SERVER_ERROR: ") + op + " rc=" + String(Int(rc))
    )


def _quote_identifier(name: String) -> String:
    """`name` as a SQL identifier: in double quotes, each double quote
    doubled."""
    var out = List[UInt8]()
    out.append(UInt8(ord('"')))
    var b = name.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
        if b[i] == UInt8(ord('"')):
            out.append(b[i])
    out.append(UInt8(ord('"')))
    return String(unsafe_from_utf8=Span(out))


def _two_digits(b: List[UInt8], at: Int) -> Int:
    """The number written by the two ASCII digits at `at`, or -1."""
    var hi = Int(b[at]) - ord("0")
    var lo = Int(b[at + 1]) - ord("0")
    if hi < 0 or hi > 9 or lo < 0 or lo > 9:
        return -1
    return hi * 10 + lo


def _parse_date(b: List[UInt8]) -> Optional[Int]:
    """Days since 1970-01-01 of `YYYY-MM-DD` in the first ten bytes of `b`, or
    None. Bytes after the tenth are not read: a DATE value must be exactly
    ten bytes, and a TIMESTAMP value's time follows them."""
    if len(b) < 10 or b[4] != UInt8(ord("-")) or b[7] != UInt8(ord("-")):
        return None
    var y1 = _two_digits(b, 0)
    var y2 = _two_digits(b, 2)
    var m = _two_digits(b, 5)
    var d = _two_digits(b, 8)
    if y1 < 0 or y2 < 0 or m < 0 or d < 0:
        return None
    try:
        return days_from_date(y1 * 100 + y2, m, d)
    except:
        return None


def _parse_timestamp(b: List[UInt8]) -> Optional[Int64]:
    """Microseconds since 1970-01-01 00:00 of
    `YYYY-MM-DD[( |T)HH:MM[:SS[.f{1,6}]]]`, or None."""
    var n = len(b)
    var days = _parse_date(b)
    if not days:
        return None
    var micros = Int64(days.value()) * _MICROS_PER_DAY
    if n == 10:
        return micros
    if n < 16 or (b[10] != UInt8(ord(" ")) and b[10] != UInt8(ord("T"))):
        return None
    var hh = _two_digits(b, 11)
    var mm = _two_digits(b, 14)
    if b[13] != UInt8(ord(":")) or hh < 0 or hh > 23 or mm < 0 or mm > 59:
        return None
    var secs = hh * 3600 + mm * 60
    var frac = 0
    if n > 16:
        if n < 19 or b[16] != UInt8(ord(":")):
            return None
        var ss = _two_digits(b, 17)
        if ss < 0 or ss > 59:
            return None
        secs += ss
        if n > 19:
            var digits = n - 20
            if b[19] != UInt8(ord(".")) or digits < 1 or digits > 6:
                return None
            for i in range(20, n):
                var v = Int(b[i]) - ord("0")
                if v < 0 or v > 9:
                    return None
                frac = frac * 10 + v
            for _ in range(6 - digits):
                frac *= 10
    return micros + Int64(secs) * 1_000_000 + Int64(frac)


def _copy_bytes(p: _FfiByte, n: Int) -> List[UInt8]:
    """Copy `n` bytes that sqlite owns into an owned List."""
    var out = List[UInt8](capacity=n)
    # SAFETY: `p` is a sqlite-owned buffer of exactly `n` bytes, valid until
    # the next step, reset or finalize of its statement; every byte is copied
    # here and `p` is not kept. With `n` 0 nothing is read.
    for i in range(n):
        out.append(p[i])
    return out^


def _c_string(p: _FfiByte) -> String:
    """Copy a sqlite-owned NUL-terminated UTF-8 string; NULL reads as ""."""
    var out = List[UInt8]()
    if Int(p) == 0:
        return String()
    # SAFETY: `p` is a sqlite-owned NUL-terminated string valid until its
    # statement is finalized; it is read up to the NUL and not kept.
    var i = 0
    while p[i] != 0:
        out.append(p[i])
        i += 1
    return String(unsafe_from_utf8=Span(out))


def _nul_terminated(s: String) -> List[UInt8]:
    """A NUL-terminated copy of `s`'s bytes, for a C `const char*`."""
    var out = List[UInt8](capacity=s.byte_length() + 1)
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    out.append(0)
    return out^

# =============================================================================
# db_sqlite/reader_statement.mojo — the connection and the statement of a
# SqliteTableReader: a read-only open, a prepare that admits exactly one
# statement, and the binding of argument values. Internal to the package.
# =============================================================================
#
# FFI-BOUNDARY: every handle here comes from libsqlite3 and goes back to it.
# `_Connection` owns its `sqlite3*` and closes it once in its destructor;
# `_Statement` owns its `sqlite3_stmt*` and finalizes it once (`finalize` or
# the destructor). `_bind_args` binds TEXT and BLOB values as SQLITE_STATIC
# and returns the buffers it bound: the caller owns them and keeps them alive
# until the statement is finalized. No pointer leaves this module except as
# those owned handles.
# =============================================================================

from std.memory import UnsafePointer

from db_sqlite.ffi import (
    SqliteHandle,
    sqlite_null_handle,
    _ffi_null_byte,
    _FFI_ORIGIN,
    SQLITE_OK,
    SQLITE_OPEN_READONLY,
    sqlite3_open_v2,
    sqlite3_close_v2,
    sqlite3_extended_errcode,
    sqlite3_prepare_v2,
    sqlite3_finalize,
    sqlite3_bind_int64,
    sqlite3_bind_double,
    sqlite3_bind_text,
    sqlite3_bind_blob,
    sqlite3_column_count,
)
from db_sqlite.reader_support import (
    _location,
    _nul_terminated,
    _open_failure,
    _read_failure,
)
from db_sqlite.sqlite_arg import SqliteArg, _ARG_INTEGER, _ARG_REAL, _ARG_TEXT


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



def _open_statement(
    conn: _Connection,
    sql: String,
    path: String,
    table: Optional[String],
    busy_timeout_ms: Int,
) raises -> _Statement:
    """Prepare `sql` (one statement) and require that it returns a result
    set."""
    var stmt = _prepare_one(conn, sql, path, table, busy_timeout_ms)
    if stmt.finished() or Int(sqlite3_column_count(stmt.handle)) == 0:
        raise Error(
            String("DATABASE_QUERY_NOT_ONE_RESULT: read ")
            + _location(path, table)
            + ": the query returns no result set"
        )
    return stmt^


def _bind_args(
    stmt: _Statement,
    args: List[SqliteArg],
    path: String,
    table: Optional[String],
    busy_timeout_ms: Int,
) raises -> List[List[UInt8]]:
    """Bind `args[i]` to parameter `i + 1`. TEXT and BLOB are bound as
    SQLITE_STATIC, so sqlite reads the bytes at each step: the returned
    buffers are the ones bound, and the caller keeps them alive until the
    statement is finalized. Each buffer ends in one byte past its length, so
    its pointer is never NULL (a NULL pointer would bind NULL, not an empty
    value)."""
    var bufs = List[List[UInt8]]()
    for i in range(len(args)):
        ref a = args[i]
        var idx = Int32(i + 1)
        var rc = SQLITE_OK
        if a.kind == _ARG_INTEGER:
            rc = sqlite3_bind_int64(stmt.handle, idx, a.int_value)
        elif a.kind == _ARG_REAL:
            rc = sqlite3_bind_double(stmt.handle, idx, a.real_value)
        else:
            var buf: List[UInt8]
            if a.kind == _ARG_TEXT:
                buf = _nul_terminated(a.text_value)
            else:
                buf = List[UInt8](capacity=len(a.blob_value) + 1)
                for j in range(len(a.blob_value)):
                    buf.append(a.blob_value[j])
                buf.append(0)
            # SAFETY: SQLITE_STATIC (the NULL destructor): sqlite keeps the
            # pointer and reads `len(buf) - 1` bytes from it at each step.
            # `buf` is a heap List buffer that does not move when the List
            # value is moved into `bufs`, and `bufs` is moved into the reader,
            # which finalizes the statement before it frees them. Erased to the
            # concrete `_FFI_ORIGIN`.
            if a.kind == _ARG_TEXT:
                rc = sqlite3_bind_text(
                    stmt.handle,
                    idx,
                    buf.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
                        _FFI_ORIGIN
                    ](),
                    Int32(len(buf) - 1),
                    _ffi_null_byte(),  # SQLITE_STATIC (null)
                )
            else:
                rc = sqlite3_bind_blob(
                    stmt.handle,
                    idx,
                    buf.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
                        _FFI_ORIGIN
                    ](),
                    Int32(len(buf) - 1),
                    _ffi_null_byte(),  # SQLITE_STATIC (null)
                )
            bufs.append(buf^)
        if rc != SQLITE_OK:
            raise _read_failure(path, table, rc, busy_timeout_ms)
    return bufs^

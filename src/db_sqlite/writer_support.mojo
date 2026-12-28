# =============================================================================
# db_sqlite/writer_support.mojo — the private helpers of SqliteTableWriter:
# the failure mapping, the location checks, and the small statements it runs
# (connection open, one-shot execution, the table's existence and columns).
# Internal to this package: __init__.mojo does not re-export it. The message
# grammar and the order of the writer's steps are in the header of
# table_writer.mojo.
# =============================================================================

from std.memory import UnsafePointer

from db_sqlite.ffi import (
    SqliteHandle,
    sqlite_null_handle,
    _ffi_null_byte,
    _FFI_ORIGIN,
    SQLITE_OK,
    SQLITE_ROW,
    SQLITE_DONE,
    SQLITE_PERM,
    SQLITE_BUSY,
    SQLITE_LOCKED,
    SQLITE_READONLY,
    SQLITE_IOERR,
    SQLITE_CANTOPEN,
    SQLITE_AUTH,
    SQLITE_NOTADB,
    SQLITE_CONSTRAINT,
    SQLITE_CONSTRAINT_CHECK,
    SQLITE_CONSTRAINT_DATATYPE,
    SQLITE_CONSTRAINT_FOREIGNKEY,
    SQLITE_CONSTRAINT_NOTNULL,
    SQLITE_CONSTRAINT_PRIMARYKEY,
    SQLITE_CONSTRAINT_UNIQUE,
    SQLITE_NULL_TYPE,
    SQLITE_OPEN_READWRITE,
    SQLITE_OPEN_CREATE,
    sqlite3_open_v2,
    sqlite3_extended_errcode,
    sqlite3_errmsg,
    sqlite3_busy_timeout,
    sqlite3_step,
    sqlite3_column_bytes,
    sqlite3_column_int64,
    sqlite3_column_text,
    sqlite3_column_type,
)
from db_sqlite.reader_support import (
    _c_string,
    _copy_bytes,
    _location,
    _nul_terminated,
    _quote_identifier,
)
from db_sqlite.table_reader import _Connection, _Statement, _prepare


# =============================================================================
# The message of a failed write.
# =============================================================================
def _write_location(
    path: String, table: String, column: Optional[String] = None
) -> String:
    """`write sqlite:<path> table=<t>[ column=<c>]`, the operation and the
    location every message of a write starts with after its code."""
    var s = String("write ") + _location(path, Optional[String](table))
    if column:
        s += String(" column=") + column.value()
    return s^


def _constraint_kind(rc: Int32) -> String:
    """The words that name which constraint an extended constraint code is."""
    if rc == SQLITE_CONSTRAINT_NOTNULL:
        return "NOT NULL"
    if rc == SQLITE_CONSTRAINT_UNIQUE:
        return "UNIQUE"
    if rc == SQLITE_CONSTRAINT_PRIMARYKEY:
        return "PRIMARY KEY"
    if rc == SQLITE_CONSTRAINT_CHECK:
        return "CHECK"
    if rc == SQLITE_CONSTRAINT_FOREIGNKEY:
        return "FOREIGN KEY"
    return ""


def _write_failure(
    path: String,
    table: String,
    rc: Int32,
    row: Int,
    column: Optional[String],
    committing: Bool,
    busy_timeout_ms: Int,
) -> Error:
    """Name a failed statement of a write by its extended result code `rc`.

    `row` is the 1-based row of the write the statement was inserting (0 when
    no row was being inserted), `column` the column a STRICT table refused (if
    known) and `committing` says that the statement was the COMMIT. The
    message holds the code, the table and the constraint kind, never a value
    and never SQLite's error text:

        CONSTRAINT (19, not DATATYPE)  DATABASE_CONSTRAINT_VIOLATED
        DATATYPE (3091)                DATABASE_CAST_FAILED
        READONLY, PERM, AUTH, CANTOPEN DATABASE_PRIVILEGE_DENIED
        IOERR while committing         DATABASE_COMMIT_UNKNOWN
        BUSY, LOCKED                   DATABASE_BUSY
        NOTADB                         DATABASE_FILE_NOT_A_DATABASE
        anything else                  DATABASE_SERVER_ERROR ... rc=<n>
    """
    var primary = rc & 0xFF
    var op = _write_location(path, table)
    if primary == SQLITE_CONSTRAINT:
        if rc == SQLITE_CONSTRAINT_DATATYPE:
            return Error(
                String("DATABASE_CAST_FAILED: ")
                + _write_location(path, table, column)
                + ": row "
                + String(row)
                + " holds a value that does not cast to the column's type"
            )
        var kind = _constraint_kind(rc)
        if row == 0:
            return Error(
                String("DATABASE_CONSTRAINT_VIOLATED: ")
                + op
                + ": deleting the table's rows violates a "
                + (kind + " " if kind != "" else String(""))
                + "constraint"
            )
        return Error(
            String("DATABASE_CONSTRAINT_VIOLATED: ")
            + op
            + ": row "
            + String(row)
            + " violates a "
            + (kind + " " if kind != "" else String(""))
            + "constraint"
        )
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
        primary == SQLITE_READONLY
        or primary == SQLITE_PERM
        or primary == SQLITE_AUTH
        or primary == SQLITE_CANTOPEN
    ):
        return Error(
            String("DATABASE_PRIVILEGE_DENIED: ")
            + op
            + ": the database file cannot be written (rc="
            + String(Int(rc))
            + ")"
        )
    if primary == SQLITE_IOERR and committing:
        return Error(
            String("DATABASE_COMMIT_UNKNOWN: ")
            + op
            + ": the commit failed with an I/O error (rc="
            + String(Int(rc))
            + "), so the rows may or may not be in the file"
        )
    return Error(
        String("DATABASE_SERVER_ERROR: ") + op + " rc=" + String(Int(rc))
    )


def _column_in_message(message: String, names: List[String]) -> Optional[String]:
    """The longest of `names` that `message` ends with after a `.`: how
    SQLite's own text for a STRICT table's refusal ends (`... column
    <table>.<column>`). The text is only searched, never copied into a
    message."""
    var best = Optional[String]()
    var m = message.as_bytes()
    for i in range(len(names)):
        var n = names[i].as_bytes()
        if len(n) + 1 > len(m):
            continue
        var at = len(m) - len(n)
        var same = m[at - 1] == UInt8(ord("."))
        for j in range(len(n)):
            if m[at + j] != n[j]:
                same = False
        if same and (not best or len(n) > best.value().byte_length()):
            best = Optional[String](names[i])
    return best


# =============================================================================
# The location a write is refused at before anything is opened.
# =============================================================================
def _check_location(path: String, table: String) raises:
    """Refuse a path the writer never opens: empty, holding a NUL byte, a
    `file:` URI, or a URL."""
    var where = _write_location(path, table)
    if path.byte_length() == 0:
        raise Error(
            String("DATABASE_LOCATION_REFUSED: ") + where + ": the path is empty"
        )
    var b = path.as_bytes()
    for i in range(len(b)):
        if b[i] == 0:
            raise Error(
                String("DATABASE_LOCATION_REFUSED: ")
                + where
                + ": the path holds a NUL byte"
            )
    if path.startswith("file:"):
        raise Error(
            String("DATABASE_LOCATION_REFUSED: ")
            + where
            + ": a path that starts with 'file:' is a SQLite URI, which komira"
            + " does not write"
        )
    if path.find("://") >= 0:
        raise Error(
            String("STORAGE_URL_REFUSED: ")
            + where
            + ": only a local file path is written"
        )


# =============================================================================
# Connections and one-shot statements.
# =============================================================================
def _open_read_write(
    path: String, create: Bool, table: String, busy_timeout_ms: Int
) raises -> _Connection:
    """Open `path` read-write, creating the file only when `create`."""
    var path_buf = _nul_terminated(path)
    var handle_local = sqlite_null_handle()
    var flags = SQLITE_OPEN_READWRITE
    if create:
        flags = flags | SQLITE_OPEN_CREATE
    # SAFETY: both pointers are cast to `_FFI_ORIGIN`, which is the concrete
    # `ImmStaticOrigin` (ffi.mojo), never an any-origin; it is the origin every
    # parameter of the binding takes. The cast is sound because neither pointer
    # outlives this call:
    # - `path_buf` is a local NUL-terminated buffer that `_ = path_buf` below
    #   keeps alive until the call has returned. sqlite3_open_v2 reads it
    #   synchronously and keeps no pointer to it.
    # - `handle_local` is a stack slot of this frame that sqlite writes exactly
    #   once before it returns, on success and on failure alike. Nothing in
    #   Mojo reads or writes the slot during the call. The mutability cast to
    #   False only matches the binding's parameter type; the one write is
    #   sqlite's own, and Mojo next reads the slot after the call returns,
    #   through the variable itself.
    var rc = sqlite3_open_v2(
        path_buf.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
            _FFI_ORIGIN
        ](),
        UnsafePointer(to=handle_local).unsafe_mut_cast[False]().unsafe_origin_cast[
            _FFI_ORIGIN
        ](),
        flags,
        _ffi_null_byte(),  # the default VFS
    )
    _ = path_buf
    # Owned from here, so the handle sqlite allocates even for a failed open
    # is closed when this value is destroyed.
    var conn = _Connection(handle_local)
    if rc != SQLITE_OK:
        raise _write_failure(
            path,
            table,
            rc,
            0,
            Optional[String](),
            False,
            busy_timeout_ms,
        )
    _ = sqlite3_busy_timeout(conn.handle, Int32(busy_timeout_ms))
    return conn^


def _run(conn: _Connection, sql: String) -> Int32:
    """Prepare and run one statement to its end. SQLITE_OK, or the extended
    result code of the first failure."""
    var buf = _nul_terminated(sql)
    var stmt = _Statement()
    var at = _prepare(conn, buf, 0, stmt)
    if at[0] != SQLITE_OK:
        return sqlite3_extended_errcode(conn.handle)
    var rc = sqlite3_step(stmt.handle)
    while rc == SQLITE_ROW:
        rc = sqlite3_step(stmt.handle)
    var code = SQLITE_OK
    if rc != SQLITE_DONE:
        code = sqlite3_extended_errcode(conn.handle)
    stmt.finalize()
    return code


def _error_text(conn: _Connection) -> String:
    """SQLite's own text of the connection's last error: searched by
    `_column_in_message`, never put in a message."""
    return _c_string(sqlite3_errmsg(conn.handle))


struct _TableColumn(Copyable, Movable):
    """One column of an existing table, as `PRAGMA table_info` reports it."""

    var name: String
    var not_null: Bool
    var has_default: Bool

    def __init__(out self, name: String, not_null: Bool, has_default: Bool):
        self.name = name
        self.not_null = not_null
        self.has_default = has_default


struct _TableState(Movable):
    """What the database holds under a table's name: nothing, a table with
    these columns, or a view."""

    var exists: Bool
    var is_view: Bool
    var columns: List[_TableColumn]

    def __init__(out self):
        self.exists = False
        self.is_view = False
        self.columns = List[_TableColumn]()


def _same_name(a: String, b: String) -> Bool:
    """SQLite's name rule: equal bytes after folding ASCII A-Z to a-z."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    if len(x) != len(y):
        return False
    for i in range(len(x)):
        var p = x[i]
        var q = y[i]
        if p >= UInt8(ord("A")) and p <= UInt8(ord("Z")):
            p += UInt8(32)
        if q >= UInt8(ord("A")) and q <= UInt8(ord("Z")):
            q += UInt8(32)
        if p != q:
            return False
    return True


def _table_state(
    conn: _Connection, path: String, table: String, busy_timeout_ms: Int
) raises -> _TableState:
    """Whether `table` exists, whether it is a view, and its columns."""
    var state = _TableState()
    var buf = _nul_terminated(
        "SELECT name, type FROM sqlite_schema WHERE type IN ('table', 'view')"
    )
    var stmt = _Statement()
    var at = _prepare(conn, buf, 0, stmt)
    if at[0] != SQLITE_OK:
        raise _write_failure(
            path,
            table,
            sqlite3_extended_errcode(conn.handle),
            0,
            Optional[String](),
            False,
            busy_timeout_ms,
        )
    var rc = sqlite3_step(stmt.handle)
    while rc == SQLITE_ROW:
        var raw = _copy_bytes(
            sqlite3_column_text(stmt.handle, Int32(0)),
            Int(sqlite3_column_bytes(stmt.handle, Int32(0))),
        )
        var name = String(unsafe_from_utf8=Span(raw))
        if _same_name(name, table):
            state.exists = True
            var kind = _copy_bytes(
                sqlite3_column_text(stmt.handle, Int32(1)),
                Int(sqlite3_column_bytes(stmt.handle, Int32(1))),
            )
            state.is_view = len(kind) == 4 and kind[0] == UInt8(ord("v"))
        rc = sqlite3_step(stmt.handle)
    if rc != SQLITE_DONE:
        raise _write_failure(
            path,
            table,
            sqlite3_extended_errcode(conn.handle),
            0,
            Optional[String](),
            False,
            busy_timeout_ms,
        )
    stmt.finalize()
    if not state.exists or state.is_view:
        return state^

    var info = _nul_terminated(
        String("PRAGMA table_info(") + _quote_identifier(table) + ")"
    )
    var cols = _Statement()
    var cat = _prepare(conn, info, 0, cols)
    if cat[0] != SQLITE_OK:
        raise _write_failure(
            path,
            table,
            sqlite3_extended_errcode(conn.handle),
            0,
            Optional[String](),
            False,
            busy_timeout_ms,
        )
    rc = sqlite3_step(cols.handle)
    while rc == SQLITE_ROW:
        # cid, name, type, notnull, dflt_value, pk
        var raw = _copy_bytes(
            sqlite3_column_text(cols.handle, Int32(1)),
            Int(sqlite3_column_bytes(cols.handle, Int32(1))),
        )
        var name = String(unsafe_from_utf8=Span(raw))
        state.columns.append(
            _TableColumn(
                name,
                sqlite3_column_int64(cols.handle, Int32(3)) != 0,
                sqlite3_column_type(cols.handle, Int32(4)) != SQLITE_NULL_TYPE,
            )
        )
        rc = sqlite3_step(cols.handle)
    if rc != SQLITE_DONE:
        raise _write_failure(
            path,
            table,
            sqlite3_extended_errcode(conn.handle),
            0,
            Optional[String](),
            False,
            busy_timeout_ms,
        )
    cols.finalize()
    return state^

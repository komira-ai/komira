# =============================================================================
# db_sqlite/table_writer.mojo — SqliteTableWriter: Arrow record batches
# written into one SQLite table, in one transaction.
# =============================================================================
#
# The write path of docs/design/database_table_write.md ("How each engine
# writes", SQLite): `begin` opens the file, starts `BEGIN IMMEDIATE`, makes or
# empties the table as the mode says and prepares ONE
# `INSERT INTO "t" ("c1", ...) VALUES (?, ...)`; every `append` binds every
# column of every row to it (a NULL is bound as NULL), steps it and resets it;
# `commit` finalizes it and commits. The rows are in the file only after
# `commit` returns: a writer that is dropped, or that failed, rolls back, and
# removes the file if `begin` created it. The one exception is a COMMIT that
# failed with an I/O error: it may have reached the disk, so the file stays. A
# COMMIT refused with any other code did not happen (BUSY leaves the
# transaction open, and the writer rolls it back), so the file goes.
# "Created" is decided by whether the path existed when `begin` looked: a file
# another process creates in that instant is treated as created. The public
# surface takes and returns Strings, Ints, a Schema and RecordBatches, never a
# pointer (rule M1); the FFI is in ffi.mojo (rule M9).
#
# ORDER OF `begin`, so that every check that needs no rows runs before the
# file is touched:
#   1. the location, the table name and the column names are checked (a NUL
#      byte in a name is refused, SQL text being cut at it) and every
#      column's Arrow type is mapped to its SQLite declared type
#      (writer_cells.mojo); a refused path, name or type, a frame with no
#      column and two columns whose names SQLite takes as one
#      raise here, and no file exists yet;
#   2. when the file exists it is opened READ-ONLY and the table's state is
#      read: a table that exists under `TABLE_WRITE_CREATE` is
#      DATABASE_TABLE_EXISTS; under `TABLE_WRITE_APPEND_OR_CREATE` and
#      `TABLE_WRITE_DELETE_ROWS_OR_CREATE`, a frame column the table lacks, or
#      a NOT NULL column without a default that the frame does not give, is
#      DATABASE_COLUMN_MISMATCH; a name that is a view is refused whatever the
#      mode (DATABASE_TABLE_EXISTS);
#   3. the file is opened read-write (and created only if it was missing),
#      the busy timeout is set and `BEGIN IMMEDIATE` runs at once;
#   4. inside the transaction the table is decided again (a writer that
#      waited for the lock sees what the last one left): REPLACE drops it and
#      creates it; CREATE creates it; APPEND_OR_CREATE and
#      DELETE_ROWS_OR_CREATE create it when missing, and DELETE_ROWS empties
#      an existing one with `DELETE FROM`;
#   5. the INSERT is prepared.
#
# TYPES (the same as DuckDB's `sqlite` extension writes, and the conformance
# test holds it): BOOLEAN and every integer type up to UINTEGER are declared
# `BIGINT` and stored as INTEGER; FLOAT and DOUBLE as `DOUBLE` and REAL; BLOB
# as `BLOB`; VARCHAR, DECIMAL, DATE, TIME, TIMESTAMP and TIMESTAMPTZ as
# `VARCHAR` and TEXT in DuckDB's cast-to-VARCHAR spelling. A column of another
# type (UINT64, a 128-bit or wider integer, an interval or duration, a nested
# type) is DATABASE_TYPE_UNSUPPORTED, naming the column and the type.
#
# MESSAGES. `<CODE>: write sqlite:<path> table=<t>[ column=<c>]: <reason>`. A
# message carries the code, the table, the constraint's kind and the 1-based
# row number of the write, never a value of a row and never SQLite's error text
# (`_write_failure` in writer_support.mojo maps every result code).
# =============================================================================

from std.os import remove
from std.os.path import exists

from arrow.record_batch import RecordBatch
from arrow.schema import Schema

from db_sqlite.ffi import (
    SQLITE_OK,
    SQLITE_DONE,
    SQLITE_IOERR,
    SqliteHandle,
    _FFI_ORIGIN,
    _ffi_null_byte,
    sqlite_null_handle,
    sqlite3_bind_blob,
    sqlite3_bind_double,
    sqlite3_bind_int64,
    sqlite3_bind_null,
    sqlite3_bind_text,
    sqlite3_busy_timeout,
    sqlite3_extended_errcode,
    sqlite3_reset,
    sqlite3_step,
)
from db_sqlite.reader_support import (
    _location,
    _nul_terminated,
    _quote_identifier,
)
from db_sqlite.table_reader import _Connection, _Statement, _prepare
from db_sqlite.writer_cells import (
    _BIND_BLOB,
    _BIND_INTEGER,
    _BIND_REAL,
    _BIND_TEXT,
    _Cells,
    _ColumnPlan,
    _arrow_type_text,
    _encode_column,
    _plan_column,
)
from db_sqlite.writer_support import (
    _TableState,
    _column_in_message,
    _check_location,
    _error_text,
    _open_read_write,
    _run,
    _same_name,
    _table_state,
    _write_failure,
    _write_location,
)

comptime TABLE_WRITE_CREATE: Int = 1
"""Create the table; a table of that name is DATABASE_TABLE_EXISTS."""

comptime TABLE_WRITE_REPLACE: Int = 2
"""Drop the table if it exists and create it from the frame."""

comptime TABLE_WRITE_APPEND_OR_CREATE: Int = 3
"""Insert into the table, creating it when it is missing."""

comptime TABLE_WRITE_DELETE_ROWS_OR_CREATE: Int = 4
"""Delete every row of the table (keeping the table) and insert, creating it
when it is missing."""


def _bind_cell(
    stmt: _Statement, index: Int32, bind: Int, cells: _Cells, row: Int
) -> Int32:
    """Bind row `row` of `cells` to parameter `index`. TEXT and BLOB are bound
    as SQLITE_STATIC: sqlite reads the bytes at the step, so `cells` must stay
    alive until the statement has stepped."""
    if not cells.valid[row]:
        return sqlite3_bind_null(stmt.handle, index)
    if bind == _BIND_INTEGER:
        return sqlite3_bind_int64(stmt.handle, index, cells.ints[row])
    if bind == _BIND_REAL:
        return sqlite3_bind_double(stmt.handle, index, cells.reals[row])
    var start = cells.starts[row]
    var length = Int32(cells.starts[row + 1] - start - 1)
    # SAFETY: `data[start]` exists even for an empty value (each cell ends in
    # one NUL byte, so the pointer is never NULL, which would bind NULL).
    # SQLITE_STATIC (the NULL destructor): sqlite keeps the pointer and reads
    # `length` bytes from it at the step. `cells.data` is a heap List buffer
    # the caller keeps alive and unmoved until the step returns; after it the
    # statement is rebound before it is stepped again. The pointer is cast to
    # `_FFI_ORIGIN`, the concrete `ImmStaticOrigin` every parameter of the
    # binding takes, never an any-origin; sqlite only reads through it.
    var p = (
        (cells.data.unsafe_ptr() + start)
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_FFI_ORIGIN]()
    )
    if bind == _BIND_TEXT:
        return sqlite3_bind_text(
            stmt.handle, index, p, length, _ffi_null_byte()
        )
    return sqlite3_bind_blob(stmt.handle, index, p, length, _ffi_null_byte())


struct SqliteTableWriter(Movable):
    """Writes record batches into one SQLite table in one transaction.

    `begin` checks everything that needs no row, opens the transaction and
    prepares the INSERT; `append` / `append_range` insert rows; `commit`
    makes them durable and returns how many were written. A writer that has
    not committed (dropped, or failed) rolls back when it is destroyed, and
    removes the file if `begin` created it.
    """

    # The statement is declared, and so destroyed, before its connection.
    var _stmt: _Statement
    var _conn: _Connection
    var _path: String
    var _table: String
    var _plans: List[_ColumnPlan]
    var _names: List[String]
    var _created_file: Bool
    var _active: Bool
    var _committed: Bool
    var _commit_rc: Int32
    var _rows: Int
    var _busy_timeout_ms: Int

    def __init__(
        out self,
        path: String,
        table: String,
        var plans: List[_ColumnPlan],
        busy_timeout_ms: Int,
    ):
        """An unopened writer: `begin` does the rest."""
        self._stmt = _Statement()
        self._conn = _Connection(_empty_handle())
        self._path = path
        self._table = table
        self._names = List[String]()
        for i in range(len(plans)):
            self._names.append(plans[i].name)
        self._plans = plans^
        self._created_file = False
        self._active = False
        self._committed = False
        self._commit_rc = SQLITE_OK
        self._rows = 0
        self._busy_timeout_ms = busy_timeout_ms

    @staticmethod
    def begin(
        path: String,
        table: String,
        mode: Int,
        schema: Schema,
        busy_timeout_ms: Int,
    ) raises -> SqliteTableWriter:
        """Check the write, open the transaction and prepare the INSERT.

        `mode` is one of the `TABLE_WRITE_*` constants and `schema` the
        columns of the batches `append` will be given.

        Raises:
            DATABASE_LOCATION_REFUSED, STORAGE_URL_REFUSED: the path is
                empty, holds a NUL, is a `file:` URI or a URL.
            DATABASE_TYPE_UNSUPPORTED: a column's type SQLite cannot hold.
            DATABASE_COLUMN_MISMATCH: no columns, a NUL byte in a column
                name, two columns with one name, or an existing table the
                frame does not fit.
            DATABASE_TABLE_EXISTS: CREATE onto an existing table or view
                name, or any mode onto a view.
            DATABASE_PRIVILEGE_DENIED, DATABASE_BUSY,
            DATABASE_FILE_NOT_A_DATABASE, DATABASE_SERVER_ERROR: see the
                module header.
        """
        if (
            mode < TABLE_WRITE_CREATE
            or mode > TABLE_WRITE_DELETE_ROWS_OR_CREATE
        ):
            raise Error(
                String("SqliteTableWriter: mode must be one of the")
                + " TABLE_WRITE_* constants, got "
                + String(mode)
            )
        if table.byte_length() == 0:
            raise Error("SqliteTableWriter: the table name is empty")
        if _has_nul(table):
            raise Error("SqliteTableWriter: the table name holds a NUL byte")
        _check_location(path, table)
        var plans = List[_ColumnPlan]()
        if schema.num_columns() == 0:
            raise Error(
                String("DATABASE_COLUMN_MISMATCH: ")
                + _write_location(path, table)
                + ": the frame has no columns"
            )
        for c in range(schema.num_columns()):
            if _has_nul(schema.field_name(c)):
                raise Error(
                    String("DATABASE_COLUMN_MISMATCH: ")
                    + _write_location(path, table)
                    + ": column "
                    + String(c + 1)
                    + " of the frame has a NUL byte in its name"
                )
        for c in range(schema.num_columns()):
            var zoned = schema.field_tz(c) != ""
            var plan = _plan_column(
                schema.field_name(c), schema.field_arrow_type(c), zoned
            )
            if not plan:
                raise Error(
                    String("DATABASE_TYPE_UNSUPPORTED: ")
                    + _write_location(
                        path, table, Optional[String](schema.field_name(c))
                    )
                    + ": the type "
                    + _arrow_type_text(schema.field_arrow_type(c), zoned)
                    + " cannot be written to SQLite"
                )
            for p in range(len(plans)):
                if _same_name(plans[p].name, plan.value().name):
                    raise Error(
                        String("DATABASE_COLUMN_MISMATCH: ")
                        + _write_location(
                            path, table, Optional[String](plan.value().name)
                        )
                        + ": the frame has two columns of this name, which"
                        + " SQLite takes as one"
                    )
            plans.append(plan.take())

        var existed = exists(path)
        if existed:
            _check_existing(path, table, mode, plans, busy_timeout_ms)

        var w = SqliteTableWriter(path, table, plans^, busy_timeout_ms)
        w._created_file = not existed
        w._conn = _open_read_write(path, not existed, table, busy_timeout_ms)
        w._exec_or_raise("BEGIN IMMEDIATE")
        w._active = True
        w._prepare_table(mode)
        w._prepare_insert()
        return w^

    def rows(self) -> Int:
        """The rows inserted so far."""
        return self._rows

    def append(mut self, batch: RecordBatch) raises:
        """Insert every row of `batch`. See `append_range`."""
        self.append_range(batch, 0, batch.num_rows())

    def append_range(
        mut self, batch: RecordBatch, start: Int, count: Int
    ) raises:
        """Insert rows `start` to `start + count` of `batch`, which must hold
        the columns `begin` was given, in that order and of those types.

        A failing row rolls the whole write back at once, and the writer
        takes no more rows.

        Raises:
            DATABASE_CONSTRAINT_VIOLATED, DATABASE_CAST_FAILED,
            DATABASE_BUSY, DATABASE_PRIVILEGE_DENIED,
            DATABASE_SERVER_ERROR: the insert of a row failed; the message
                names the 1-based row of the write.
        """
        if not self._active:
            raise Error(
                String("SqliteTableWriter: the write to ")
                + _location(self._path, Optional[String](self._table))
                + " is no longer open"
            )
        if count < 0 or start < 0 or start + count > batch.num_rows():
            raise Error(
                String("SqliteTableWriter: rows ")
                + String(start)
                + " to "
                + String(start + count)
                + " are not in a batch of "
                + String(batch.num_rows())
                + " rows"
            )
        self._check_batch(batch)
        var cells = List[_Cells]()
        for c in range(len(self._plans)):
            cells.append(_encode_column(batch, c, self._plans[c], start, count))
        for r in range(count):
            var rc = SQLITE_OK
            for c in range(len(self._plans)):
                rc = _bind_cell(
                    self._stmt, Int32(c + 1), self._plans[c].bind, cells[c], r
                )
                if rc != SQLITE_OK:
                    break
            if rc == SQLITE_OK:
                rc = sqlite3_step(self._stmt.handle)
                if rc == SQLITE_DONE:
                    rc = SQLITE_OK
            if rc != SQLITE_OK:
                var code = sqlite3_extended_errcode(self._conn.handle)
                var column = _column_in_message(
                    _error_text(self._conn), self._names
                )
                self._roll_back()
                raise _write_failure(
                    self._path,
                    self._table,
                    code,
                    self._rows + 1,
                    column,
                    False,
                    self._busy_timeout_ms,
                )
            _ = sqlite3_reset(self._stmt.handle)
            self._rows += 1

    def commit(mut self) raises -> Int:
        """Finalize the INSERT and commit. Returns the rows written, which are
        in the file only now.

        Raises:
            DATABASE_COMMIT_UNKNOWN: the commit failed with an I/O error;
                a file `begin` created stays.
            DATABASE_BUSY, DATABASE_PRIVILEGE_DENIED,
            DATABASE_SERVER_ERROR: the commit failed; the write is rolled
                back, and a file `begin` created is removed when the writer
                is dropped.
        """
        if not self._active:
            raise Error(
                String("SqliteTableWriter: the write to ")
                + _location(self._path, Optional[String](self._table))
                + " is no longer open"
            )
        self._stmt.finalize()
        # The code the COMMIT answers decides whether a file `begin` created
        # is removed when the writer is dropped (see `_removes_file`).
        var rc = _run(self._conn, "COMMIT")
        self._commit_rc = rc
        if rc != SQLITE_OK:
            self._roll_back()
            raise _write_failure(
                self._path,
                self._table,
                rc,
                0,
                Optional[String](),
                True,
                self._busy_timeout_ms,
            )
        self._active = False
        self._committed = True
        return self._rows

    def __deinit__(deinit self):
        """An uncommitted writer rolls back and removes the file it created."""
        self._stmt.finalize()
        if self._active:
            _ = _run(self._conn, "ROLLBACK")
        if _removes_file(self._created_file, self._committed, self._commit_rc):
            _remove_file(self._path)

    # -- the steps of begin --------------------------------------------------
    def _exec_or_raise(self, sql: String) raises:
        var rc = _run(self._conn, sql)
        if rc != SQLITE_OK:
            raise _write_failure(
                self._path,
                self._table,
                rc,
                0,
                Optional[String](),
                False,
                self._busy_timeout_ms,
            )

    def _prepare_table(mut self, mode: Int) raises:
        var state = _table_state(
            self._conn, self._path, self._table, self._busy_timeout_ms
        )
        if state.exists and (mode == TABLE_WRITE_CREATE or state.is_view):
            raise _table_exists(self._path, self._table, state.is_view)
        var q = _quote_identifier(self._table)
        if mode == TABLE_WRITE_REPLACE:
            self._exec_or_raise(String("DROP TABLE IF EXISTS ") + q)
            self._exec_or_raise(self._create_sql())
        elif not state.exists:
            self._exec_or_raise(self._create_sql())
        elif mode == TABLE_WRITE_DELETE_ROWS_OR_CREATE:
            self._exec_or_raise(String("DELETE FROM ") + q)

    def _create_sql(self) -> String:
        var sql = (
            String("CREATE TABLE ") + _quote_identifier(self._table) + " ("
        )
        for c in range(len(self._plans)):
            if c > 0:
                sql += ", "
            sql += (
                _quote_identifier(self._plans[c].name)
                + " "
                + self._plans[c].declared
            )
        return sql + ")"

    def _prepare_insert(mut self) raises:
        var sql = String("INSERT INTO ") + _quote_identifier(self._table) + " ("
        var marks = String()
        for c in range(len(self._plans)):
            if c > 0:
                sql += ", "
                marks += ", "
            sql += _quote_identifier(self._plans[c].name)
            marks += "?"
        sql += String(") VALUES (") + marks + ")"
        var buf = _nul_terminated(sql)
        var at = _prepare(self._conn, buf, 0, self._stmt)
        if at[0] != SQLITE_OK:
            raise _write_failure(
                self._path,
                self._table,
                sqlite3_extended_errcode(self._conn.handle),
                0,
                Optional[String](),
                False,
                self._busy_timeout_ms,
            )

    def _check_batch(self, batch: RecordBatch) raises:
        """The batch holds the columns `begin` was given."""
        var ok = batch.num_columns() == len(self._plans)
        if ok:
            for c in range(len(self._plans)):
                if (
                    batch.schema.field_name(c) != self._plans[c].name
                    or batch.schema.field_arrow_type(c)
                    != self._plans[c].arrow_type
                ):
                    ok = False
        if not ok:
            raise Error(
                String("SqliteTableWriter: a batch for ")
                + _location(self._path, Optional[String](self._table))
                + " does not hold the columns and types begin was given"
            )

    def _roll_back(mut self):
        """End the transaction now: the rows written so far are discarded and
        the writer takes no more."""
        self._stmt.finalize()
        if self._active:
            _ = _run(self._conn, "ROLLBACK")
            self._active = False


def _has_nul(s: String) -> Bool:
    var b = s.as_bytes()
    for i in range(len(b)):
        if b[i] == 0:
            return True
    return False


def _empty_handle() -> SqliteHandle:
    return sqlite_null_handle()


def _removes_file(created: Bool, committed: Bool, commit_rc: Int32) -> Bool:
    """Whether a dropped writer removes its file: only when `begin` created it,
    the write did not commit, and the last COMMIT (`commit_rc`, SQLITE_OK when
    none was tried) did not fail with an I/O error. An I/O error while
    committing (DATABASE_COMMIT_UNKNOWN) may have reached the disk; any other
    code means the COMMIT did not happen and the writer rolled it back."""
    if not created or committed:
        return False
    return (commit_rc & 0xFF) != SQLITE_IOERR


def _remove_file(path: String):
    """Remove the database file and a rollback journal beside it."""
    try:
        remove(path)
    except:
        pass
    var journal = path + "-journal"
    if exists(journal):
        try:
            remove(journal)
        except:
            pass


def _table_exists(path: String, table: String, is_view: Bool) -> Error:
    return Error(
        String("DATABASE_TABLE_EXISTS: ")
        + _write_location(path, table)
        + (
            String(": the name is a view, which is not written")
            if is_view
            else String(": the table already exists")
        )
    )


def _check_existing(
    path: String,
    table: String,
    mode: Int,
    plans: List[_ColumnPlan],
    busy_timeout_ms: Int,
) raises:
    """Read the existing file read-only and refuse a write that needs no row
    to be refused: CREATE onto an existing name, a view, or a frame that does
    not fit the table it appends to."""
    var conn = _Connection.open_read_only(path)
    _ = sqlite3_busy_timeout(conn.handle, Int32(busy_timeout_ms))
    var state = _table_state(conn, path, table, busy_timeout_ms)
    if not state.exists:
        return
    if mode == TABLE_WRITE_CREATE or state.is_view:
        raise _table_exists(path, table, state.is_view)
    if mode == TABLE_WRITE_REPLACE:
        return
    for c in range(len(plans)):
        var found = False
        for t in range(len(state.columns)):
            if _same_name(state.columns[t].name, plans[c].name):
                found = True
        if not found:
            raise Error(
                String("DATABASE_COLUMN_MISMATCH: ")
                + _write_location(path, table, Optional[String](plans[c].name))
                + ": the table has no such column"
            )
    for t in range(len(state.columns)):
        if not state.columns[t].not_null or state.columns[t].has_default:
            continue
        var given = False
        for c in range(len(plans)):
            if _same_name(state.columns[t].name, plans[c].name):
                given = True
        if not given:
            raise Error(
                String("DATABASE_COLUMN_MISMATCH: ")
                + _write_location(
                    path, table, Optional[String](state.columns[t].name)
                )
                + ": the column is NOT NULL without a default and the frame"
                + " does not give it"
            )

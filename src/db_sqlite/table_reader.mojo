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
# Ints, a Schema, SqliteArgs and RecordBatches, never a pointer (rule M1). The
# FFI is in ffi.mojo, the module that owns libsqlite3 (rule M9); the column
# values and the parsers are in reader_support.mojo.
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
#   BOOL                         -> BOOLEAN   (Arrow bool)
#   anything else                -> VARCHAR
#
# An expression column of a query has no declared type, so it reads as BLOB.
# Each value's storage class is checked against its column's type: BIGINT
# takes INTEGER; DOUBLE takes REAL or INTEGER; VARCHAR, DATE and TIMESTAMP
# take TEXT; BOOLEAN takes INTEGER; BLOB takes every class, read as SQLite's
# bytes of the value. Any other class is DATABASE_VALUE_TYPE_MISMATCH, naming
# the column, its declared type and the class found, never the value. A TEXT
# value that is not UTF-8, a DATE that is not YYYY-MM-DD, and a TIMESTAMP that
# is not YYYY-MM-DD[ HH:MM[:SS[.ffffff]]] (a `T` may stand for the space) are
# DATABASE_VALUE_UNREPRESENTABLE.
#
# PARTITIONS. `partition=` (a query only, partition.mojo) reads the query in
# ranges of an integer column, one statement per range, on the reader's one
# connection: the reader opens a read transaction by stepping a pin
# statement (`SELECT count(*) FROM sqlite_schema`) to its one row and keeping
# it unfinished, so SQLite holds the transaction open; it reads the column's
# MIN and MAX in it when no range was given, reads the ranges in order, and
# finalizes the pin after the last one, so every range sees the same snapshot and the ranges are exactly the query's rows, range by range (a
# query's ORDER BY holds within a range only). The column must be
# a column of the query's result whose declared type reads as BIGINT, and the
# query must prepare as a subquery; both are checked when the reader is made,
# also with a `limit` of 0, and refused with DATABASE_PARTITION_UNSUPPORTED.
#
# BOOLEAN. SQLite has no boolean storage class; it stores a boolean as the
# integer 0 or 1, so a BOOLEAN column reads 0 as false and 1 as true. Any
# other integer is DATABASE_VALUE_UNREPRESENTABLE, and any other storage
# class (a text such as 'true' among them) DATABASE_VALUE_TYPE_MISMATCH; a
# refusal of a BOOLEAN column's value also names its row (`row=<n>`, counted
# from 1 over the whole read), never the value.
#
# PROJECTION, ARGUMENTS, LIMIT. `columns=` (a table only) reads just those
# columns, in the given order, as `SELECT "c1", "c2" FROM "t"`; a name that is
# not a column of the table (compared exactly, with case) is
# DATABASE_SCHEMA_CHANGED. `schema()` is the columns read, and
# `source_schema()` is every column of the table: for a table it is learned
# from `SELECT *`, prepared and never stepped. `args=` binds the n-th value to
# the parameter `?n`; the count must equal the statement's parameter count. A
# `limit` of n reads at most n rows; 0 never steps the statement, so no row is
# read and no value is checked.
#
# SNAPSHOT. The reader runs one statement, and SQLite holds that statement's
# read transaction from its first step until it is finalized, so the batches
# of one reader are the table at one moment. The statement is finalized when
# it reaches its end or its limit, or when the reader is destroyed. A
# partitioned read runs its statements inside the one read transaction its pin
# statement holds open, ended (the pin finalized) when the last range ends,
# the limit is reached, a read fails, or the reader is destroyed.
#
# MESSAGES. `<CODE>: <operation> sqlite:<path> [table=<t>] [column=<c>
# [row=<n>]]`, then a reason (the row only for a BOOLEAN column's value). A
# message carries SQLite's result code, never SQLite's error text and never a
# value of a row.
# =============================================================================

from std.memory import UnsafePointer
from std.os.path import exists

from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder

from db_sqlite.ffi import (
    SqliteHandle,
    sqlite_null_handle,
    _ffi_null_byte,
    _FFI_ORIGIN,
    SQLITE_OK,
    SQLITE_ROW,
    SQLITE_DONE,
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
    sqlite3_bind_parameter_count,
    sqlite3_bind_int64,
    sqlite3_bind_double,
    sqlite3_bind_text,
    sqlite3_bind_blob,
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
from db_sqlite.reader_support import (
    _BIGINT,
    _VARCHAR,
    _BLOB,
    _BOOLEAN,
    _DOUBLE,
    _DATE,
    _ColumnValues,
    _arrow_type,
    _c_string,
    _copy_bytes,
    _kind_of_declared_type,
    _location,
    _nul_terminated,
    _open_failure,
    _parse_date,
    _parse_timestamp,
    _quote_identifier,
    _read_failure,
    _storage_class_name,
    _type_name,
)
from db_sqlite.partition import (
    SqlitePartition,
    _bounds_sql,
    _partition_count,
    _partition_sql,
)
from db_sqlite.sqlite_arg import (
    SqliteArg,
    _ARG_INTEGER,
    _ARG_REAL,
    _ARG_TEXT,
)


# =============================================================================
# SqliteTableReader
# =============================================================================
struct SqliteTableReader(Movable):
    """Reads one SQLite table, or one query's result, into Arrow record
    batches, through a read-only connection that never creates the file.

    Name exactly one source: `table=` (read the columns of that table or
    view, its name matched as SQLite matches names, without case; every
    column unless `columns=` lists the ones to read, in that order) or
    `query=` (one SELECT statement, in SQLite's own SQL, whose parameters
    `args=` binds in order; `partition=` reads it in ranges of an integer
    column, see the module header). `limit` is the most rows read in all (-1: no
    limit; 0: the statement is never stepped). `batch_rows` is the most rows
    one batch holds. `busy_timeout_ms` is how long a locked file is waited on
    before the read fails with DATABASE_BUSY.

    `schema()` is known as soon as the reader is constructed, before any row
    is read. `next_batch()` returns the next batch, or None once every row has
    been read; an empty result yields no batch at all.
    """

    # The statement is declared, and so destroyed, before the buffers bound to
    # it and before its connection.
    var _stmt: _Statement
    var _bound: List[List[UInt8]]
    var _conn: _Connection
    var _path: String
    var _table: Optional[String]
    var _names: List[String]
    var _decls: List[String]
    var _kinds: List[Int]
    var _schema: Schema
    var _source_schema: Schema
    var _batch_rows: Int
    var _remaining: Int
    var _busy_timeout_ms: Int
    # A partitioned read: the query and its values, re-bound in each range's
    # statement; the column and the cut range; the number of ranges (0 when
    # the read is not partitioned) and the next one to open; the pin
    # statement, stepped once and not finished, that holds the read
    # transaction open across the ranges.
    var _query: String
    var _args: List[SqliteArg]
    var _column: String
    var _lo: Int64
    var _hi: Int64
    var _parts: Int
    var _next_part: Int
    var _pin: _Statement
    var _rows_read: Int  # rows of the batches already returned

    def __init__(
        out self,
        path: String,
        *,
        table: Optional[String] = None,
        query: Optional[String] = None,
        columns: Optional[List[String]] = None,
        args: List[SqliteArg] = List[SqliteArg](),
        partition: Optional[SqlitePartition] = None,
        limit: Int = -1,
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
            DATABASE_SCHEMA_CHANGED: a name of `columns` is not a column of
                the table.
            DATABASE_SERVER_ERROR: the number of `args` is not the number of
                the statement's parameters.
            DATABASE_PARTITION_UNSUPPORTED: the `partition=` column is not a
                column of the query's result or does not read as BIGINT, or
                the query cannot be read as a subquery.
            DATABASE_FILE_NOT_A_DATABASE, DATABASE_BUSY,
            DATABASE_TABLE_NOT_FOUND, DATABASE_QUERY_NOT_ONE_RESULT: see the
                module header.
        """
        if Bool(table) == Bool(query):
            raise Error("SqliteTableReader: name exactly one of table= and query=")
        if columns and query:
            raise Error("SqliteTableReader: columns= applies to table= only")
        if partition and not query:
            raise Error("SqliteTableReader: partition= applies to query= only")
        if columns and len(columns.value()) == 0:
            raise Error("SqliteTableReader: columns= must name at least one column")
        if batch_rows < 1:
            raise Error(
                String("SqliteTableReader: batch_rows must be at least 1, got ")
                + String(batch_rows)
            )
        if limit < -1:
            raise Error(
                String("SqliteTableReader: limit must be -1 or at least 0, got ")
                + String(limit)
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

        var stmt = _Statement()
        var shape: _Shape
        var source_schema: Schema
        if table:
            var name = _resolve_table(conn, path, table, busy_timeout_ms)
            var star = _open_statement(
                conn,
                String("SELECT * FROM ") + _quote_identifier(name),
                path,
                table,
                busy_timeout_ms,
            )
            var star_shape = _Shape(star)
            source_schema = star_shape.schema.copy()
            if columns:
                var select_list = String()
                for i in range(len(columns.value())):
                    var want = columns.value()[i]
                    var found = False
                    for j in range(len(star_shape.names)):
                        if star_shape.names[j] == want:
                            found = True
                    if not found:
                        raise Error(
                            String("DATABASE_SCHEMA_CHANGED: read ")
                            + _location(path, table)
                            + " column="
                            + want
                            + ": the column is not in the table"
                        )
                    if i > 0:
                        select_list += ","
                    select_list += _quote_identifier(want)
                stmt = _open_statement(
                    conn,
                    String("SELECT ") + select_list + " FROM " + _quote_identifier(name),
                    path,
                    table,
                    busy_timeout_ms,
                )
                shape = _Shape(stmt)
            else:
                shape = star_shape^
                stmt = star^
        else:
            stmt = _open_statement(
                conn, query.value(), path, table, busy_timeout_ms
            )
            shape = _Shape(stmt)
            source_schema = shape.schema.copy()

        var wanted = Int(sqlite3_bind_parameter_count(stmt.handle))
        if wanted != len(args):
            raise Error(
                String("DATABASE_SERVER_ERROR: read ")
                + _location(path, table)
                + ": the query has "
                + String(wanted)
                + " parameters and "
                + String(len(args))
                + " values were given"
            )
        var bound = _bind_args(stmt, args, path, table, busy_timeout_ms)
        var column = String()
        var lo = Int64(0)
        var hi = Int64(0)
        var parts = 0
        var pin = _Statement()
        if partition:
            ref p = partition.value()
            column = p.column
            _check_partition_column(shape, column, path)
            var bounds = _prepare_bounds(conn, query.value(), column, path)
            if limit != 0:
                # The ranges' statements replace the query's, inside the one
                # read transaction the pin's step opens.
                stmt.finalize()
                pin = _pin_snapshot(conn, path, busy_timeout_ms)
                if p.lo:
                    lo = p.lo.value()
                    hi = p.hi.value()
                    parts = _partition_count(lo, hi, p.num)
                else:
                    var bounds_bufs = _bind_args(
                        bounds, args, path, table, busy_timeout_ms
                    )
                    var rc = sqlite3_step(bounds.handle)
                    if rc != SQLITE_ROW:
                        raise _read_failure(
                            path,
                            table,
                            sqlite3_extended_errcode(conn.handle),
                            busy_timeout_ms,
                        )
                    # No integer MIN or MAX (no row, only NULLs, or a value of
                    # another class, which the read refuses): one range.
                    parts = 1
                    if (
                        sqlite3_column_type(bounds.handle, Int32(0))
                        == SQLITE_INTEGER
                        and sqlite3_column_type(bounds.handle, Int32(1))
                        == SQLITE_INTEGER
                    ):
                        lo = sqlite3_column_int64(bounds.handle, Int32(0))
                        hi = sqlite3_column_int64(bounds.handle, Int32(1))
                        parts = _partition_count(lo, hi, p.num)
                    bounds.finalize()
                    _ = bounds_bufs^
                stmt = _open_statement(
                    conn,
                    _partition_sql(query.value(), column, lo, hi, parts, 0),
                    path,
                    table,
                    busy_timeout_ms,
                )
                bound = _bind_args(stmt, args, path, table, busy_timeout_ms)
        if limit == 0:
            # Never stepped: the lock a step would take is never taken.
            stmt.finalize()

        self._conn = conn^
        self._stmt = stmt^
        self._bound = bound^
        self._path = path
        self._table = table.copy()
        # Copied, not moved field by field: `shape` is assigned on several
        # paths, and the compiler refuses a partial move of it past a call
        # that raises.
        self._names = shape.names.copy()
        self._decls = shape.decls.copy()
        self._kinds = shape.kinds.copy()
        self._schema = shape.schema.copy()
        self._source_schema = source_schema^
        self._batch_rows = batch_rows
        self._remaining = limit
        self._busy_timeout_ms = busy_timeout_ms
        self._query = query.value() if query else String()
        self._args = args.copy()
        self._column = column^
        self._lo = lo
        self._hi = hi
        self._parts = parts
        self._next_part = 1
        self._pin = pin^
        self._rows_read = 0

    def schema(self) -> Schema:
        """The columns of the read: names as SQLite reports them, types by the
        declared-type table, every column nullable. With `columns=` these are
        the listed columns, in that order."""
        return self._schema.copy()

    def source_schema(self) -> Schema:
        """The columns the source has, whatever `columns=` selected: for a
        table every column of it, learned from `SELECT *` (prepared, never
        stepped); for a query the same as `schema()`."""
        return self._source_schema.copy()

    def next_batch(mut self) raises -> Optional[RecordBatch]:
        """The next at most `batch_rows` rows, or None once every row has been
        read or `limit` rows have been. A failing value or step ends the read:
        its statement is finalized, its lock released, and every later call
        returns None.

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
        var cap = self._batch_rows
        if self._remaining >= 0 and self._remaining < cap:
            cap = self._remaining
        var rows = 0
        while rows < cap:
            var rc = sqlite3_step(self._stmt.handle)
            if rc == SQLITE_DONE:
                self._stmt.finalize()
                if self._open_next_range():
                    continue
                break
            if rc != SQLITE_ROW:
                var code = sqlite3_extended_errcode(self._conn.handle)
                self._end()
                raise _read_failure(
                    self._path, self._table, code, self._busy_timeout_ms
                )
            try:
                for c in range(ncols):
                    self._read_value(cols[c], c, self._rows_read + rows + 1)
            except e:
                self._end()
                raise e^
            rows += 1
        if self._remaining >= 0:
            self._remaining -= rows
            if self._remaining == 0:
                self._end()
        self._rows_read += rows
        if rows == 0:
            return None
        var rbb = RecordBatchBuilder()
        for c in range(ncols):
            rbb.add_column(cols[c].build())
        return Optional[RecordBatch](rbb.build(self._schema.copy()))

    def _open_next_range(mut self) raises -> Bool:
        """Open the statement of the next range of a partitioned read, its
        values bound; False, with the read transaction ended, when there is
        none (always for a read that is not partitioned)."""
        if self._next_part >= self._parts:
            self._end()
            return False
        var stmt = _open_statement(
            self._conn,
            _partition_sql(
                self._query,
                self._column,
                self._lo,
                self._hi,
                self._parts,
                self._next_part,
            ),
            self._path,
            self._table,
            self._busy_timeout_ms,
        )
        var bound = _bind_args(
            stmt, self._args, self._path, self._table, self._busy_timeout_ms
        )
        # The finished statement goes first, then the buffers bound to it.
        self._stmt = stmt^
        self._bound = bound^
        self._next_part += 1
        return True

    def _end(mut self):
        """Finalize the statement and the pin, if one is held: the read
        transaction ends with the connection's last active statement, so its
        lock is released now, not when the reader is destroyed."""
        self._stmt.finalize()
        self._next_part = self._parts
        self._pin.finalize()

    def _read_value(self, mut dst: _ColumnValues, c: Int, row: Int) raises:
        """Append the current row's value of column `c` to `dst`; `row` is
        the row's number in the read, from 1."""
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
        elif kind == _BOOLEAN:
            if cls != SQLITE_INTEGER:
                raise self._mismatch(c, cls, row)
            var v = sqlite3_column_int64(stmt, col)
            if v != 0 and v != 1:
                raise self._unrepresentable(
                    c,
                    "a BOOLEAN value is an integer other than 0 and 1",
                    row,
                )
            dst.append_int(v)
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

    def _column_at(self, c: Int, row: Int) -> String:
        """` column=<c>`, and ` row=<row>` when `row` is at least 1."""
        var s = String(" column=") + self._names[c]
        if row >= 1:
            s += String(" row=") + String(row)
        return s^

    def _mismatch(self, c: Int, cls: Int32, row: Int = 0) -> Error:
        return Error(
            String("DATABASE_VALUE_TYPE_MISMATCH: read ")
            + _location(self._path, self._table)
            + self._column_at(c, row)
            + ": declared as '"
            + self._decls[c]
            + "' ("
            + _type_name(self._kinds[c])
            + "), found a value of storage class "
            + _storage_class_name(cls)
        )

    def _unrepresentable(self, c: Int, reason: String, row: Int = 0) -> Error:
        return Error(
            String("DATABASE_VALUE_UNREPRESENTABLE: read ")
            + _location(self._path, self._table)
            + self._column_at(c, row)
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
# The shape of a prepared statement's result, and the binding of its arguments.
# =============================================================================
struct _Shape(Movable):
    """The names, declared types, komira types and Arrow schema of a prepared
    statement's result columns."""

    var names: List[String]
    var decls: List[String]
    var kinds: List[Int]
    var schema: Schema

    def __init__(out self, stmt: _Statement):
        var names = List[String]()
        var decls = List[String]()
        var kinds = List[Int]()
        var sb = SchemaBuilder()
        for c in range(Int(sqlite3_column_count(stmt.handle))):
            var name = _c_string(sqlite3_column_name(stmt.handle, Int32(c)))
            var decl = _c_string(sqlite3_column_decltype(stmt.handle, Int32(c)))
            var kind = _kind_of_declared_type(decl)
            sb.add_field(Field(name, _arrow_type(kind), True))
            names.append(name^)
            decls.append(decl^)
            kinds.append(kind)
        self.names = names^
        self.decls = decls^
        self.kinds = kinds^
        self.schema = sb.build()


def _check_partition_column(shape: _Shape, column: String, path: String) raises:
    """`column` is a column of the query's result that reads as BIGINT."""
    var head = (
        String("DATABASE_PARTITION_UNSUPPORTED: read ")
        + _location(path, None)
        + " column="
        + column
        + ": "
    )
    for j in range(len(shape.names)):
        if shape.names[j] == column:
            if shape.kinds[j] != _BIGINT:
                raise Error(
                    head
                    + "partition_on needs a column whose declared type reads as"
                    + " BIGINT, and its declared type is '"
                    + shape.decls[j]
                    + "'"
                )
            return
    raise Error(head + "partition_on names no column of the query's result")


def _prepare_bounds(
    conn: _Connection, query: String, column: String, path: String
) raises -> _Statement:
    """The prepared MIN/MAX statement of `column` over `query`, which reads
    the query as a subquery, as every range's statement does: a query that
    cannot be one (a `;` at its end, a statement that is not a SELECT) is
    refused here."""
    var sql = _nul_terminated(_bounds_sql(query, column))
    var stmt = _Statement()
    var at = _prepare(conn, sql, 0, stmt)
    if at[0] != SQLITE_OK:
        raise Error(
            String("DATABASE_PARTITION_UNSUPPORTED: read ")
            + _location(path, None)
            + " column="
            + column
            + ": partition_on reads the query as SELECT * FROM (<query>) AS p,"
            + " and SQLite cannot prepare it so: write the query as one SELECT"
            + " with no ';' at its end"
        )
    return stmt^


def _pin_snapshot(
    conn: _Connection, path: String, busy_timeout_ms: Int
) raises -> _Statement:
    """A statement stepped to its one row and left unfinished. SQLite keeps a
    connection's read transaction open while any of its statements is active,
    so every statement stepped until the pin is finalized reads the snapshot
    its step took."""
    var stmt = _prepare_one(
        conn, "SELECT count(*) FROM sqlite_schema", path, None, busy_timeout_ms
    )
    var rc = sqlite3_step(stmt.handle)
    if rc != SQLITE_ROW:
        raise _read_failure(
            path, None, sqlite3_extended_errcode(conn.handle), busy_timeout_ms
        )
    return stmt^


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

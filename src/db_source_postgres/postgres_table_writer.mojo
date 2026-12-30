# =============================================================================
# postgres_table_writer — PostgresTableWriter: Arrow record batches written
# into one Postgres table, in one transaction, by one binary COPY.
# =============================================================================
#
# The write path of docs/design/database_table_write.md ("How each engine
# writes", Postgres): `begin` connects and opens `BEGIN`, makes or empties the
# table as the mode says and starts `COPY ... FROM STDIN (FORMAT binary)`;
# every `append` encodes its rows as binary COPY tuples (postgres_write_types)
# and sends them; `commit` ends the COPY and sends `COMMIT`. The rows are in
# the table only after `commit` returns. The writer owns its connection and
# the reactor its caller moved into `begin`, a reactor of the runtime `RT` the
# caller drives, on which it drives every statement; it starts no runtime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"). Nothing in its public surface is a pointer.
#
# ORDER OF `begin`:
#   1. no network yet: a frame with no column, a schema or table name that is
#      empty (the schema may be), holds a NUL byte or is longer than 63 bytes
#      (Postgres cuts an identifier there), two columns of one name
#      (DATABASE_LOCATION_REFUSED), and a column whose type Postgres is not
#      given (DATABASE_TYPE_UNSUPPORTED, naming the column and the type);
#   2. the login is asked for and the connection made, as a scan's is, and its
#      refusals are `pg_remap_error`'s (`connect`);
#   3. `BEGIN`;
#   4. the mode: CREATE runs CREATE TABLE (a table of that name is
#      DATABASE_TABLE_EXISTS); REPLACE runs DROP TABLE IF EXISTS and CREATE
#      TABLE; APPEND_OR_CREATE and DELETE_ROWS_OR_CREATE read the table's
#      columns from the catalog and create the table when there are none, else
#      require every frame column to be a table column and every column that
#      is NOT NULL with no default to be in the frame
#      (DATABASE_COLUMN_MISMATCH), and every frame column to be one komira
#      casts to the table column's type (DATABASE_CAST_FAILED); DELETE_ROWS
#      then runs DELETE FROM;
#   5. the COPY starts, with the frame's columns in the frame's order.
#
# FAILURE. Any failure after BEGIN that happens before COMMIT is sent rolls
# the write back before it raises: a COPY that is open is ended with CopyFail,
# `ROLLBACK` is sent (its own failure is ignored) and the connection is
# closed; a writer dropped before `commit` does the same. A server's refusal
# of the rows arrives when the COPY ends, so a row the server refuses raises
# from `commit`. Once COMMIT is sent the writer never sends another and never
# reconnects: a server's refusal of it (Postgres has rolled back) is mapped as
# below, and a connection lost after it was sent is DATABASE_COMMIT_UNKNOWN.
#
# MESSAGES. `<CODE>: write postgres://<host>:<port>/<database>
# table=<schema>.<table>[ column=<c>][ sqlstate=<s>][ tls=require]: <reason>`.
# A message carries the code, the table, the column and SQLSTATE when they
# apply and the 1-based row of the write for a value komira refused, never a
# value, never a user or password and never the server's own message text. A
# server's refusal (`PgError[<severity> <sqlstate>]`, with the constraint and
# column it names) is mapped by SQLSTATE: class 23 DATABASE_CONSTRAINT_VIOLATED,
# 42501 DATABASE_PRIVILEGE_DENIED, 42P07 DATABASE_TABLE_EXISTS, class 22
# DATABASE_CAST_FAILED, any other DATABASE_SERVER_ERROR; a failure with no
# SQLSTATE is `pg_remap_error`'s (DATABASE_TRANSPORT).
# =============================================================================

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_in import (
    PgCopyRows,
    pg_copy_in_abort,
    pg_copy_in_finish,
    pg_copy_in_send,
    pg_copy_in_start,
    pg_refusal_text,
)
from db_postgres.wire.pg_tls import pg_reactor_connect
from db_postgres.wire.pgwire import (
    MSG_CMD_COMPLETE,
    MSG_ERROR,
    MSG_READY,
    command_tag,
)
from db_source import (
    DATABASE_CAST_FAILED,
    DATABASE_COLUMN_MISMATCH,
    DATABASE_COMMIT_UNKNOWN,
    DATABASE_CONSTRAINT_VIOLATED,
    DATABASE_LOCATION_REFUSED,
    DATABASE_PRIVILEGE_DENIED,
    DATABASE_SERVER_ERROR,
    DATABASE_TABLE_EXISTS,
    DATABASE_TYPE_UNSUPPORTED,
)
from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
)

from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_login import PgLogin, PgLoginSource
from db_source_postgres.postgres_scan_binding import postgres_location
from db_source_postgres.postgres_write_sql import (
    pg_copy_in_sql,
    pg_create_table_sql,
    pg_delete_rows_sql,
    pg_drop_table_sql,
    pg_table_columns_sql,
)
from db_source_postgres.postgres_write_types import (
    PgEncodeRefusal,
    PgWriteColumn,
    pg_arrow_type_text,
    pg_cast_column,
    pg_encode_rows,
    pg_oid_text,
    pg_write_column,
)

comptime _STORAGE_MALFORMED = "STORAGE_MALFORMED"
comptime _MAX_NAME_BYTES = 63


struct PostgresWriteTarget(Copyable, Movable):
    """Where a write goes: the server, the table (`schema` may be empty, and
    then the server's search path decides) and the name of the credential the
    login is sealed under."""

    var host: String
    var port: UInt16
    var database: String
    var tls: PgTlsMode
    var schema: String
    var table: String
    var credential: String

    def __init__(
        out self,
        host: String,
        port: UInt16,
        database: String,
        tls: PgTlsMode,
        schema: String,
        table: String,
        credential: String,
    ):
        self.host = host
        self.port = port
        self.database = database
        self.tls = tls.copy()
        self.schema = schema
        self.table = table
        self.credential = credential

    def site(self) -> PgSite:
        return PgSite.of(self.host, self.port, self.database, self.tls)

    def table_field(self) -> String:
        """`table=<schema>.<table>`, or `table=<table>` with no schema."""
        if self.schema.byte_length() == 0:
            return String("table=") + self.table
        return String("table=") + self.schema + String(".") + self.table

    def location(self) -> String:
        """`postgres://<host>:<port>/<database> table=<schema>.<table>`."""
        return (
            postgres_location(self.host, Int64(self.port), self.database)
            + String(" ")
            + self.table_field()
        )


def _write_error(
    target: PostgresWriteTarget,
    code: String,
    column: String,
    sqlstate: String,
    reason: String,
    with_table: Bool = True,
) -> Error:
    """The named refusal of a write: `fields` are the table, then the column
    and the SQLSTATE when they are given."""
    var fields = String("")
    if with_table:
        fields = target.table_field()
    if column.byte_length() > 0:
        if fields.byte_length() > 0:
            fields += String(" ")
        fields += String("column=") + column
    if sqlstate.byte_length() > 0:
        if fields.byte_length() > 0:
            fields += String(" ")
        fields += String("sqlstate=") + sqlstate
    return Error(target.site().message(code, String("write"), fields, reason))


def _text_between(text: String, marker: String, stop: String) -> String:
    """The part of `text` after the first `marker` up to the first `stop`
    after it (or the end); "" when there is no marker."""
    var at = text.find(marker).or_else(-1)
    if at < 0:
        return String("")
    var b = text.as_bytes()
    var start = at + marker.byte_length()
    var end = len(b)
    if stop.byte_length() > 0:
        var s = text.find(stop, start).or_else(-1)
        if s >= 0:
            end = s
    return String(StringSlice(unsafe_from_utf8=b[start:end]))


def _write_refusal(text: String, target: PostgresWriteTarget) -> Error:
    """The named refusal for a failure `text` of the write (see the file
    header's MESSAGES)."""
    if text.startswith("DATABASE_") or text.startswith(_STORAGE_MALFORMED):
        return Error(text)
    var state = pg_sqlstate_of(text)
    if state.byte_length() == 0:
        return pg_remap_error(
            text, target.site(), String("write"), target.credential
        )
    var column = _text_between(text, String(" column="), String(""))
    var constraint = _text_between(
        text, String(" constraint="), String(" column=")
    )
    if state == String("42501"):
        return _write_error(
            target,
            String(DATABASE_PRIVILEGE_DENIED),
            column,
            state,
            String("the server refused the privilege the write needs"),
        )
    if state == String("42P07"):
        return _write_error(
            target,
            String(DATABASE_TABLE_EXISTS),
            column,
            state,
            String("the table already exists"),
        )
    if state.startswith("23"):
        var reason = String("a row violates a constraint")
        if constraint.byte_length() > 0:
            reason = String("a row violates constraint ") + constraint
        return _write_error(
            target,
            String(DATABASE_CONSTRAINT_VIOLATED),
            column,
            state,
            reason,
        )
    if state.startswith("22"):
        return _write_error(
            target,
            String(DATABASE_CAST_FAILED),
            column,
            state,
            String("the server refused a value of the frame"),
        )
    return _write_error(
        target,
        String(DATABASE_SERVER_ERROR),
        column,
        state,
        String("the server refused the statement"),
    )


def _commit_failure(
    target: PostgresWriteTarget, lost: Bool, refusal: String, tag: String
) -> Optional[Error]:
    """What the answer to COMMIT means, as a refusal; None when the server
    committed. `lost`: the connection failed after COMMIT was sent;
    `refusal`: the text of an ErrorResponse it answered ("" for none); `tag`:
    the CommandComplete tag it answered."""
    if lost:
        return _write_error(
            target,
            String(DATABASE_COMMIT_UNKNOWN),
            String(""),
            String(""),
            String(
                "the connection was lost after COMMIT was sent, so the rows"
                " may or may not be in the table; komira does not retry the"
                " write"
            ),
        )
    if refusal.byte_length() > 0:
        return _write_refusal(refusal, target)
    if tag.startswith("ROLLBACK"):
        return _write_error(
            target,
            String(DATABASE_SERVER_ERROR),
            String(""),
            String(""),
            String(
                "the server rolled the transaction back instead of committing"
                " it"
            ),
        )
    return None


def _has_nul(s: String) -> Bool:
    var b = s.as_bytes()
    for i in range(len(b)):
        if b[i] == 0:
            return True
    return False


def _check_name(
    target: PostgresWriteTarget, what: String, name: String, allow_empty: Bool
) raises:
    """Refuse a name Postgres would cut or cannot hold: empty (unless
    `allow_empty`), with a NUL byte, or longer than 63 bytes."""
    if name.byte_length() == 0 and not allow_empty:
        raise _write_error(
            target,
            String(DATABASE_LOCATION_REFUSED),
            String(""),
            String(""),
            String("the ") + what + String(" is empty"),
            False,
        )
    if _has_nul(name):
        raise _write_error(
            target,
            String(DATABASE_LOCATION_REFUSED),
            String(""),
            String(""),
            String("the ") + what + String(" holds a NUL byte"),
            False,
        )
    if name.byte_length() > _MAX_NAME_BYTES:
        raise _write_error(
            target,
            String(DATABASE_LOCATION_REFUSED),
            String(""),
            String(""),
            String("the ")
            + what
            + String(" is longer than ")
            + String(_MAX_NAME_BYTES)
            + String(" bytes, where Postgres cuts an identifier"),
            False,
        )


def _plan_columns(
    target: PostgresWriteTarget, schema: Schema
) raises -> List[PgWriteColumn]:
    """Check everything about the write that needs no server, and map every
    column of `schema` to its Postgres column."""
    _check_name(target, String("schema name"), target.schema, True)
    _check_name(target, String("table name"), target.table, False)
    if schema.num_columns() == 0:
        raise _write_error(
            target,
            String(DATABASE_LOCATION_REFUSED),
            String(""),
            String(""),
            String("the frame has no columns"),
        )
    for c in range(schema.num_columns()):
        _check_name(
            target,
            String("name of column ") + String(c + 1) + String(" of the frame"),
            schema.field_name(c),
            False,
        )
        for p in range(c):
            if schema.field_name(p) == schema.field_name(c):
                raise _write_error(
                    target,
                    String(DATABASE_LOCATION_REFUSED),
                    schema.field_name(c),
                    String(""),
                    String("the frame has two columns of this name"),
                )
    var columns = List[PgWriteColumn]()
    for c in range(schema.num_columns()):
        var at = schema.field_arrow_type(c)
        var zoned = schema.field_tz(c) != ""
        var planned = pg_write_column(
            schema.field_name(c),
            at,
            zoned,
            schema.field_decimal_precision(c),
            schema.field_decimal_scale(c),
        )
        if not planned:
            raise _write_error(
                target,
                String(DATABASE_TYPE_UNSUPPORTED),
                schema.field_name(c),
                String(""),
                String("the type ")
                + pg_arrow_type_text(at, zoned)
                + String(" cannot be written to Postgres"),
            )
        columns.append(planned.take())
    return columns^


def _connect[
    RT: Runtime
](
    login: PgLogin, mut reactor: Reactor[RT.Sink], target: PostgresWriteTarget
) raises -> PgConnection:
    """Connect and log in with `login`, as a scan's connection does: the
    password is revealed into a String that lives only for the startup call,
    and a failure is raised without the server's text."""
    var site = target.site()
    try:
        var stream = pg_reactor_connect[RT](
            reactor, target.host, target.port, site
        )
        var conn = PgConnection(stream^, site.copy())
        var password = String(
            StringSlice(unsafe_from_utf8=login.password.revealed_bytes())
        )
        conn.startup_and_auth[RT](
            reactor, login.user, password, target.database
        )
        return conn^
    except e:
        raise pg_remap_error(
            String(e), site, String("connect"), target.credential
        )


struct _TableColumn(Copyable, Movable):
    """One live column of an existing table: its name, its type OID and
    whether the frame must give it (NOT NULL with no default)."""

    var name: String
    var oid: UInt32
    var required: Bool

    def __init__(out self, name: String, oid: UInt32, required: Bool):
        self.name = name
        self.oid = oid
        self.required = required


struct PostgresTableWriter[L: PgLoginSource, RT: Runtime](Movable):
    """Writes record batches into one Postgres table in one transaction, on
    the reactor of `RT`, the runtime its caller drives, which the caller
    moves into `begin`.

    `begin` checks everything that needs no row, connects, opens the
    transaction, makes or empties the table and starts the COPY; `append`
    sends rows; `commit` ends the COPY, commits and returns how many rows were
    sent. A writer that has not committed (dropped, or failed) rolls back when
    it is destroyed.
    """

    # The connection is declared, and so destroyed, before its reactor.
    var _conn: PgConnection
    var _reactor: Reactor[Self.RT.Sink]
    var _target: PostgresWriteTarget
    var _columns: List[PgWriteColumn]
    var _rows: Int
    var _open: Bool
    var _copying: Bool

    def __init__(
        out self,
        var conn: PgConnection,
        var reactor: Reactor[Self.RT.Sink],
        var target: PostgresWriteTarget,
        var columns: List[PgWriteColumn],
    ):
        """A writer over a connected `conn`, driven on `reactor`, that has
        sent nothing."""
        self._conn = conn^
        self._reactor = reactor^
        self._target = target^
        self._columns = columns^
        self._rows = 0
        self._open = False
        self._copying = False

    @staticmethod
    def begin(
        logins: Self.L,
        target: PostgresWriteTarget,
        mode: Int,
        schema: Schema,
        var reactor: Reactor[Self.RT.Sink],
    ) raises -> Self:
        """Check the write, connect, open the transaction, prepare the table
        and start the COPY, on `reactor`, the caller's, which the writer then
        owns.

        `mode` is one of plan_wire's `DATABASE_WRITE_*` constants and `schema`
        the columns of the batches `append` will be given.

        Raises:
            DATABASE_LOCATION_REFUSED, DATABASE_TYPE_UNSUPPORTED: before any
                connection.
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH,
            DATABASE_AUTH_FAILED, DATABASE_TLS_REQUIRED,
            DATABASE_TLS_VERIFY_FAILED, DATABASE_TRANSPORT: the login and the
                connection.
            DATABASE_TABLE_EXISTS, DATABASE_COLUMN_MISMATCH,
            DATABASE_CAST_FAILED, DATABASE_PRIVILEGE_DENIED,
            DATABASE_SERVER_ERROR: the table; the transaction is rolled back.
        """
        if (
            mode < DATABASE_WRITE_CREATE
            or mode > DATABASE_WRITE_DELETE_ROWS_OR_CREATE
        ):
            raise Error(
                String(
                    "PostgresTableWriter: mode must be one of the"
                    " DATABASE_WRITE_* constants, got "
                )
                + String(mode)
            )
        var columns = _plan_columns(target, schema)
        var login = logins.login(target.credential, target.location())
        var conn = _connect[Self.RT](login, reactor, target)
        var w = Self(conn^, reactor^, target.copy(), columns^)
        try:
            w._start(mode)
        except e:
            w._abandon()
            raise e^
        return w^

    def rows(self) -> Int:
        """The rows sent so far."""
        return self._rows

    def append(mut self, batch: RecordBatch) raises:
        """Encode every row of `batch`, which must hold the columns `begin`
        was given, and send them.

        A failing batch rolls the whole write back at once, and the writer
        takes no more rows.

        Raises:
            DATABASE_CAST_FAILED: a value komira cannot send as its column's
                type; the message names the column and the 1-based row of the
                write.
            DATABASE_TRANSPORT: the connection failed.
        """
        if not self._copying:
            raise Error(
                String("PostgresTableWriter: the write to ")
                + self._target.location()
                + String(" is no longer open")
            )
        if not self._holds_columns(batch):
            self._abandon()
            raise Error(
                String("PostgresTableWriter: a batch for ")
                + self._target.location()
                + String(" does not hold the columns and types begin was given")
            )
        var rows = PgCopyRows()
        var refusal = Optional[PgEncodeRefusal](None)
        try:
            refusal = pg_encode_rows(batch, self._columns, self._rows + 1, rows)
        except e:
            self._abandon()
            raise Error(String(e))
        if refusal:
            self._abandon()
            raise _write_error(
                self._target,
                String(DATABASE_CAST_FAILED),
                refusal.value().column,
                String(""),
                String("row ")
                + String(refusal.value().row)
                + String(": ")
                + refusal.value().reason,
            )
        try:
            ref reactor = self._reactor
            pg_copy_in_send[Self.RT](self._conn, reactor, rows)
        except e:
            self._abandon()
            raise _write_refusal(String(e), self._target)
        self._rows += batch.num_rows()

    def commit(mut self) raises -> Int:
        """End the COPY and commit. Returns the rows sent, which are in the
        table only now.

        Raises:
            DATABASE_CONSTRAINT_VIOLATED, DATABASE_CAST_FAILED,
            DATABASE_PRIVILEGE_DENIED, DATABASE_SERVER_ERROR: the server
                refused the rows or the COMMIT; the write is rolled back.
            DATABASE_COMMIT_UNKNOWN: the connection was lost after COMMIT was
                sent; the rows may or may not be in the table.
        """
        if not self._copying:
            raise Error(
                String("PostgresTableWriter: the write to ")
                + self._target.location()
                + String(" is no longer open")
            )
        self._copying = False
        try:
            ref reactor = self._reactor
            _ = pg_copy_in_finish[Self.RT](self._conn, reactor)
        except e:
            self._abandon()
            raise _write_refusal(String(e), self._target)
        # From here the server may commit whatever the writer hears, so the
        # writer never rolls back, never sends COMMIT again and never
        # reconnects.
        self._open = False
        var refusal = String("")
        var tag = String("")
        var lost = False
        try:
            ref reactor = self._reactor
            self._conn.send_simple_query[Self.RT](reactor, String("COMMIT"))
            var done = False
            while not done:
                var msg = self._conn.read_message[Self.RT](reactor)
                if msg.msg_type == MSG_CMD_COMPLETE:
                    tag = command_tag(msg)
                elif msg.msg_type == MSG_ERROR:
                    refusal = pg_refusal_text(msg)
                elif msg.msg_type == MSG_READY:
                    done = True
        except:
            lost = True
        self._conn.close()
        var failure = _commit_failure(self._target, lost, refusal, tag)
        if failure:
            raise failure.take()
        return self._rows

    def __deinit__(deinit self):
        """An uncommitted writer rolls back."""
        self._abandon()

    # -- the steps of begin --------------------------------------------------
    def _exec(mut self, sql: String) raises:
        """Run one statement; a failure is the named refusal."""
        try:
            ref reactor = self._reactor
            _ = self._conn.execute[Self.RT](reactor, sql)
        except e:
            raise _write_refusal(String(e), self._target)

    def _start(mut self, mode: Int) raises:
        self._exec(String("BEGIN"))
        self._open = True
        var target = self._target.copy()
        if mode == DATABASE_WRITE_CREATE:
            self._exec(
                pg_create_table_sql(target.schema, target.table, self._columns)
            )
        elif mode == DATABASE_WRITE_REPLACE:
            self._exec(pg_drop_table_sql(target.schema, target.table))
            self._exec(
                pg_create_table_sql(target.schema, target.table, self._columns)
            )
        else:
            var existing = self._table_columns()
            if len(existing) == 0:
                self._exec(
                    pg_create_table_sql(
                        target.schema, target.table, self._columns
                    )
                )
            else:
                self._fit(existing)
                if mode == DATABASE_WRITE_DELETE_ROWS_OR_CREATE:
                    self._exec(
                        pg_delete_rows_sql(target.schema, target.table)
                    )
        var names = List[String]()
        for c in range(len(self._columns)):
            names.append(self._columns[c].name)
        try:
            ref reactor = self._reactor
            pg_copy_in_start[Self.RT](
                self._conn,
                reactor,
                pg_copy_in_sql(target.schema, target.table, names),
            )
        except e:
            raise _write_refusal(String(e), self._target)
        self._copying = True

    def _table_columns(mut self) raises -> List[_TableColumn]:
        """The live columns of the target table, in order: none when there is
        no such table."""
        var out = List[_TableColumn]()
        try:
            ref reactor = self._reactor
            var rows = self._conn.query[Self.RT](
                reactor,
                pg_table_columns_sql(
                    self._target.schema, self._target.table
                ),
            )
            for i in range(rows.__len__()):
                out.append(
                    _TableColumn(
                        rows.row(i).get_text(0),
                        UInt32(Int(rows.row(i).get_text(1))),
                        rows.row(i).get_text(2) == String("true"),
                    )
                )
        except e:
            raise _write_refusal(String(e), self._target)
        return out^

    def _fit(mut self, existing: List[_TableColumn]) raises:
        """Check the frame fits the existing table and send each frame column
        as its table column's type."""
        for c in range(len(self._columns)):
            var found = False
            for t in range(len(existing)):
                if existing[t].name == self._columns[c].name:
                    found = True
            if not found:
                raise _write_error(
                    self._target,
                    String(DATABASE_COLUMN_MISMATCH),
                    self._columns[c].name,
                    String(""),
                    String("the table has no such column"),
                )
        for t in range(len(existing)):
            if not existing[t].required:
                continue
            var given = False
            for c in range(len(self._columns)):
                if existing[t].name == self._columns[c].name:
                    given = True
            if not given:
                raise _write_error(
                    self._target,
                    String(DATABASE_COLUMN_MISMATCH),
                    existing[t].name,
                    String(""),
                    String(
                        "the column is NOT NULL without a default and the"
                        " frame does not give it"
                    ),
                )
        for c in range(len(self._columns)):
            for t in range(len(existing)):
                if existing[t].name != self._columns[c].name:
                    continue
                var cast = pg_cast_column(self._columns[c], existing[t].oid)
                if not cast:
                    raise _write_error(
                        self._target,
                        String(DATABASE_CAST_FAILED),
                        self._columns[c].name,
                        String(""),
                        String("komira does not cast ")
                        + pg_arrow_type_text(
                            self._columns[c].arrow_type, self._columns[c].zoned
                        )
                        + String(" to ")
                        + pg_oid_text(existing[t].oid),
                    )
                self._columns[c] = cast.take()

    def _holds_columns(self, batch: RecordBatch) -> Bool:
        """The batch holds the columns `begin` was given."""
        if batch.num_columns() != len(self._columns):
            return False
        for c in range(len(self._columns)):
            if (
                batch.schema.field_name(c) != self._columns[c].name
                or batch.schema.field_arrow_type(c)
                != self._columns[c].arrow_type
            ):
                return False
        return True

    def _abandon(mut self):
        """End the write now, as a failure: a COPY that is open is failed,
        the transaction is rolled back (its own failure ignored) and the
        connection is closed. Nothing happens once COMMIT has been sent."""
        if self._copying:
            self._copying = False
            try:
                ref reactor = self._reactor
                pg_copy_in_abort[Self.RT](
                    self._conn, reactor, String("the write was abandoned")
                )
            except:
                pass
        if self._open:
            self._open = False
            try:
                ref reactor = self._reactor
                _ = self._conn.execute[Self.RT](reactor, String("ROLLBACK"))
            except:
                pass
        self._conn.close()

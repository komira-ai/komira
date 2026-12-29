# =============================================================================
# db_postgres/wire/pg_copy_op.mojo — PgCopyOutOp, the describe step, cancel
# =============================================================================
#
# A table or query read is one statement,
# `COPY (SELECT ...) TO STDOUT (FORMAT binary)`, whose rows stream back one
# CopyData per row (docs/design/database_source.md, "Postgres: the wire
# protocol"). Three pieces serve it:
#
#   * `pg_describe_columns` sends Parse and Describe for the SELECT on the
#     unnamed statement and returns its RowDescription's columns (with their
#     type modifiers): `pg_copy_columns` maps them, refusing an unmapped OID
#     before any row is read.
#   * `PgCopyOutOp` sends the COPY and reads its answer poll-shaped, like
#     `PgQueryOp`: it OWNS its `PgConnection` by value (the s2n mid-record
#     state stays pinned across parks) and a `PgCopyFrame` (the framing
#     cursor and the batch being filled), and hands out a `PgCopyBatch`
#     whenever one fills, so the reader never holds the whole result.
#   * `pg_cancel` asks the server to cancel the session's running statement:
#     a CancelRequest on a connection of its own (in the session's TLS mode:
#     under a mode that encrypts the secret key never crosses the network in
#     plaintext; under `disable`, or `prefer` after `N`, it does), carrying the
#     BackendKeyData the session's startup read. The running COPY then ends
#     with SQLSTATE 57014, `DATABASE_SERVER_ERROR`, and the session is ready
#     for its next statement.
#
# Encapsulation: no UnsafePointer in any signature; the reactor is threaded
# per call; the fd is read from the owned connection at each registration.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import (
    PgCancelKey,
    PgConfig,
    DATABASE_SERVER_ERROR,
)
from db_postgres.wire.pg_copy_frame import (
    PgCopyBatch,
    PgCopyFrame,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from db_postgres.wire.pg_copy_types import PgCopyColumn
from db_postgres.wire.pg_tls import (
    PgReactorStream,
    pg_reactor_connect,
    PG_RECV_DONE,
    PG_RECV_PENDING,
)
from db_postgres.wire.pgwire import (
    ColumnDesc,
    encode_cancel_request,
    encode_describe_statement,
    encode_parse,
    encode_sync,
    parse_error_fields,
    parse_row_description,
    MSG_ERROR,
    MSG_NO_DATA,
    MSG_READY,
    MSG_ROW_DESC,
)


# =============================================================================
# The describe step
# =============================================================================
def pg_describe_columns[
    RT: Runtime,
](
    mut conn: PgConnection, mut reactor: Reactor[RT.Sink], select_sql: String
) raises -> List[ColumnDesc]:
    """The columns `select_sql` returns, from Parse and Describe on the
    unnamed statement (nothing runs). A statement that returns no rows
    (NoData) has none. A server error raises `DATABASE_SERVER_ERROR` with its
    SQLSTATE, after reading on to ReadyForQuery; a RowDescription shorter than
    it declares closes the connection and raises."""
    var msg = encode_parse(String(""), select_sql, List[UInt32]())
    for b in encode_describe_statement(String("")):
        msg.append(b)
    for b in encode_sync():
        msg.append(b)
    conn.send_bytes[RT](reactor, Span[UInt8](msg))
    var cols = List[ColumnDesc]()
    var server_error = String("")
    for _ in range(4096):
        var m = conn.read_message[RT](reactor)
        if m.msg_type == MSG_READY:
            if len(server_error.as_bytes()) > 0:
                raise Error(server_error)
            return cols^
        if m.msg_type == MSG_ROW_DESC:
            try:
                cols = parse_row_description(m)
            except e:
                conn.close()
                raise e^
        elif m.msg_type == MSG_ERROR:
            server_error = conn.site().message(
                DATABASE_SERVER_ERROR,
                "describe",
                "sqlstate=" + parse_error_fields(m).sqlstate,
            )
    raise Error("PgConnection: did not reach ReadyForQuery")


# =============================================================================
# Cancel
# =============================================================================
def pg_send_cancel[
    RT: Runtime,
](
    mut stream: PgReactorStream, mut reactor: Reactor[RT.Sink], key: PgCancelKey
) raises:
    """Send a CancelRequest for `key` on `stream`, a connection opened for it
    alone (past SSLRequest and TLS when its mode uses them, before any
    StartupMessage). The server
    answers nothing and closes it."""
    var msg = encode_cancel_request(key.pid, key.secret)
    stream.send_all[RT](reactor, Span[UInt8](msg))


def pg_cancel[
    RT: Runtime,
](mut reactor: Reactor[RT.Sink], config: PgConfig, key: PgCancelKey) raises:
    """Cancel the statement running on the session `key` belongs to: open a
    connection to `config`'s server in its TLS mode, send the CancelRequest,
    close it."""
    var stream = pg_reactor_connect[RT](
        reactor, config.host, config.port, config.site()
    )
    pg_send_cancel[RT](stream, reactor, key)
    stream.close()


# =============================================================================
# PgCopyOutOp
# =============================================================================
struct PgCopyOutOp(Movable):
    """A poll-shaped `COPY ... TO STDOUT (FORMAT binary)` on a connection it
    owns. Drive shape:

      start(reactor, copy_sql) -> status
        Send the COPY (simple query), register the connection's fd for
        read-readiness under a fresh op id, and read what is already there.
      poll(reactor) -> status
        When the reactor reports the fd readable (or right after a
        PG_COPY_BATCH was taken), read on.
      take_batch() -> PgCopyBatch
        After PG_COPY_BATCH, and once more after PG_COPY_READY for the last
        rows.
      into_connection() -> PgConnection
        After PG_COPY_READY or PG_COPY_ERR.

    The status is PG_COPY_PENDING (park on `op_id()`), PG_COPY_BATCH,
    PG_COPY_READY or PG_COPY_ERR (`err_text()` says why). After a fatal
    refusal (a malformed or refused COPY, a value the column's type cannot
    hold, a transport failure) the connection is closed; after a server
    error it is at ReadyForQuery and can run its next statement."""

    var _conn: Optional[PgConnection]
    var _frame: PgCopyFrame
    var _op_id: Int64
    var _registered: Bool

    def __init__(
        out self,
        var conn: PgConnection,
        var columns: List[PgCopyColumn],
        batch_rows: Int,
    ):
        """An op over an idle `conn` for a COPY of `columns` (from
        `pg_copy_columns`), in batches of at most `batch_rows` rows."""
        var site = conn.site()
        self._conn = Optional[PgConnection](conn^)
        self._frame = PgCopyFrame(columns^, site^, batch_rows)
        self._op_id = Int64(0)
        self._registered = False

    def op_id(self) -> Int64:
        return self._op_id

    def err_text(self) -> String:
        return self._frame.err_text()

    def cancel_key(self) -> Optional[PgCancelKey]:
        """The session's BackendKeyData, for `pg_cancel`."""
        return self._conn.value().cancel_key()

    def start[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], copy_sql: String) raises -> UInt8:
        self._conn.value().send_simple_query[RT](reactor, copy_sql)
        self._op_id = reactor.alloc_op_id()
        reactor.register_read(self._conn.value().stream_fd(), self._op_id, UInt16(0))
        self._registered = True
        return self.poll[RT](reactor)

    def poll[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink]) raises -> UInt8:
        var st = self._frame.drain()
        var got = True
        while st == PG_COPY_PENDING and got:
            got = self._recv[RT](reactor)
            st = self._frame.drain()
        if st == PG_COPY_READY or st == PG_COPY_ERR:
            if self._registered:
                reactor.deregister(self._op_id)
                self._registered = False
            if self._frame.is_fatal():
                self._conn.value().close()
        return st

    def _recv[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) -> Bool:
        """One non-blocking read into the frame. False when nothing is there
        yet (the frame stays pending) or the connection ended (the frame
        fails)."""
        try:
            var res = self._conn.value().try_recv_chunk[RT](reactor, 16384)
            if res[0] == PG_RECV_DONE:
                self._frame.feed(res[2])
                return True
            if res[0] == PG_RECV_PENDING:
                return False
        except:
            pass
        self._frame.fail_transport()
        return False

    def take_batch(mut self) -> PgCopyBatch:
        return self._frame.take_batch()

    def into_connection(mut self) -> PgConnection:
        """The connection, after PG_COPY_READY or PG_COPY_ERR (closed after a
        fatal refusal). The op must not be driven after this."""
        return self._conn.take()

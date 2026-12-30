# =============================================================================
# mysql_wire/connection.mojo: MysqlConnection, a poll-shaped MySQL client over
# one TCP connection: the v10 handshake, the TLS upgrade, caching_sha2_password
# and COM_QUERY with its text resultset, COM_STMT_PREPARE for a statement's
# columns, and COM_QUIT.
# =============================================================================
#
# POLL-SHAPED. The connection never blocks and never parks: `poll_connect`
# and `poll` do all they can with what the socket holds and return
# MYSQL_WANT_READ or MYSQL_WANT_WRITE when they need the fd (`fd()`) to be
# readable or writable, or the event they reached. The caller decides how to
# wait (a reactor, a worker thread); a test drives the client and an
# in-process fake server in turn on one thread.
#
# THE CONNECT, in order (MySQL source documentation,
# page_protocol_connection_phase and page_caching_sha2_authentication_exchanges):
#   1. The server's greeting (sequence id 0). An ERR packet there is
#      DATABASE_SERVER_ERROR. A protocol version other than 10, or a greeting
#      without CLIENT_PROTOCOL_41, CLIENT_SECURE_CONNECTION or
#      CLIENT_PLUGIN_AUTH, is DATABASE_PROTOCOL_UNSUPPORTED. A greeting without
#      CLIENT_SSL is DATABASE_TLS_REQUIRED: the client never logs in over
#      plaintext. Bytes after the greeting, before TLS, are STORAGE_MALFORMED
#      (nothing the server says in plaintext is read past the greeting).
#   2. The SSLRequest (sequence id 1), then a TLS handshake on the same fd
#      that verifies the server's chain and its name (the location's host):
#      the system's roots, or exactly `trust_pem`'s when it is given. A
#      handshake the transport broke is DATABASE_TRANSPORT; any other failed
#      handshake is DATABASE_TLS_VERIFY_FAILED (s2n reports a certificate it
#      cannot verify as a protocol error, like the other refusals of a
#      handshake).
#   3. HandshakeResponse41 inside TLS, answering for caching_sha2_password with
#      the fast-path scramble of the greeting's nonce.
#   4. The server's answer, until OK:
#        0x01 0x03  fast authentication succeeded; the OK follows.
#        0x01 0x04  full authentication: the client sends the password and a
#                   NUL, which it does only because the connection is TLS (it
#                   never uses the RSA key exchange).
#        0xFE       an auth switch: to caching_sha2_password (a fresh nonce,
#                   answered with its scramble), once; to any other method
#                   (mysql_native_password, mysql_clear_password, ...)
#                   DATABASE_AUTH_METHOD_UNSUPPORTED naming it.
#        0xFF       error 1045 is DATABASE_AUTH_FAILED, any other
#                   DATABASE_SERVER_ERROR.
#
# A QUERY: `start_query(sql)` queues COM_QUERY (sequence id 0); `poll` then
# returns MYSQL_DONE for an OK (no resultset: `affected_rows()`), or
# MYSQL_COLUMNS once the column definitions and their EOF are read
# (`columns()`), then MYSQL_ROW per row (`take_row()`) and MYSQL_DONE at the
# closing EOF. An ERR packet raises DATABASE_SERVER_ERROR and leaves the
# connection idle for the next query. An OK or EOF whose status says more
# results follow raises DATABASE_QUERY_NOT_ONE_RESULT. The client never asks
# for multi-statements, LOCAL INFILE or CLIENT_DEPRECATE_EOF.
#
# A PREPARE: `start_prepare(sql)` queues COM_STMT_PREPARE (sequence id 0);
# `poll` reads COM_STMT_PREPARE_OK, the definitions of the statement's
# parameters and their EOF (when it has any), then the definitions of its
# result columns and their EOF (when it has any), queues COM_STMT_CLOSE for the
# statement (sequence id 0, no answer), and once that is written returns
# MYSQL_DONE with `columns()` holding the result columns (empty when there
# are none). The statement is never executed. An ERR answer is
# DATABASE_SERVER_ERROR and leaves the connection idle, as for a query.
#
# A QUIT: `start_quit` queues COM_QUIT (sequence id 0); `poll` writes it and
# returns MYSQL_DONE; the connection is closed for every later call.
#
# FRAMING. A packet is a 3-byte little-endian length, a sequence id and the
# payload; a payload of 0xFFFFFF bytes or more continues in the next packets,
# down to one shorter than 0xFFFFFF (which may be empty). Every sequence id
# is checked; one out of order, an empty payload, or a payload a reader
# cannot read to its end is STORAGE_MALFORMED.
#
# A FAILED CONNECTION. Every raise leaves the connection broken (poll and
# start_query refuse it after), except a server's ERR answer to a query (in
# place of the column count, a column definition or a row), after which the
# connection is idle again; an ERR cut short breaks it.
#
# SECRETS. The password is passed to each `poll_connect` call, never kept.
# The scramble, the full-path password packet and every sent buffer are wiped
# once written to the TLS session, and the send buffer is wiped too when a
# raise breaks the connection or the connection is dropped. No message holds the password, the user
# name, the server's error text or a row.
#
# Encapsulation: no pointer in any signature; TLS is http_core's s2n layer and
# SHA-256 is crypto's, both behind their own FFI boundaries.
# =============================================================================

from std.builtin.swap import swap

from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.tcp_stream import TcpStream
from crypto.zeroize import zeroize_list
from http_core.tls.ffi import S2N_ERR_T_CLOSED, S2N_ERR_T_IO, s2n_error_get_type
from http_core.tls.s2n_shim import (
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    last_s2n_errno,
)

from mysql_wire.errors import (
    CREDENTIALS_INVALID,
    DATABASE_AUTH_FAILED,
    DATABASE_AUTH_METHOD_UNSUPPORTED,
    DATABASE_LOCATION_REFUSED,
    DATABASE_PROTOCOL_UNSUPPORTED,
    DATABASE_QUERY_NOT_ONE_RESULT,
    DATABASE_SERVER_ERROR,
    DATABASE_TLS_REQUIRED,
    DATABASE_TLS_VERIFY_FAILED,
    DATABASE_TRANSPORT,
    MysqlError,
    MysqlLocation,
    STORAGE_MALFORMED,
    refusal,
    usage_error,
)
from mysql_wire.packets import (
    AuthSwitch,
    CACHING_SHA2_PASSWORD,
    Greeting,
    MAX_PACKET_PAYLOAD,
    MysqlColumn,
    MysqlTextRow,
    ServerError,
    client_capabilities,
    com_query,
    com_quit,
    com_stmt_close,
    com_stmt_prepare,
    eof_status,
    handshake_response,
    is_eof,
    missing_capability,
    more_results,
    offers_tls,
    parse_auth_switch,
    parse_column,
    parse_column_count,
    parse_err,
    parse_greeting,
    parse_ok,
    parse_prepare_ok,
    parse_text_row,
    ssl_request,
)
from mysql_wire.scramble import caching_sha2_scramble


# What `poll_connect` and `poll` return.
comptime MYSQL_WANT_READ: UInt8 = 1
"""Call again once `fd()` is readable."""
comptime MYSQL_WANT_WRITE: UInt8 = 2
"""Call again once `fd()` is writable."""
comptime MYSQL_CONNECTED: UInt8 = 3
"""`poll_connect`: the server accepted the login; the connection is idle."""
comptime MYSQL_COLUMNS: UInt8 = 4
"""`poll`: the resultset's column definitions are read (`columns()`)."""
comptime MYSQL_ROW: UInt8 = 5
"""`poll`: one row is read (`take_row()`)."""
comptime MYSQL_DONE: UInt8 = 6
"""`poll`: the query finished; the connection is idle."""

# Connection states, in the order a connection goes through them.
comptime _NEW: UInt8 = 0
comptime _GREETING: UInt8 = 1
comptime _SSL: UInt8 = 2
comptime _TLS: UInt8 = 3
comptime _AUTH: UInt8 = 4
comptime _IDLE: UInt8 = 5
comptime _HEAD: UInt8 = 6
comptime _COLUMNS: UInt8 = 7
comptime _ROWS: UInt8 = 8
comptime _BROKEN: UInt8 = 9
comptime _PREP_HEAD: UInt8 = 10
comptime _PREP_PARAMS: UInt8 = 11
comptime _PREP_COLUMNS: UInt8 = 12
comptime _CLOSING: UInt8 = 13
comptime _QUITTING: UInt8 = 14

# The error number of "Access denied for user".
comptime _ER_ACCESS_DENIED_ERROR: UInt16 = 1045

comptime _CHUNK: Int = 16384


def _want_of(outcome: UInt8) -> UInt8:
    """The direction a blocked TLS call waits for."""
    if outcome == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return MYSQL_WANT_WRITE
    return MYSQL_WANT_READ


def _has_nul(bytes: Span[UInt8, _]) -> Bool:
    for b in bytes:
        if b == 0:
            return True
    return False


struct MysqlConnection(Movable):
    """One MySQL connection over a connected, non-blocking TCP stream the
    connection owns (dropping it closes the socket).

    `location` names the server (its host is the name the TLS certificate
    must carry) and the database; `user` is the account; `credential` is the
    name of the credential the password came from, used in messages only;
    `trust_pem`, when given, is the only set of roots the server's chain may
    end at (otherwise the system's roots).

    Drive `poll_connect(password)` until it returns MYSQL_CONNECTED, then
    for each query `start_query(sql)` and `poll()` until MYSQL_DONE.
    """

    var _stream: TcpStream
    var _tls_config: Optional[TlsConfig]
    var _tls: Optional[TlsConnection]
    var _location: MysqlLocation
    var _user: String
    var _credential: String
    var _trust_pem: Optional[String]
    var _state: UInt8
    var _at: StaticString
    var _want: UInt8
    var _seq: UInt8
    var _caps: UInt32
    var _nonce: List[UInt8]
    var _switched: Bool
    var _in: List[UInt8]
    var _in_pos: Int
    var _payload: List[UInt8]
    var _out: List[UInt8]
    var _out_pos: Int
    var _columns: List[MysqlColumn]
    var _column_total: Int
    var _statement_id: UInt32
    var _param_total: Int
    var _seen: Int
    var _row: MysqlTextRow
    var _affected: UInt64

    def __init__(
        out self,
        var stream: TcpStream,
        var location: MysqlLocation,
        var user: String,
        var credential: String,
        var trust_pem: Optional[String] = None,
    ):
        self._stream = stream^
        self._tls_config = None
        self._tls = None
        self._location = location^
        self._user = user^
        self._credential = credential^
        self._trust_pem = trust_pem^
        self._state = _NEW
        self._at = StaticString("greeting")
        self._want = MYSQL_WANT_READ
        self._seq = 0
        self._caps = 0
        self._nonce = List[UInt8]()
        self._switched = False
        self._in = List[UInt8]()
        self._in_pos = 0
        self._payload = List[UInt8]()
        self._out = List[UInt8]()
        self._out_pos = 0
        self._columns = List[MysqlColumn]()
        self._column_total = 0
        self._statement_id = 0
        self._param_total = 0
        self._seen = 0
        self._row = MysqlTextRow()
        self._affected = 0

    def __deinit__(deinit self):
        """Wipe a send buffer still holding a credential (a connection
        dropped before its login was written)."""
        var out = self._out^
        zeroize_list(out)

    def fd(self) -> Int32:
        """The socket a MYSQL_WANT_READ or MYSQL_WANT_WRITE waits on."""
        return self._stream.fd()

    # -------------------------------------------------------------------------
    # The connect.
    # -------------------------------------------------------------------------
    def poll_connect(mut self, password: Span[UInt8, _]) raises MysqlError -> UInt8:
        """Advance the connect: MYSQL_WANT_READ, MYSQL_WANT_WRITE, or
        MYSQL_CONNECTED once the server accepted the login. Pass the same
        password on every call. Raises the refusals the module header lists;
        after a raise the connection is broken."""
        if self._state > _AUTH:
            raise usage_error("poll_connect on a connection that is open or broken")
        try:
            return self._poll_connect(password)
        except e:
            self._state = _BROKEN
            self._wipe_out()
            raise e.copy()

    def _poll_connect(mut self, password: Span[UInt8, _]) raises MysqlError -> UInt8:
        while True:
            if self._state == _NEW:
                self._check_names(password)
                self._state = _GREETING
            elif self._state == _GREETING:
                if not self._next_payload():
                    return self._want
                self._on_greeting()
            elif self._state == _SSL:
                if not self._flush():
                    return self._want
                self._start_tls()
            elif self._state == _TLS:
                if not self._handshake():
                    return self._want
                self._send_login(password)
            else:
                if not self._flush():
                    return self._want
                if not self._next_payload():
                    return self._want
                if self._on_auth(password):
                    self._state = _IDLE
                    self._at = StaticString("query")
                    return MYSQL_CONNECTED

    def _check_names(self, password: Span[UInt8, _]) raises MysqlError:
        """A NUL in the user name, the password or the database would end
        the field early in the handshake, so the server would read another
        name than the one given; each is refused before anything is read."""
        if _has_nul(self._user.as_bytes()) or _has_nul(password):
            raise refusal(
                CREDENTIALS_INVALID,
                "connect",
                self._location,
                String("credential=") + self._credential,
            )
        if _has_nul(self._location.database.as_bytes()):
            raise refusal(
                DATABASE_LOCATION_REFUSED, "connect", self._location, String("")
            )

    def _on_greeting(mut self) raises MysqlError:
        var first = self._payload[0]
        if first == 0xFF:
            raise self._server_failure()
        if first != 10:
            raise self._fail(
                DATABASE_PROTOCOL_UNSUPPORTED, String("protocol=") + String(Int(first))
            )
        var greeting: Greeting
        try:
            greeting = parse_greeting(Span(self._payload))
        except:
            raise self._fail(STORAGE_MALFORMED)
        if not offers_tls(greeting.capabilities):
            raise self._fail(DATABASE_TLS_REQUIRED, String("tls=verify-full"))
        var missing = missing_capability(greeting.capabilities)
        if missing.byte_length() > 0:
            raise self._fail(
                DATABASE_PROTOCOL_UNSUPPORTED, String("capability=") + missing
            )
        if self._in_pos != len(self._in):
            raise self._fail(STORAGE_MALFORMED)
        swap(self._nonce, greeting.nonce)
        self._caps = client_capabilities(self._location.database)
        var request = ssl_request(self._caps)
        self._queue(Span(request))
        self._state = _SSL
        self._at = StaticString("ssl_request")

    def _start_tls(mut self) raises MysqlError:
        """A client TLS session on the connection's fd: TLS 1.3 offered,
        verification on (s2n's default), the location's host as the server
        name the certificate must carry."""
        self._at = StaticString("tls")
        try:
            var config = TlsConfig()
            config.set_cipher_preferences(String("default_tls13"))
            if self._trust_pem:
                config.wipe_trust()
                config.add_trust_pem(self._trust_pem.value())
            var conn = TlsConnection.new_client(config)
            conn.bind_fd(self._stream.fd())
            conn.set_server_name(self._location.host)
            self._tls_config = config^
            self._tls = conn^
        except:
            raise self._fail(DATABASE_TLS_VERIFY_FAILED, String("tls=verify-full"))
        self._state = _TLS

    def _handshake(mut self) raises MysqlError -> Bool:
        var outcome = self._tls.value().handshake()
        if outcome == TLS_OUTCOME_DONE:
            return True
        if outcome == TLS_OUTCOME_ERROR:
            var kind = s2n_error_get_type(last_s2n_errno())
            if kind == S2N_ERR_T_IO or kind == S2N_ERR_T_CLOSED:
                raise self._fail(DATABASE_TRANSPORT)
            raise self._fail(DATABASE_TLS_VERIFY_FAILED, String("tls=verify-full"))
        self._want = _want_of(outcome)
        return False

    def _send_login(mut self, password: Span[UInt8, _]):
        var scramble = caching_sha2_scramble(password, Span(self._nonce))
        var payload = handshake_response(
            self._caps, self._user, Span(scramble), self._location.database
        )
        self._queue(Span(payload))
        zeroize_list(scramble)
        zeroize_list(payload)
        self._state = _AUTH
        self._at = StaticString("auth")

    def _on_auth(mut self, password: Span[UInt8, _]) raises MysqlError -> Bool:
        """Read one answer of the server during authentication; True once it
        is the OK."""
        var first = self._payload[0]
        if first == 0x00:
            return True
        if first == 0xFF:
            raise self._server_failure()
        if first == 0xFE:
            self._on_switch(password)
            return False
        if first == 0x01 and len(self._payload) == 2:
            if self._payload[1] == 0x03:
                return False
            if self._payload[1] == 0x04:
                var secret = List[UInt8](capacity=len(password) + 1)
                secret.extend(password)
                secret.append(0)
                self._queue(Span(secret))
                zeroize_list(secret)
                return False
        raise self._fail(STORAGE_MALFORMED)

    def _on_switch(mut self, password: Span[UInt8, _]) raises MysqlError:
        """An auth switch request: answer one to caching_sha2_password with
        the scramble of its nonce; refuse every other method by name, and a
        second switch."""
        if self._switched:
            raise self._fail(STORAGE_MALFORMED)
        self._switched = True
        var request: AuthSwitch
        try:
            request = parse_auth_switch(Span(self._payload))
        except:
            raise self._fail(STORAGE_MALFORMED)
        if request.plugin != String(CACHING_SHA2_PASSWORD):
            raise self._fail(
                DATABASE_AUTH_METHOD_UNSUPPORTED, String("method=") + request.plugin
            )
        if len(request.data) < 20:
            raise self._fail(STORAGE_MALFORMED)
        var scramble = caching_sha2_scramble(password, Span(request.data)[0:20])
        self._queue(Span(scramble))
        zeroize_list(scramble)

    # -------------------------------------------------------------------------
    # A query.
    # -------------------------------------------------------------------------
    def start_query(mut self, sql: String) raises MysqlError:
        """Queue `sql` as a COM_QUERY; drive it with `poll`. The connection
        must be idle (connected, with no query in flight)."""
        if self._state != _IDLE:
            raise usage_error("start_query needs a connected connection with no query in flight")
        self._seq = 0
        var payload = com_query(sql)
        self._queue(Span(payload))
        self._state = _HEAD
        self._at = StaticString("query")

    def poll(mut self) raises MysqlError -> UInt8:
        """Advance the query `start_query` queued: MYSQL_WANT_READ,
        MYSQL_WANT_WRITE, MYSQL_COLUMNS, MYSQL_ROW or MYSQL_DONE. After a
        raise the connection is broken, except for the server's ERR answer,
        after which it is idle."""
        if self._state < _HEAD or self._state == _BROKEN:
            raise usage_error("poll needs a query in flight")
        try:
            if self._state > _BROKEN:
                return self._poll_prepare()
            return self._poll_query()
        except e:
            if self._state != _IDLE:
                self._state = _BROKEN
                self._wipe_out()
            raise e.copy()

    def _poll_query(mut self) raises MysqlError -> UInt8:
        while True:
            if not self._flush():
                return self._want
            if not self._next_payload():
                return self._want
            var first = self._payload[0]
            if self._state == _HEAD:
                if first == 0x00:
                    var ok: Tuple[UInt64, UInt16]
                    try:
                        ok = parse_ok(Span(self._payload))
                    except:
                        raise self._fail(STORAGE_MALFORMED)
                    if more_results(ok[1]):
                        raise self._fail(DATABASE_QUERY_NOT_ONE_RESULT)
                    self._affected = ok[0]
                    self._columns.clear()
                    self._state = _IDLE
                    return MYSQL_DONE
                if first == 0xFF:
                    raise self._query_error()
                try:
                    self._column_total = parse_column_count(Span(self._payload))
                except:
                    raise self._fail(STORAGE_MALFORMED)
                self._columns.clear()
                self._affected = 0
                self._state = _COLUMNS
                self._at = StaticString("column")
            elif self._state == _COLUMNS:
                if first == 0xFF:
                    raise self._query_error()
                if len(self._columns) < self._column_total:
                    try:
                        self._columns.append(parse_column(Span(self._payload)))
                    except:
                        raise self._fail(STORAGE_MALFORMED)
                    continue
                _ = self._read_eof()
                self._at = StaticString("row")
                self._state = _ROWS
                return MYSQL_COLUMNS
            else:
                if is_eof(Span(self._payload)):
                    if more_results(self._read_eof()):
                        raise self._fail(DATABASE_QUERY_NOT_ONE_RESULT)
                    self._state = _IDLE
                    return MYSQL_DONE
                if first == 0xFF:
                    raise self._query_error()
                var data = List[UInt8]()
                swap(data, self._payload)
                try:
                    self._row = parse_text_row(data^, self._column_total)
                except:
                    raise self._fail(STORAGE_MALFORMED)
                return MYSQL_ROW

    # -------------------------------------------------------------------------
    # A prepare, and the quit.
    # -------------------------------------------------------------------------
    def start_prepare(mut self, sql: String) raises MysqlError:
        """Queue `sql` as a COM_STMT_PREPARE; drive it with `poll`, which
        returns MYSQL_DONE with `columns()` holding the statement's result
        columns. The statement is closed, never executed. The connection must
        be idle (connected, with no query in flight)."""
        if self._state != _IDLE:
            raise usage_error("start_prepare needs a connected connection with no query in flight")
        self._seq = 0
        var payload = com_stmt_prepare(sql)
        self._queue(Span(payload))
        self._columns.clear()
        self._affected = 0
        self._state = _PREP_HEAD
        self._at = StaticString("prepare")

    def start_quit(mut self) raises MysqlError:
        """Queue COM_QUIT; `poll` writes it and returns MYSQL_DONE, after
        which the connection is closed for every later call. The connection
        must be idle (connected, with no query in flight)."""
        if self._state != _IDLE:
            raise usage_error("start_quit needs a connected connection with no query in flight")
        self._seq = 0
        var payload = com_quit()
        self._queue(Span(payload))
        self._state = _QUITTING
        self._at = StaticString("quit")

    def _poll_prepare(mut self) raises MysqlError -> UInt8:
        while True:
            if not self._flush():
                return self._want
            if self._state == _CLOSING:
                self._state = _IDLE
                return MYSQL_DONE
            if self._state == _QUITTING:
                self._state = _BROKEN
                return MYSQL_DONE
            if not self._next_payload():
                return self._want
            var first = self._payload[0]
            if self._state == _PREP_HEAD:
                if first == 0xFF:
                    raise self._query_error()
                try:
                    var ok = parse_prepare_ok(Span(self._payload))
                    self._statement_id = ok[0]
                    self._column_total = ok[1]
                    self._param_total = ok[2]
                except:
                    raise self._fail(STORAGE_MALFORMED)
                self._seen = 0
                self._at = StaticString("column")
                self._next_prepare_part()
            else:
                if first == 0xFF:
                    raise self._query_error()
                var total = self._param_total
                if self._state == _PREP_COLUMNS:
                    total = self._column_total
                if self._seen < total:
                    try:
                        var column = parse_column(Span(self._payload))
                        if self._state == _PREP_COLUMNS:
                            self._columns.append(column^)
                    except:
                        raise self._fail(STORAGE_MALFORMED)
                    self._seen += 1
                    continue
                _ = self._read_eof()
                self._seen = 0
                if self._state == _PREP_PARAMS:
                    self._param_total = 0
                self._next_prepare_part()

    def _next_prepare_part(mut self):
        """After PREPARE_OK or a definitions' EOF: the parameters' definitions
        if any are left, else the result columns', else queue the close."""
        if self._param_total > 0:
            self._state = _PREP_PARAMS
        elif self._state != _PREP_COLUMNS and self._column_total > 0:
            self._state = _PREP_COLUMNS
        else:
            self._seq = 0
            var payload = com_stmt_close(self._statement_id)
            self._queue(Span(payload))
            self._state = _CLOSING

    def _read_eof(self) raises MysqlError -> UInt16:
        """The status flags of the EOF packet in `_payload`; anything else is
        STORAGE_MALFORMED."""
        if not is_eof(Span(self._payload)):
            raise self._fail(STORAGE_MALFORMED)
        try:
            return eof_status(Span(self._payload))
        except:
            raise self._fail(STORAGE_MALFORMED)

    def columns(self) -> List[MysqlColumn]:
        """The column definitions of the current resultset (after
        MYSQL_COLUMNS), in order."""
        return self._columns.copy()

    def take_row(mut self) -> MysqlTextRow:
        """The row the last MYSQL_ROW read; a row of no columns after that."""
        var out = MysqlTextRow()
        swap(out, self._row)
        return out^

    def affected_rows(self) -> UInt64:
        """The affected-rows count of the last query answered with OK (0
        after a resultset)."""
        return self._affected

    # -------------------------------------------------------------------------
    # Refusals.
    # -------------------------------------------------------------------------
    def _fail(self, code: StaticString, detail: String = String("")) -> MysqlError:
        """A refusal for the current state: operation `connect` up to the
        login, `query` after; `at=` the packet; `credential=` while
        authenticating."""
        var text = String("at=") + String(self._at)
        if detail.byte_length() > 0:
            text += " " + detail
        if self._state == _AUTH:
            text += String(" credential=") + self._credential
        var operation = StaticString("connect")
        if self._state > _AUTH:
            operation = StaticString("query")
        return refusal(code, operation, self._location, text)

    def _query_error(mut self) -> MysqlError:
        """The server's ERR answer to a query: the connection is idle for the
        next one, since the server ended the command. An ERR cut short is
        STORAGE_MALFORMED and leaves the connection broken."""
        var err = self._server_failure()
        if err.code != String(STORAGE_MALFORMED):
            self._state = _IDLE
        return err^

    def _server_failure(self) -> MysqlError:
        """The ERR packet in `_payload`: DATABASE_AUTH_FAILED for error 1045,
        DATABASE_SERVER_ERROR for any other, with its number and SQLSTATE
        and never its text."""
        var err: ServerError
        try:
            err = parse_err(Span(self._payload))
        except:
            return self._fail(STORAGE_MALFORMED)
        var code = DATABASE_SERVER_ERROR
        if err.number == _ER_ACCESS_DENIED_ERROR:
            code = DATABASE_AUTH_FAILED
        var detail = String("error=") + String(err.number)
        if err.sqlstate.byte_length() > 0:
            detail += String(" sqlstate=") + err.sqlstate
        var out = self._fail(code, detail)
        out.server_error = err.number
        out.sqlstate = err.sqlstate.copy()
        return out^

    # -------------------------------------------------------------------------
    # Framing and the socket.
    # -------------------------------------------------------------------------
    def _queue(mut self, payload: Span[UInt8, _]):
        """Frame `payload` into the send buffer with the next sequence ids,
        splitting it into 0xFFFFFF-byte packets and a shorter last one."""
        var off = 0
        while True:
            var n = min(len(payload) - off, MAX_PACKET_PAYLOAD)
            self._out.append(UInt8(n & 0xFF))
            self._out.append(UInt8((n >> 8) & 0xFF))
            self._out.append(UInt8((n >> 16) & 0xFF))
            self._out.append(self._seq)
            self._seq += 1
            self._out.extend(payload[off : off + n])
            off += n
            if n < MAX_PACKET_PAYLOAD:
                return

    def _next_payload(mut self) raises MysqlError -> Bool:
        """Move the next whole payload into `_payload`, reading the socket
        until one is buffered; False when the socket has no more for now."""
        while True:
            if self._take_payload():
                return True
            if not self._fill():
                return False

    def _take_payload(mut self) raises MysqlError -> Bool:
        var pos = self._in_pos
        while True:
            if len(self._in) - pos < 4:
                return False
            var n = self._packet_length(pos)
            if len(self._in) - pos - 4 < n:
                return False
            pos += 4 + n
            if n < MAX_PACKET_PAYLOAD:
                break
        self._payload.clear()
        pos = self._in_pos
        while True:
            var n = self._packet_length(pos)
            if self._in[pos + 3] != self._seq:
                raise self._fail(STORAGE_MALFORMED)
            self._seq += 1
            self._payload.extend(Span(self._in)[pos + 4 : pos + 4 + n])
            pos += 4 + n
            if n < MAX_PACKET_PAYLOAD:
                break
        self._in_pos = pos
        if len(self._payload) == 0:
            raise self._fail(STORAGE_MALFORMED)
        return True

    def _packet_length(self, pos: Int) -> Int:
        return (
            Int(self._in[pos])
            | (Int(self._in[pos + 1]) << 8)
            | (Int(self._in[pos + 2]) << 16)
        )

    def _fill(mut self) raises MysqlError -> Bool:
        """Read what the socket holds (decrypted once TLS is on) into `_in`,
        first dropping the bytes already framed. False when nothing is there
        yet (`_want` says which way to wait). The peer closing or the socket
        failing is DATABASE_TRANSPORT."""
        if self._in_pos > 0:
            var rest = List[UInt8](capacity=len(self._in) - self._in_pos + _CHUNK)
            rest.extend(Span(self._in)[self._in_pos :])
            self._in = rest^
            self._in_pos = 0
        var scratch = List[UInt8](length=_CHUNK, fill=UInt8(0))
        var got: Int
        if self._tls:
            var r = self._tls.value().recv_into_span(Span(scratch))
            if r[0] == TLS_OUTCOME_ERROR:
                raise self._fail(DATABASE_TRANSPORT)
            if r[0] != TLS_OUTCOME_DONE:
                self._want = _want_of(r[0])
                return False
            got = r[1]
        else:
            var r = try_io_read(self._stream.fd(), Span(scratch))
            if r.is_error():
                raise self._fail(DATABASE_TRANSPORT)
            if r.is_would_block():
                self._want = MYSQL_WANT_READ
                return False
            got = Int(r.value())
        if got == 0:
            raise self._fail(DATABASE_TRANSPORT)
        self._in.extend(Span(scratch)[0:got])
        return True

    def _flush(mut self) raises MysqlError -> Bool:
        """Write the send buffer (encrypted once TLS is on); True when all of
        it is written, then wiped. False when the socket is full (`_want`
        says which way to wait)."""
        while self._out_pos < len(self._out):
            if self._tls:
                var end = min(self._out_pos + _CHUNK, len(self._out))
                var chunk = List[UInt8](capacity=end - self._out_pos)
                chunk.extend(Span(self._out)[self._out_pos : end])
                var r = self._tls.value().send(Span(chunk))
                zeroize_list(chunk)
                if r[0] == TLS_OUTCOME_ERROR:
                    raise self._fail(DATABASE_TRANSPORT)
                self._out_pos += r[1]
                if r[0] != TLS_OUTCOME_DONE:
                    self._want = _want_of(r[0])
                    return False
            else:
                var r = try_io_write(
                    self._stream.fd(), Span(self._out)[self._out_pos :]
                )
                if r.is_error():
                    raise self._fail(DATABASE_TRANSPORT)
                if r.is_would_block():
                    self._want = MYSQL_WANT_WRITE
                    return False
                self._out_pos += Int(r.value())
        self._wipe_out()
        return True

    def _wipe_out(mut self):
        """Wipe and empty the send buffer, which may hold the login's
        scramble or the full path's password."""
        zeroize_list(self._out)
        self._out.clear()
        self._out_pos = 0

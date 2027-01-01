# =============================================================================
# mysql_wire/packets.mojo: the payloads of the MySQL client/server protocol
# this client sends and reads.
# =============================================================================
#
# Every function here works on one payload (the bytes after the 4-byte packet
# header; framing is connection.mojo's). Nothing touches a socket.
#
# Sent: the SSLRequest, HandshakeResponse41, COM_QUERY, COM_STMT_PREPARE,
# COM_STMT_CLOSE and COM_QUIT payloads.
# Read: the v10 greeting, OK, ERR and EOF packets, COM_STMT_PREPARE_OK, a
# column definition (Protocol::ColumnDefinition41) and a text resultset row.
#
# A reader that runs out of bytes, meets a length-encoded integer that cannot
# be one (0xFF, or 0xFB where a NULL is not allowed), or leaves bytes unread
# where a payload must end raises a plain `Error`; the connection reports it as
# STORAGE_MALFORMED naming the packet.
#
# Layouts are those of the MySQL source documentation's protocol pages
# (page_protocol_connection_phase_packets_protocol_handshake_v10,
# page_protocol_connection_phase_packets_protocol_handshake_response,
# page_protocol_basic_ok_packet, page_protocol_basic_err_packet,
# page_protocol_basic_eof_packet,
# page_protocol_com_query_response_text_resultset_column_definition,
# page_protocol_com_query_response_text_resultset_row).
# =============================================================================

# Capability flags (page_protocol_basic_capabilities).
comptime _CLIENT_LONG_PASSWORD: UInt32 = 0x1
comptime _CLIENT_LONG_FLAG: UInt32 = 0x4
comptime _CLIENT_CONNECT_WITH_DB: UInt32 = 0x8
comptime _CLIENT_PROTOCOL_41: UInt32 = 0x200
comptime _CLIENT_SSL: UInt32 = 0x800
comptime _CLIENT_TRANSACTIONS: UInt32 = 0x2000
comptime _CLIENT_SECURE_CONNECTION: UInt32 = 0x8000
comptime _CLIENT_PLUGIN_AUTH: UInt32 = 0x80000

# The status flag an OK or EOF packet sets when another result follows.
comptime _SERVER_MORE_RESULTS_EXISTS: UInt16 = 0x8

# The largest payload one packet carries; a longer one continues in the next.
comptime MAX_PACKET_PAYLOAD: Int = 0xFFFFFF

# The largest packet the client says it accepts (max_packet_size). The client
# reads a payload of any length; this is what the handshake declares.
comptime _MAX_PACKET_SIZE: UInt32 = 0x40000000

# utf8mb4_0900_ai_ci, MySQL 8's default collation: rows come back as UTF-8.
comptime _CHARSET_UTF8MB4: UInt8 = 255

comptime CACHING_SHA2_PASSWORD: StaticString = "caching_sha2_password"
"""The one authentication method this client speaks."""


# -----------------------------------------------------------------------------
# Readers. Each takes the payload and a cursor it advances; each raises when
# the payload is too short.
# -----------------------------------------------------------------------------
def _short() -> Error:
    return Error("short")


def _u8(data: Span[UInt8, _], mut pos: Int) raises -> UInt8:
    if pos >= len(data):
        raise _short()
    var v = data[pos]
    pos += 1
    return v


def _le(data: Span[UInt8, _], mut pos: Int, n: Int) raises -> UInt64:
    """A little-endian unsigned integer of `n` bytes."""
    if pos + n > len(data):
        raise _short()
    var v = UInt64(0)
    for i in range(n):
        v |= UInt64(data[pos + i]) << UInt64(8 * i)
    pos += n
    return v


def _skip(data: Span[UInt8, _], mut pos: Int, n: Int) raises:
    if pos + n > len(data):
        raise _short()
    pos += n


def lenenc_int(data: Span[UInt8, _], mut pos: Int) raises -> UInt64:
    """A length-encoded integer (page_protocol_basic_dt_integers): one byte
    below 0xFB, or 0xFC, 0xFD, 0xFE followed by 2, 3 or 8 bytes. 0xFB (a
    NULL) and 0xFF are not integers and raise."""
    var first = _u8(data, pos)
    if first < 0xFB:
        return UInt64(first)
    if first == 0xFC:
        return _le(data, pos, 2)
    if first == 0xFD:
        return _le(data, pos, 3)
    if first == 0xFE:
        return _le(data, pos, 8)
    raise Error("not a length-encoded integer")


def _lenenc_span_end(data: Span[UInt8, _], mut pos: Int) raises -> Int:
    """Read a length-encoded string's length and return where it ends; `pos`
    is left at its first byte."""
    var n = lenenc_int(data, pos)
    if n > UInt64(len(data) - pos):
        raise _short()
    return pos + Int(n)


def _lenenc_str(data: Span[UInt8, _], mut pos: Int) raises -> String:
    var end = _lenenc_span_end(data, pos)
    var s = String(unsafe_from_utf8=data[pos:end])
    pos = end
    return s^


def _nul_str(data: Span[UInt8, _], mut pos: Int) raises -> String:
    """A NUL-terminated string; raises when there is no NUL."""
    var end = pos
    while end < len(data) and data[end] != 0:
        end += 1
    if end >= len(data):
        raise _short()
    var s = String(unsafe_from_utf8=data[pos:end])
    pos = end + 1
    return s^


def _end(data: Span[UInt8, _], pos: Int) raises:
    """Raise when bytes are left after the last field of a payload."""
    if pos != len(data):
        raise Error("trailing bytes")


# -----------------------------------------------------------------------------
# The greeting (Protocol::HandshakeV10).
# -----------------------------------------------------------------------------
struct Greeting(Movable):
    """What the client keeps of a v10 greeting: the server's capability flags
    and the 20-byte nonce (auth-plugin-data parts 1 and 2, without the
    trailing NUL). The server's version text and default plugin are not
    kept: the client answers with caching_sha2_password whatever the default
    is, and the server switches it if the account uses another method."""

    var capabilities: UInt32
    var nonce: List[UInt8]

    def __init__(out self, capabilities: UInt32, var nonce: List[UInt8]):
        self.capabilities = capabilities
        self.nonce = nonce^


def parse_greeting(data: Span[UInt8, _]) raises -> Greeting:
    """Parse a greeting whose first byte (the protocol version) the caller has
    checked is 10. Every field through auth-plugin-data part 2 is required
    (the layout of MySQL 4.1 and later); part 2 is
    max(13, auth_plugin_data_len - 8) bytes, so parts 1 and 2 hold at least
    21 bytes, and the nonce is their first 20."""
    var pos = 1
    _ = _nul_str(data, pos)  # server version
    _skip(data, pos, 4)  # connection id
    var parts = List[UInt8]()
    for _ in range(8):
        parts.append(_u8(data, pos))
    _skip(data, pos, 1)  # filler
    var caps = UInt32(_le(data, pos, 2))
    _skip(data, pos, 3)  # character set, status flags
    caps |= UInt32(_le(data, pos, 2)) << 16
    var data_len = Int(_u8(data, pos))
    _skip(data, pos, 10)  # reserved
    for _ in range(max(13, data_len - 8)):
        parts.append(_u8(data, pos))
    var nonce = List[UInt8](capacity=20)
    for i in range(20):
        nonce.append(parts[i])
    return Greeting(caps, nonce^)


def missing_capability(capabilities: UInt32) -> String:
    """The name of the first capability the client needs (other than
    CLIENT_SSL, which the caller checks first) that `capabilities` lacks,
    or the empty string."""
    if capabilities & _CLIENT_PROTOCOL_41 == 0:
        return String("CLIENT_PROTOCOL_41")
    if capabilities & _CLIENT_SECURE_CONNECTION == 0:
        return String("CLIENT_SECURE_CONNECTION")
    if capabilities & _CLIENT_PLUGIN_AUTH == 0:
        return String("CLIENT_PLUGIN_AUTH")
    return String("")


def offers_tls(capabilities: UInt32) -> Bool:
    """True when the greeting's capabilities include CLIENT_SSL."""
    return capabilities & _CLIENT_SSL != 0


# -----------------------------------------------------------------------------
# The client's handshake packets.
# -----------------------------------------------------------------------------
def client_capabilities(database: String) -> UInt32:
    """The flags the client sends: 4.1 protocol, TLS, secure connection,
    plugin authentication, long column flags and transactions, and
    CLIENT_CONNECT_WITH_DB when a database is named. Never multi-statements,
    LOCAL INFILE, compression or CLIENT_DEPRECATE_EOF."""
    var caps = (
        _CLIENT_LONG_PASSWORD
        | _CLIENT_LONG_FLAG
        | _CLIENT_PROTOCOL_41
        | _CLIENT_SSL
        | _CLIENT_TRANSACTIONS
        | _CLIENT_SECURE_CONNECTION
        | _CLIENT_PLUGIN_AUTH
    )
    if database.byte_length() > 0:
        caps |= _CLIENT_CONNECT_WITH_DB
    return caps


def _put_le(mut out: List[UInt8], v: UInt64, n: Int):
    for i in range(n):
        out.append(UInt8((v >> UInt64(8 * i)) & 0xFF))


def ssl_request(capabilities: UInt32) -> List[UInt8]:
    """The 32-byte SSLRequest payload: capabilities, max_packet_size, the
    character set and 23 zero bytes."""
    var out = List[UInt8](capacity=32)
    _put_le(out, UInt64(capabilities), 4)
    _put_le(out, UInt64(_MAX_PACKET_SIZE), 4)
    out.append(_CHARSET_UTF8MB4)
    for _ in range(23):
        out.append(0)
    return out^


def handshake_response(
    capabilities: UInt32,
    user: String,
    auth_response: Span[UInt8, _],
    database: String,
) -> List[UInt8]:
    """The HandshakeResponse41 payload: the SSLRequest's 32 bytes, the user
    name and a NUL, the auth response behind a one-byte length, the database
    and a NUL when CLIENT_CONNECT_WITH_DB is set, and the plugin name
    `caching_sha2_password` and a NUL."""
    # One allocation of the full length: the auth response is never left in
    # a buffer a regrowth freed.
    var out = List[UInt8](
        capacity=32
        + user.byte_length()
        + 2
        + len(auth_response)
        + database.byte_length()
        + 1
        + CACHING_SHA2_PASSWORD.byte_length()
        + 1
    )
    out.extend(Span(ssl_request(capabilities)))
    out.extend(user.as_bytes())
    out.append(0)
    out.append(UInt8(len(auth_response)))
    out.extend(auth_response)
    if capabilities & _CLIENT_CONNECT_WITH_DB != 0:
        out.extend(database.as_bytes())
        out.append(0)
    out.extend(CACHING_SHA2_PASSWORD.as_bytes())
    out.append(0)
    return out^


def com_query(sql: String) -> List[UInt8]:
    """The COM_QUERY payload: 0x03 and the statement's bytes."""
    var out = List[UInt8](capacity=sql.byte_length() + 1)
    out.append(0x03)
    out.extend(sql.as_bytes())
    return out^


def com_stmt_prepare(sql: String) -> List[UInt8]:
    """The COM_STMT_PREPARE payload: 0x16 and the statement's bytes."""
    var out = List[UInt8](capacity=sql.byte_length() + 1)
    out.append(0x16)
    out.extend(sql.as_bytes())
    return out^


def com_stmt_close(statement_id: UInt32) -> List[UInt8]:
    """The COM_STMT_CLOSE payload: 0x19 and the statement id (4 bytes,
    little-endian). The server does not answer it."""
    var out = List[UInt8](capacity=5)
    out.append(0x19)
    _put_le(out, UInt64(statement_id), 4)
    return out^


def com_quit() -> List[UInt8]:
    """The COM_QUIT payload: the single byte 0x01. The server does not
    answer it."""
    var out = List[UInt8](capacity=1)
    out.append(0x01)
    return out^


def parse_prepare_ok(data: Span[UInt8, _]) raises -> Tuple[UInt32, Int, Int]:
    """COM_STMT_PREPARE_OK: 0x00, the statement id (4 bytes), the column count
    (2), the parameter count (2), a filler byte and the warning count (2),
    nothing after it. Returns (statement id, columns, params)."""
    var pos = 0
    if _u8(data, pos) != 0x00:
        raise Error("not a prepare ok")
    var statement_id = UInt32(_le(data, pos, 4))
    var columns = Int(_le(data, pos, 2))
    var params = Int(_le(data, pos, 2))
    _skip(data, pos, 3)
    _end(data, pos)
    return (statement_id, columns, params)


# -----------------------------------------------------------------------------
# The auth switch request (Protocol::AuthSwitchRequest).
# -----------------------------------------------------------------------------
@fieldwise_init
struct AuthSwitch(Copyable, Movable):
    """An auth switch request: the method the server asks for and its data
    (for caching_sha2_password, a fresh 20-byte nonce and a NUL)."""

    var plugin: String
    var data: List[UInt8]


def _is_plugin_name(name: Span[UInt8, _]) -> Bool:
    """A method name a message may carry: 1 to 64 bytes of ASCII letters,
    digits and `_`, as every MySQL authentication plugin is named."""
    if len(name) == 0 or len(name) > 64:
        return False
    for b in name:
        var ok = (
            (b >= UInt8(ord("a")) and b <= UInt8(ord("z")))
            or (b >= UInt8(ord("A")) and b <= UInt8(ord("Z")))
            or (b >= UInt8(ord("0")) and b <= UInt8(ord("9")))
            or b == UInt8(ord("_"))
        )
        if not ok:
            return False
    return True


def _is_sqlstate(state: Span[UInt8, _]) -> Bool:
    """Five bytes of ASCII digits and capital letters, as SQLSTATE is."""
    for b in state:
        var ok = (b >= UInt8(ord("0")) and b <= UInt8(ord("9"))) or (
            b >= UInt8(ord("A")) and b <= UInt8(ord("Z"))
        )
        if not ok:
            return False
    return True


def parse_auth_switch(data: Span[UInt8, _]) raises -> AuthSwitch:
    """0xFE, the plugin name and a NUL, then the plugin's data to the end.
    A name that is not 1 to 64 ASCII letters, digits and `_` is refused, so
    a message that names the method carries no other server bytes."""
    var pos = 1
    var start = pos
    var plugin = _nul_str(data, pos)
    if not _is_plugin_name(data[start : pos - 1]):
        raise _short()
    var rest = List[UInt8]()
    rest.extend(data[pos:])
    return AuthSwitch(plugin^, rest^)


# -----------------------------------------------------------------------------
# OK, ERR and EOF.
# -----------------------------------------------------------------------------
struct ServerError(Movable):
    """An ERR packet: the error number and the SQLSTATE (empty when the
    packet has none, as before the 4.1 handshake). The text is not kept."""

    var number: UInt16
    var sqlstate: String

    def __init__(out self, number: UInt16, var sqlstate: String):
        self.number = number
        self.sqlstate = sqlstate^


def parse_err(data: Span[UInt8, _]) raises -> ServerError:
    """An ERR packet: 0xFF, the error number, and `#` with a five-byte
    SQLSTATE when the next byte is `#`; a SQLSTATE that is not five ASCII
    digits and capital letters is refused."""
    var pos = 1
    var number = UInt16(_le(data, pos, 2))
    if pos < len(data) and data[pos] == UInt8(ord("#")):
        if pos + 6 > len(data):
            raise _short()
        if not _is_sqlstate(data[pos + 1 : pos + 6]):
            raise _short()
        var state = String(unsafe_from_utf8=data[pos + 1 : pos + 6])
        return ServerError(number, state^)
    return ServerError(number, String(""))


def parse_ok(data: Span[UInt8, _]) raises -> Tuple[UInt64, UInt16]:
    """An OK packet (0x00): returns (affected rows, status flags). The last
    insert id and the warning count are read and dropped; any info text after
    them is ignored."""
    var pos = 1
    var affected = lenenc_int(data, pos)
    _ = lenenc_int(data, pos)  # last insert id
    var status = UInt16(_le(data, pos, 2))
    _skip(data, pos, 2)  # warnings
    return (affected, status)


def is_eof(data: Span[UInt8, _]) -> Bool:
    """True for an EOF packet: 0xFE and fewer than 9 bytes (a row whose first
    value is 2^24 bytes or longer also starts with 0xFE, but is longer)."""
    return len(data) > 0 and data[0] == 0xFE and len(data) < 9


def eof_status(data: Span[UInt8, _]) raises -> UInt16:
    """The status flags of an EOF packet (0xFE, warnings, status)."""
    var pos = 3
    var status = UInt16(_le(data, pos, 2))
    _end(data, pos)
    return status


def more_results(status: UInt16) -> Bool:
    """True when an OK or EOF packet's status says another result follows."""
    return status & _SERVER_MORE_RESULTS_EXISTS != 0


# -----------------------------------------------------------------------------
# The text resultset: column count, column definitions, rows.
# -----------------------------------------------------------------------------
def parse_column_count(data: Span[UInt8, _]) raises -> Int:
    """The column count that opens a resultset: one length-encoded integer and
    nothing after it."""
    var pos = 0
    var n = lenenc_int(data, pos)
    _end(data, pos)
    return Int(n)


@fieldwise_init
struct MysqlColumn(Copyable, Movable):
    """One column definition (Protocol::ColumnDefinition41): the schema, the
    table and original table, the column name and original name, the
    character set number (63 for binary), the column length, the type byte
    (MYSQL_TYPE_*), the flags (UNSIGNED, BINARY, ...) and the decimals."""

    var schema: String
    var table: String
    var org_table: String
    var name: String
    var org_name: String
    var charset: UInt16
    var length: UInt32
    var type_code: UInt8
    var flags: UInt16
    var decimals: UInt8


def parse_column(data: Span[UInt8, _]) raises -> MysqlColumn:
    """A column definition: six length-encoded strings (catalog, schema,
    table, org_table, name, org_name), the length of the fixed fields (0x0C),
    then charset, length, type, flags, decimals and two filler bytes."""
    var pos = 0
    _ = _lenenc_str(data, pos)  # catalog, always "def"
    var schema = _lenenc_str(data, pos)
    var table = _lenenc_str(data, pos)
    var org_table = _lenenc_str(data, pos)
    var name = _lenenc_str(data, pos)
    var org_name = _lenenc_str(data, pos)
    if lenenc_int(data, pos) != 0x0C:
        raise Error("fixed fields")
    var charset = UInt16(_le(data, pos, 2))
    var length = UInt32(_le(data, pos, 4))
    var type_code = _u8(data, pos)
    var flags = UInt16(_le(data, pos, 2))
    var decimals = _u8(data, pos)
    _skip(data, pos, 2)
    _end(data, pos)
    return MysqlColumn(
        schema^, table^, org_table^, name^, org_name^,
        charset, length, type_code, flags, decimals,
    )


struct MysqlTextRow(Movable):
    """One row of a text resultset. Each value is the text MySQL sends for
    its column (the type fixes the form: digits, `YYYY-MM-DD`, ...) or NULL.
    The row owns its packet's bytes; `value` borrows from them."""

    var _data: List[UInt8]
    var _starts: List[Int]
    var _ends: List[Int]
    var _nulls: List[Bool]

    def __init__(out self):
        """A row of no columns."""
        self._data = List[UInt8]()
        self._starts = List[Int]()
        self._ends = List[Int]()
        self._nulls = List[Bool]()

    def column_count(self) -> Int:
        """The number of values in the row."""
        return len(self._nulls)

    def is_null(self, i: Int) -> Bool:
        """True when value `i` (0 <= i < column_count()) is NULL."""
        return self._nulls[i]

    def value(self, i: Int) -> Span[UInt8, type_of(Span(self._data)).origin]:
        """The bytes of value `i` (0 <= i < column_count()); empty for a
        NULL, which `is_null` tells apart from an empty string."""
        return Span(self._data)[self._starts[i] : self._ends[i]]

    def text(self, i: Int) -> String:
        """Value `i` as a String (a copy; the bytes are not checked to be
        UTF-8, which a binary column's need not be)."""
        return String(unsafe_from_utf8=self.value(i))


def parse_text_row(var data: List[UInt8], columns: Int) raises -> MysqlTextRow:
    """A text resultset row of `columns` values: each 0xFB (NULL) or a
    length-encoded string, and nothing after the last."""
    var row = MysqlTextRow()
    var pos = 0
    for _ in range(columns):
        if pos < len(data) and data[pos] == 0xFB:
            pos += 1
            row._starts.append(0)
            row._ends.append(0)
            row._nulls.append(True)
            continue
        var end = _lenenc_span_end(Span(data), pos)
        row._starts.append(pos)
        row._ends.append(end)
        row._nulls.append(False)
        pos = end
    _end(Span(data), pos)
    row._data = data^
    return row^

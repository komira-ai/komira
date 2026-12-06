# =============================================================================
# mysql_wire/errors.mojo: MysqlError, the codes the client raises, and the
# location a message names.
# =============================================================================
#
# Every refusal is a `MysqlError` whose `code` is one of the database source's
# codes (docs/design/database_source.md, "Errors"), or the empty string for a
# call made out of order. Its message follows that design's grammar:
#
#   <CODE>: <operation> mysql://<host>:<port>/<database> [key=value ...]
#
# where the operation is `connect` or `query`. The keys, in this order when
# present: `at=` (the packet the client was reading or writing), `protocol=`,
# `capability=`, `method=`, `error=` (the server's error number), `sqlstate=`,
# `tls=verify-full`, `credential=` (the credential's name, never its value).
# A message never holds a password, a user name, the server's own error text
# or a row: the server's text can quote values.
# =============================================================================

comptime DATABASE_AUTH_FAILED: StaticString = "DATABASE_AUTH_FAILED"
"""The server refused the login (MySQL error 1045)."""

comptime DATABASE_AUTH_METHOD_UNSUPPORTED: StaticString = "DATABASE_AUTH_METHOD_UNSUPPORTED"
"""The server asked for an authentication method other than
caching_sha2_password (mysql_native_password, mysql_clear_password and every
other plugin)."""

comptime DATABASE_PROTOCOL_UNSUPPORTED: StaticString = "DATABASE_PROTOCOL_UNSUPPORTED"
"""A protocol version other than 10, or a capability the client needs that the
server lacks."""

comptime DATABASE_QUERY_NOT_ONE_RESULT: StaticString = "DATABASE_QUERY_NOT_ONE_RESULT"
"""The server said more results follow the first."""

comptime DATABASE_SERVER_ERROR: StaticString = "DATABASE_SERVER_ERROR"
"""Any other error packet; the message carries its number and SQLSTATE."""

comptime DATABASE_TLS_REQUIRED: StaticString = "DATABASE_TLS_REQUIRED"
"""The server does not offer TLS (no CLIENT_SSL in its greeting)."""

comptime DATABASE_TLS_VERIFY_FAILED: StaticString = "DATABASE_TLS_VERIFY_FAILED"
"""The TLS handshake failed for a reason other than the transport: the
server's certificate did not verify against the trusted roots and the host
name, or the server refused the client's TLS parameters."""

comptime DATABASE_TRANSPORT: StaticString = "DATABASE_TRANSPORT"
"""The socket failed or the server closed the connection mid-exchange."""

comptime CREDENTIALS_INVALID: StaticString = "CREDENTIALS_INVALID"
"""The user name or the password holds a NUL byte, which the handshake cannot
carry."""

comptime DATABASE_LOCATION_REFUSED: StaticString = "DATABASE_LOCATION_REFUSED"
"""The database name holds a NUL byte, which the handshake cannot carry."""

comptime STORAGE_MALFORMED: StaticString = "STORAGE_MALFORMED"
"""Bytes the client cannot frame: a short or overlong packet, a sequence id
out of order, a length that runs past its packet."""


@fieldwise_init
struct MysqlLocation(Copyable, Movable, Writable):
    """Where a connection goes: the host the TLS certificate must name, the
    port and the database. It writes `mysql://<host>:<port>/<database>`, with
    an IPv6 literal in brackets, and holds no credential."""

    var host: String
    var port: UInt16
    var database: String

    def write_to(self, mut writer: Some[Writer]):
        writer.write("mysql://")
        if ":" in self.host:
            writer.write("[", self.host, "]")
        else:
            writer.write(self.host)
        writer.write(":", self.port, "/", self.database)


struct MysqlError(Copyable, Movable, Writable):
    """Why the client refused or failed: `code` (one of this module's
    constants, empty for a call made out of order), the full `message`, and
    for an error packet from the server its number (`server_error`) and
    SQLSTATE (`sqlstate`, empty when the server sent none). It writes the
    message."""

    var code: String
    var message: String
    var server_error: Optional[UInt16]
    var sqlstate: String

    def __init__(
        out self,
        code: StaticString,
        var message: String,
        server_error: Optional[UInt16] = None,
        var sqlstate: String = String(""),
    ):
        self.code = String(code)
        self.message = message^
        self.server_error = server_error
        self.sqlstate = sqlstate^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def refusal(
    code: StaticString,
    operation: StaticString,
    location: MysqlLocation,
    detail: String,
) -> MysqlError:
    """A `MysqlError` whose message is `<code>: <operation> <location>`, then
    ` <detail>` when `detail` is not empty."""
    var text = String(code) + ": " + String(operation) + " " + String(location)
    if detail.byte_length() > 0:
        text += " " + detail
    return MysqlError(code, text^)


def usage_error(what: StaticString) -> MysqlError:
    """A call made out of order (no code): `mysql_wire: <what>`."""
    return MysqlError(StaticString(""), String("mysql_wire: ") + String(what))

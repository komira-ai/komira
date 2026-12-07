# =============================================================================
# db_postgres/wire/pg_config.mojo — PgConfig, the TLS mode, refusal messages
# =============================================================================
#
# `PgConfig` is what a connection needs: where (host, port, database), who
# (user, password) and how (`tls`, verify-full unless the caller says
# `require`).
#
# `PgTlsMode` is libpq's `sslmode`, cut to the two values komira reads:
# `verify-full` (the default: encrypt, check the chain and the host name) and
# `require` (encrypt without checking). Plaintext is not a mode: a server
# that refuses TLS is refused.
#
# `PgSite` is where a connection goes and how, and builds every named refusal
# this package raises, in the database design's message grammar:
#
#   <CODE>: <operation> postgres://<host>:<port>/<database> [column=<c>]
#           [sqlstate=<s>] [tls=require][: <reason>]
#
# A message `PgSite` builds never holds a user name, a password, a server's
# own error text or a value read from a row. (The older query and startup
# paths of `PgConnection` still raise `PgError[...]` with the server's text.) `tls=require` appears in every message of a
# `require` connection, so a reader of the message knows the server's
# certificate was not checked.
# =============================================================================

# The named error codes this package raises (docs/design/database_source.md,
# "Errors").
comptime DATABASE_AUTH_METHOD_UNSUPPORTED = "DATABASE_AUTH_METHOD_UNSUPPORTED"
comptime DATABASE_PROTOCOL_UNSUPPORTED = "DATABASE_PROTOCOL_UNSUPPORTED"
comptime DATABASE_SERVER_ERROR = "DATABASE_SERVER_ERROR"
comptime DATABASE_TLS_REQUIRED = "DATABASE_TLS_REQUIRED"
comptime DATABASE_TLS_VERIFY_FAILED = "DATABASE_TLS_VERIFY_FAILED"
comptime DATABASE_TRANSPORT = "DATABASE_TRANSPORT"
comptime DATABASE_TYPE_UNSUPPORTED = "DATABASE_TYPE_UNSUPPORTED"
comptime DATABASE_VALUE_UNREPRESENTABLE = "DATABASE_VALUE_UNREPRESENTABLE"
comptime STORAGE_MALFORMED = "STORAGE_MALFORMED"


struct PgTlsMode(Copyable, Movable):
    """How a connection uses TLS: `verify-full` or `require`."""

    var _verify: Bool

    def __init__(out self, *, verify: Bool):
        self._verify = verify

    @staticmethod
    def verify_full() -> PgTlsMode:
        """Encrypt, and check the server's certificate chain and host name."""
        return PgTlsMode(verify=True)

    @staticmethod
    def require() -> PgTlsMode:
        """Encrypt without checking the server's certificate."""
        return PgTlsMode(verify=False)

    def verifies(self) -> Bool:
        return self._verify

    def name(self) -> String:
        """libpq's `sslmode` value for this mode."""
        if self._verify:
            return String("verify-full")
        return String("require")


struct PgSite(Copyable, Movable):
    """Where a connection goes (`postgres://<host>:<port>/<database>`) and its
    TLS mode; builds the messages of the refusals raised on it."""

    var location: String
    var tls: PgTlsMode

    def __init__(out self, var location: String, tls: PgTlsMode):
        self.location = location^
        self.tls = tls.copy()

    @staticmethod
    def of(host: String, port: UInt16, database: String, tls: PgTlsMode) -> PgSite:
        return PgSite(
            String("postgres://")
            + host
            + ":"
            + String(Int(port))
            + "/"
            + database,
            tls,
        )

    def message(
        self,
        code: String,
        operation: String,
        fields: String = "",
        reason: String = "",
    ) -> String:
        """`<code>: <operation> <location>[ <fields>][ tls=require][: <reason>]`.
        `fields` is the grammar's `column=` and `sqlstate=` part, in that
        order."""
        var s = code + ": " + operation + " " + self.location
        if len(fields.as_bytes()) > 0:
            s += " " + fields
        if not self.tls.verifies():
            s += " tls=require"
        if len(reason.as_bytes()) > 0:
            s += ": " + reason
        return s^


struct PgConfig(Movable, Copyable):
    """Connection parameters. `tls` defaults to verify-full: the server's
    certificate chain is checked against the trust store and its host name
    against `host`. A caller that must reach a server with a certificate it
    cannot check sets `tls = PgTlsMode.require()`."""

    var host: String  # IP literal or DNS name
    var port: UInt16
    var user: String
    var password: String
    var database: String
    var tls: PgTlsMode

    def __init__(
        out self,
        var host: String,
        port: UInt16,
        var user: String,
        var password: String,
        var database: String,
    ):
        self.host = host^
        self.port = port
        self.user = user^
        self.password = password^
        self.database = database^
        self.tls = PgTlsMode.verify_full()

    def site(self) -> PgSite:
        """Where this configuration connects, for messages: no user and no
        password."""
        return PgSite.of(self.host, self.port, self.database, self.tls)


struct PgCancelKey(Copyable, Movable):
    """The BackendKeyData a server sends at startup: its process id and the
    secret a CancelRequest for that process must carry. The secret is not a
    password, but it lets anyone holding it cancel the session's statements,
    so no message holds it."""

    var pid: Int32
    var secret: List[UInt8]

    def __init__(out self, pid: Int32, var secret: List[UInt8]):
        self.pid = pid
        self.secret = secret^

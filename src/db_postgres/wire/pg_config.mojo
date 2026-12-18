# =============================================================================
# db_postgres/wire/pg_config.mojo — PgConfig, the TLS mode, refusal messages
# =============================================================================
#
# `PgConfig` is what a connection needs: where (host, port, database), who
# (user, password), how (`tls`, verify-full unless the caller says
# otherwise) and the session's own settings (`session`).
#
# `PgTlsMode` is libpq's `sslmode`, cut to five values: `verify-full` (the
# default: encrypt, check the chain and the host name), `verify-ca` (encrypt,
# check the chain, not the name), `require` (encrypt without checking),
# `prefer` (encrypt without checking when the server answers SSLRequest with
# `S`, plaintext when it answers `N`) and `disable` (plaintext: no SSLRequest
# is sent). A `verify` mode checks the chain against the platform's trust
# store, or against the PEM file of root certificates it names (`verify-ca`
# always names one). Under `verify-full`, `verify-ca` and `require` a server
# that refuses TLS is refused.
#
# `PgSessionOptions` are what a session is opened with: `application_name`
# and `search_path` go in the StartupMessage; `statement_timeout`,
# `lock_timeout` and the `synchronous_commit` check run once the session is
# authenticated (pg_session.mojo).
#
# `PgSite` is where a connection goes and how, and builds every named refusal
# this package raises, in the database design's message grammar:
#
#   <CODE>: <operation> postgres://<host>:<port>/<database> [column=<c>]
#           [sqlstate=<s>] [tls=<mode>][: <reason>]
#
# A message `PgSite` builds never holds a user name, a password, a server's
# own error text or a value read from a row. (The older query and startup
# paths of `PgConnection` still raise `PgError[...]` with the server's text.)
# `tls=<mode>` (`require`, `prefer` or `disable`) appears in every message of
# a connection whose mode does not check the server's certificate, so a
# reader of the message knows the certificate was not checked, or that the
# session may not be encrypted.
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


comptime _TLS_REQUIRE: UInt8 = 0
comptime _TLS_VERIFY_CA: UInt8 = 1
comptime _TLS_VERIFY_FULL: UInt8 = 2
comptime _TLS_PREFER: UInt8 = 3
comptime _TLS_DISABLE: UInt8 = 4


struct PgTlsMode(Copyable, Movable):
    """How a connection uses TLS: `verify-full`, `verify-ca`, `require`,
    `prefer` or `disable`, and the PEM file of root certificates a `verify`
    mode trusts (none: the platform's trust store)."""

    var _level: UInt8
    var _root_file: Optional[String]

    def __init__(out self, *, verify: Bool):
        """`verify-full` against the platform's trust store, or `require`."""
        self._level = _TLS_VERIFY_FULL if verify else _TLS_REQUIRE
        self._root_file = Optional[String]()

    @staticmethod
    def verify_full() -> PgTlsMode:
        """Encrypt, and check the server's certificate chain against the
        platform's trust store and its host name."""
        return PgTlsMode(verify=True)

    @staticmethod
    def verify_full(var root_file: String) -> PgTlsMode:
        """Encrypt, and check the server's certificate chain against the root
        certificates of the PEM file `root_file` (and no other) and its host
        name."""
        return _with_root(_TLS_VERIFY_FULL, root_file^)

    @staticmethod
    def verify_ca(var root_file: String) -> PgTlsMode:
        """Encrypt, and check the server's certificate chain against the root
        certificates of the PEM file `root_file` (and no other). The host name
        in the certificate is not checked."""
        return _with_root(_TLS_VERIFY_CA, root_file^)

    @staticmethod
    def require() -> PgTlsMode:
        """Encrypt without checking the server's certificate."""
        return PgTlsMode(verify=False)

    @staticmethod
    def prefer() -> PgTlsMode:
        """Encrypt without checking the server's certificate when the server
        answers SSLRequest with `S`; go on in plaintext when it answers `N`
        (it does not do TLS). A handshake that fails after `S` is not
        retried in plaintext."""
        var mode = PgTlsMode(verify=False)
        mode._level = _TLS_PREFER
        return mode^

    @staticmethod
    def disable() -> PgTlsMode:
        """Plaintext: no SSLRequest is sent, and the session's bytes,
        the SCRAM exchange included, cross the network unencrypted."""
        var mode = PgTlsMode(verify=False)
        mode._level = _TLS_DISABLE
        return mode^

    def verifies(self) -> Bool:
        """Whether the server's certificate chain is checked (`verify-ca`,
        `verify-full`)."""
        return self._level == _TLS_VERIFY_CA or self._level == _TLS_VERIFY_FULL

    def asks_for_tls(self) -> Bool:
        """Whether the connection sends SSLRequest (every mode but
        `disable`)."""
        return self._level != _TLS_DISABLE

    def takes_plaintext(self) -> Bool:
        """Whether a session may run in plaintext: under `disable` always,
        under `prefer` when the server answers SSLRequest with `N`."""
        return self._level == _TLS_PREFER or self._level == _TLS_DISABLE

    def checks_host_name(self) -> Bool:
        """Whether the certificate must name the host (`verify-full`)."""
        return self._level == _TLS_VERIFY_FULL

    def root_file(self) -> Optional[String]:
        """The PEM file of the root certificates a `verify` mode trusts; none
        for the platform's trust store (and for `require`)."""
        return self._root_file.copy()

    def name(self) -> String:
        """libpq's `sslmode` value for this mode."""
        if self._level == _TLS_VERIFY_FULL:
            return String("verify-full")
        if self._level == _TLS_VERIFY_CA:
            return String("verify-ca")
        if self._level == _TLS_PREFER:
            return String("prefer")
        if self._level == _TLS_DISABLE:
            return String("disable")
        return String("require")


def _with_root(level: UInt8, var root_file: String) -> PgTlsMode:
    """A `verify` mode at `level` that trusts the roots of `root_file`."""
    var mode = PgTlsMode(verify=True)
    mode._level = level
    mode._root_file = Optional[String](root_file^)
    return mode^


struct PgSessionOptions(Copyable, Movable):
    """What a session is opened with. Each is unset by default, and an unset
    one leaves the server's own setting.

    - `application_name`, `search_path`: StartupMessage parameters.
    - `statement_timeout_ms`, `lock_timeout_ms`: the server's
      `statement_timeout` and `lock_timeout`, in milliseconds, set on the
      session once it is authenticated (0 is no limit, as the server takes
      it). A statement past one fails with SQLSTATE 57014 or 55P03.
    - `require_synchronous_commit`: refuse a session whose
      `synchronous_commit` is not `on` or `remote_apply`, so a commit the
      server acknowledges has been flushed."""

    var application_name: Optional[String]
    var search_path: Optional[String]
    var statement_timeout_ms: Optional[UInt32]
    var lock_timeout_ms: Optional[UInt32]
    var require_synchronous_commit: Bool

    def __init__(out self):
        self.application_name = Optional[String]()
        self.search_path = Optional[String]()
        self.statement_timeout_ms = Optional[UInt32]()
        self.lock_timeout_ms = Optional[UInt32]()
        self.require_synchronous_commit = False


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
        """`<code>: <operation> <location>[ <fields>][ tls=<mode>][: <reason>]`.
        `fields` is the grammar's `column=` and `sqlstate=` part, in that
        order; `tls=<mode>` names a mode that does not check the server's
        certificate (`require`, `prefer`, `disable`)."""
        var s = code + ": " + operation + " " + self.location
        if len(fields.as_bytes()) > 0:
            s += " " + fields
        if not self.tls.verifies():
            s += " tls=" + self.tls.name()
        if len(reason.as_bytes()) > 0:
            s += ": " + reason
        return s^


struct PgConfig(Movable, Copyable):
    """Connection parameters. `tls` defaults to verify-full: the server's
    certificate chain is checked against the trust store and its host name
    against `host`. A caller that trusts its own root certificates sets
    `tls = PgTlsMode.verify_full(root_file)` or `PgTlsMode.verify_ca(...)`; one
    that must reach a server with a certificate it cannot check sets
    `tls = PgTlsMode.require()`; one that reaches a server without TLS sets
    `PgTlsMode.prefer()` or `PgTlsMode.disable()`. `session` is what the
    session is opened with, none of it by default."""

    var host: String  # IP literal or DNS name
    var port: UInt16
    var user: String
    var password: String
    var database: String
    var tls: PgTlsMode
    var session: PgSessionOptions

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
        self.session = PgSessionOptions()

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

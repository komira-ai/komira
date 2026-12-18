# =============================================================================
# db_location — the check of a database server location.
# =============================================================================

from db_source.db_codes import DATABASE_LOCATION_REFUSED

comptime _TLS_VERIFY_FULL = "verify-full"
comptime _TLS_REQUIRE = "require"


def check_server_location(
    kind: String, host: String, port: Int64, database: String, tls: String
) raises:
    """Refuse a server location that komira will not put in a connection.

    The checks run in the order host, port, database, tls, and the first
    failure is raised. No message holds the value that was refused.

    Args:
        kind: The scan kind being decoded, named in the message.
        host: The server's host name or address.
        port: The server's TCP port.
        database: The database name.
        tls: The transport security mode.

    Raises:
        DATABASE_LOCATION_REFUSED: `host` or `database` is empty, holds one of
            `@`, `/`, `?`, `#`, `=` or a space, or starts with a URL scheme
            (a letter, then letters, digits, `+`, `.` or `-`, then the only
            `:` of the value: an IPv6 address holds two or more);
            `port` is outside 1 to 65535; `tls` is neither `verify-full` nor
            `require`.
    """
    _check_name(kind, "host", host, "a host")
    if port < 1 or port > 65535:
        raise _refused(
            kind,
            String("the param 'port' is ")
            + String(port)
            + String(", outside 1 to 65535"),
        )
    _check_name(kind, "database", database, "a database name")
    if tls != _TLS_VERIFY_FULL and tls != _TLS_REQUIRE:
        raise _refused(
            kind, String("the param 'tls' is neither 'verify-full' nor 'require'")
        )


def _refused(kind: String, reason: String) -> Error:
    return Error(
        String(DATABASE_LOCATION_REFUSED)
        + String(": decode ")
        + kind
        + String(": ")
        + reason
    )


def _check_name(kind: String, param: String, value: String, what: String) raises:
    var prefix = String("the param '") + param + String("'")
    if value == String(""):
        raise _refused(kind, prefix + String(" is empty"))
    for c in value.codepoint_slices():
        if c == " ":
            raise _refused(
                kind,
                prefix
                + String(" holds a space, which komira refuses in ")
                + what,
            )
        if c == "@" or c == "/" or c == "?" or c == "#" or c == "=":
            raise _refused(
                kind,
                prefix
                + String(" holds '")
                + String(c)
                + String("', which komira refuses in ")
                + what,
            )
    if _starts_with_scheme(value):
        raise _refused(
            kind,
            prefix
            + String(" starts with a URL scheme, which komira refuses in ")
            + what,
        )


def _starts_with_scheme(value: String) -> Bool:
    """An ASCII letter, then letters, digits, `+`, `.` or `-`, then `:`, in a
    value that holds no other `:`. A value with two or more is an IPv6 address
    (`fd00::1`, `abcd:0:0:0:0:0:0:1`), which may start with a hex letter."""
    var bytes = value.as_bytes()
    var colons = 0
    for i in range(len(bytes)):
        if Int(bytes[i]) == 58:
            colons += 1
    if colons > 1:
        return False
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        var letter = (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
        if i == 0:
            if not letter:
                return False
            continue
        if b == 58:
            return True
        var digit = b >= 48 and b <= 57
        if not (letter or digit or b == 43 or b == 46 or b == 45):
            return False
    return False

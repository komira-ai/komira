# =============================================================================
# postgres_errors — what a Postgres scan raises, without a server's text.
# =============================================================================
#
# The wire client raises two kinds of text. Its own refusals are built by
# `PgSite.message` and are already named, in the database design's grammar
# (`<CODE>: <operation> <location> [column=<c>] [sqlstate=<s>] [tls=require]
# [: <reason>]`): they hold no user, password or server text and pass through.
# The startup and login paths still raise `PgError[...]` strings, which hold
# the server's own message, and SCRAM failures hold what the exchange saw.
# `pg_remap_error` turns each of those into a named refusal that holds neither:
#
#   PgError[<severity> 28P01 | 28000]  DATABASE_AUTH_FAILED  sqlstate=<s>
#   any other PgError[<severity> <s>]   DATABASE_SERVER_ERROR sqlstate=<s>
#   SCRAM: ...                          DATABASE_AUTH_FAILED
#   anything else                       DATABASE_TRANSPORT
#
# A message about the login (an auth failure, or the refusal of an MD5 or
# cleartext request) ends ` credential=<name>`, so a reader sees which
# credential was refused; the name is not a secret.
# =============================================================================

from db_postgres.wire.pg_config import PgSite
from db_source import (
    DATABASE_AUTH_FAILED,
    DATABASE_AUTH_METHOD_UNSUPPORTED,
    DATABASE_SERVER_ERROR,
    DATABASE_TRANSPORT,
)

comptime _STORAGE_MALFORMED = "STORAGE_MALFORMED"


def pg_sqlstate_of(text: String) -> String:
    """The SQLSTATE a refusal names: the one of a `PgError[<severity>
    <sqlstate>]` string, or the `sqlstate=<s>` field of a named message; ""
    when the text names none."""
    if text.startswith("PgError["):
        var close = text.find("]").or_else(-1)
        var open_end = String("PgError[").byte_length()
        if close > open_end:
            var inside = String(StringSlice(unsafe_from_utf8=text.as_bytes()[open_end:close]))
            var space = inside.find(" ").or_else(-1)
            if space >= 0:
                return String(
                    StringSlice(
                        unsafe_from_utf8=inside.as_bytes()[space + 1 : len(inside.as_bytes())]
                    )
                )
        return String("")
    var field = String("sqlstate=")
    var at = text.find(field).or_else(-1)
    if at < 0:
        return String("")
    var start = at + field.byte_length()
    var b = text.as_bytes()
    var end = start
    while end < len(b) and b[end] != UInt8(ord(" ")):
        end += 1
    return String(StringSlice(unsafe_from_utf8=b[start:end]))


def _login_refused(
    site: PgSite, operation: String, fields: String, credential: String
) -> Error:
    return Error(
        site.message(DATABASE_AUTH_FAILED, operation, fields)
        + String(" credential=")
        + credential
    )


def pg_remap_error(
    text: String, site: PgSite, operation: String, credential: String
) -> Error:
    """The named refusal for `text`, a failure of `operation` on `site`'s
    connection under the credential `credential`. See the file header."""
    if text.startswith("DATABASE_") or text.startswith(_STORAGE_MALFORMED):
        if text.startswith(DATABASE_AUTH_METHOD_UNSUPPORTED):
            return Error(text + String(" credential=") + credential)
        return Error(text)
    var sqlstate = pg_sqlstate_of(text)
    if sqlstate == String("28P01") or sqlstate == String("28000"):
        return _login_refused(
            site, operation, String("sqlstate=") + sqlstate, credential
        )
    if len(sqlstate.as_bytes()) > 0:
        return Error(
            site.message(
                DATABASE_SERVER_ERROR, operation, String("sqlstate=") + sqlstate
            )
        )
    if text.startswith("SCRAM:"):
        return _login_refused(site, operation, String(""), credential)
    return Error(site.message(DATABASE_TRANSPORT, operation))

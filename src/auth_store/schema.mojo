# =============================================================================
# auth_store/schema.mojo -- the auth stores' tables, as every backend sees them.
# =============================================================================
#
# The stores write only through the backend-neutral `db.Database`
# operations. migrations.mojo creates these tables on a SQL backend. Times
# are BIGINT microseconds since the epoch, given by the caller.
#
#   session          id UUID key, user_id UUID, token_hash TEXT (unique: the
#                    SHA-256 hex of the bearer, never the bearer), created_at,
#                    expires_at and last_seen_at BIGINT, revoked BIGINT (0 for
#                    a live session, 1 once revoked), version BIGINT
#   user_credential  user_id UUID key, email TEXT (unique, as given),
#                    password_hash TEXT (the `password` package's stored form,
#                    never the password), created_at and updated_at BIGINT
#
# `revoked` is an integer, not a boolean, so the same value reads back the
# same on every backend.
# =============================================================================

comptime SESSIONS: StaticString = "session"
comptime CREDENTIALS: StaticString = "user_credential"


def _strs(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def session_cols() -> List[String]:
    return _strs(
        "id",
        "user_id",
        "token_hash",
        "created_at",
        "expires_at",
        "last_seen_at",
        "revoked",
        "version",
    )


def credential_cols() -> List[String]:
    return _strs("user_id", "email", "password_hash", "created_at", "updated_at")


def auth_store_tables() -> List[String]:
    """The tables the migration chain creates, sorted by name."""
    return _strs(SESSIONS, CREDENTIALS)

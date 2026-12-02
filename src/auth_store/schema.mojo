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
#   api_key          id UUID key, user_id UUID (the principal), key_hash TEXT
#                    (unique: the SHA-256 hex of the whole `ak_` key, never
#                    the key), org UUID, scope UUID (the nil UUID for no
#                    scope), capability_mask BIGINT, prefix TEXT (`ak_` and 8
#                    hex characters), label TEXT, created_at and expires_at
#                    BIGINT, revoked BIGINT (0 live, 1 revoked), version
#                    BIGINT
#   user_2fa         (user_id, org) key, secret_b32 TEXT (the TOTP secret),
#                    enabled BIGINT (0 pending, 1 confirmed), recovery_hashes
#                    TEXT (a JSON array of the SHA-256 hex of each unused
#                    recovery code, never a code), created_at and
#                    confirmed_at BIGINT (0 while pending), version BIGINT
#   session_org_elevation
#                    (session_id, org) key, elevated_at and expires_at BIGINT,
#                    version BIGINT
#   org_session_policy
#                    org UUID key, idle_timeout_s and absolute_timeout_s
#                    BIGINT (seconds, 0 for no ceiling), enforce_2fa BIGINT
#                    (0 off, 1 on), updated_at BIGINT, version BIGINT
#
# `revoked`, `enabled` and `enforce_2fa` are integers, not booleans, so the
# same value reads back the same on every backend. An API key's scope is a
# nil UUID rather than NULL when empty, so a write or a backend that drops a
# field can never turn into a key with less narrowing: a missing field fails
# the read instead.
# =============================================================================

comptime SESSIONS: StaticString = "session"
comptime CREDENTIALS: StaticString = "user_credential"
comptime API_KEYS: StaticString = "api_key"
comptime SECOND_FACTORS: StaticString = "user_2fa"
comptime ELEVATIONS: StaticString = "session_org_elevation"
comptime SESSION_POLICIES: StaticString = "org_session_policy"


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


def api_key_cols() -> List[String]:
    """Every column of an API key, as a mint writes it."""
    return _strs(
        "id",
        "user_id",
        "key_hash",
        "org",
        "scope",
        "capability_mask",
        "prefix",
        "label",
        "created_at",
        "expires_at",
        "revoked",
        "version",
    )


def api_key_info_cols() -> List[String]:
    """The columns a read of an API key projects: all but `key_hash`."""
    return _strs(
        "id",
        "user_id",
        "org",
        "scope",
        "capability_mask",
        "prefix",
        "label",
        "created_at",
        "expires_at",
        "revoked",
        "version",
    )


def second_factor_cols() -> List[String]:
    return _strs(
        "user_id",
        "org",
        "secret_b32",
        "enabled",
        "recovery_hashes",
        "created_at",
        "confirmed_at",
        "version",
    )


def elevation_cols() -> List[String]:
    return _strs("session_id", "org", "elevated_at", "expires_at", "version")


def session_policy_cols() -> List[String]:
    return _strs(
        "org",
        "idle_timeout_s",
        "absolute_timeout_s",
        "enforce_2fa",
        "updated_at",
        "version",
    )


def auth_store_tables() -> List[String]:
    """The tables the migration chain creates, sorted by name."""
    return _strs(
        API_KEYS,
        SESSION_POLICIES,
        SESSIONS,
        ELEVATIONS,
        SECOND_FACTORS,
        CREDENTIALS,
    )

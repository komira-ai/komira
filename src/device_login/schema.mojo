# =============================================================================
# device_login/schema.mojo -- the device login tables, as every backend sees
#   them.
# =============================================================================
#
# The store writes only through the backend-neutral `db.Database`
# operations. migrations.mojo creates these tables on a SQL backend.
#
#   device_request        device_id UUID key, device_code_hash TEXT (unique),
#                         user_code_hash TEXT (unique), status BIGINT
#                         (DEVICE_*), device_label TEXT, device_public_key
#                         TEXT, approver_public_key TEXT, approver_user_id UUID
#                         (nullable), created_at, expires_at, last_polled_at,
#                         decided_at, redeemed_at and family_revoked_at BIGINT
#                         (microseconds, 0 for not yet)
#   device_refresh_token  token_hash TEXT key, device_id UUID, created_at and
#                         used_at BIGINT (0 for not yet)
#
# Each `*_hash` column is login_tokens.hash_token of the code or token: no
# column holds one.
# =============================================================================

comptime DEVICE_REQUESTS: StaticString = "device_request"
comptime REFRESH_TOKENS: StaticString = "device_refresh_token"


def _strs(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def request_cols() -> List[String]:
    return _strs(
        "device_id",
        "device_code_hash",
        "user_code_hash",
        "status",
        "device_label",
        "device_public_key",
        "approver_public_key",
        "approver_user_id",
        "created_at",
        "expires_at",
        "last_polled_at",
        "decided_at",
        "redeemed_at",
        "family_revoked_at",
    )


def refresh_cols() -> List[String]:
    return _strs("token_hash", "device_id", "created_at", "used_at")


def device_login_tables() -> List[String]:
    """The tables the migration chain creates, sorted by name."""
    return _strs(REFRESH_TOKENS, DEVICE_REQUESTS)

# =============================================================================
# email_code/schema.mojo -- the email code tables, as every backend sees them.
# =============================================================================
#
# The store writes only through the backend-neutral `db.Database`
# operations. migrations.mojo creates these tables on a SQL backend.
#
#   email_code       code_hash TEXT key (hash.mojo), email TEXT (normalized),
#                    purpose BIGINT (the EmailCodePurpose ordinal), status
#                    BIGINT (CODE_PENDING, CODE_USED or CODE_VOID), attempts
#                    BIGINT (redeems counted against the code), expires_at
#                    and created_at BIGINT (microseconds)
#   email_verified   email TEXT key (normalized), verified_at BIGINT
#                    (microseconds, the last time the email was proven)
#
# The plaintext code is in neither table, and its hash is keyed (hash.mojo).
# Rows are never deleted by the store: a used, void or expired code stays,
# and keeps its hash from being issued again for the same email and purpose
# (store.mojo draws another code).
# =============================================================================

comptime EMAIL_CODES: StaticString = "email_code"
comptime EMAIL_VERIFIED: StaticString = "email_verified"

# The status of an email code row, as stored. The redeem's guard reads it, so
# it is an integer, never a boolean.
comptime CODE_PENDING: Int64 = 0
comptime CODE_USED: Int64 = 1
# Replaced by a newer code for the same email and purpose.
comptime CODE_VOID: Int64 = 2


def _strs(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def email_code_cols() -> List[String]:
    return _strs("code_hash", "email", "purpose", "status", "attempts", "expires_at", "created_at")


def email_verified_cols() -> List[String]:
    return _strs("email", "verified_at")


def email_code_tables() -> List[String]:
    """The tables the migration chain creates, sorted by name."""
    return _strs(EMAIL_CODES, EMAIL_VERIFIED)

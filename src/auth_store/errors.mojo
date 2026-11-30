# =============================================================================
# auth_store/errors.mojo -- the texts the auth stores raise.
# =============================================================================
#
# Every refusal is an `Error` whose text is one of the constants below, so a
# caller maps it to an HTTP status by prefix. A failed sign-in, an unknown or
# revoked session and an expired one are answers, not refusals: they are
# never raised. So is an unknown, revoked or expired API key.
# =============================================================================

comptime ERR_API_KEY_LIFETIME: StaticString = "auth_store: an API key lives more than 0 and at most 90 days"
comptime ERR_API_KEY_MASK: StaticString = (
    "auth_store: a capability mask is -1, or non-negative with bits only below the capability count"
)
comptime ERR_API_KEY_NIL_SCOPE: StaticString = "auth_store: an API key scope is not the nil UUID"
comptime ERR_CREDENTIAL_EXISTS: StaticString = "auth_store: the user has a credential"
comptime ERR_CREDENTIAL_EMAIL_TAKEN: StaticString = "auth_store: the email belongs to another credential"

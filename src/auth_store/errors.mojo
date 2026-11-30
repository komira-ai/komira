# =============================================================================
# auth_store/errors.mojo -- the texts the auth stores raise.
# =============================================================================
#
# Every refusal is an `Error` whose text is one of the constants below, so a
# caller maps it to an HTTP status by prefix. A failed sign-in, an unknown or
# revoked session and an expired one are answers, not refusals: they are
# never raised.
# =============================================================================

comptime ERR_CREDENTIAL_EXISTS: StaticString = "auth_store: the user has a credential"
comptime ERR_CREDENTIAL_EMAIL_TAKEN: StaticString = "auth_store: the email belongs to another credential"

# =============================================================================
# email_code/errors.mojo -- the texts the email code package raises.
# =============================================================================
#
# Every refusal is an `Error` whose whole text equals one of the constants
# below, so a caller maps it to an HTTP status by comparing for equality. A
# failed redeem is not an error: `redeem` answers False, the same for every
# cause.
# =============================================================================

comptime ERR_EMPTY_EMAIL: StaticString = "email_code: the email is empty"
comptime ERR_NO_FREE_CODE: StaticString = "email_code: every code drawn is held by an earlier code"
comptime ERR_SHORT_KEY: StaticString = "email_code: the code hash key is shorter than 32 bytes"

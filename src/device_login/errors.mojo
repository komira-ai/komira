# =============================================================================
# device_login/errors.mojo -- the texts the device login package raises.
# =============================================================================
#
# Every refusal is an `Error` whose text starts with one of the constants
# below, so a caller maps it to a status by prefix. A refusal that names a
# value (an unknown status ordinal, a draw's length) appends it after the
# constant.
# =============================================================================

comptime ERR_ENTROPY_LENGTH: StaticString = "device_login: entropy returned the wrong number of bytes: "
comptime ERR_NO_APPROVER: StaticString = "device_login: an authorized request names no approver"
comptime ERR_UNKNOWN_STATUS: StaticString = "device_login: unknown request status "
comptime ERR_USER_CODE_TAKEN: StaticString = "device_login: every user code drawn is held by another request"

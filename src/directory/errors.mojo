# =============================================================================
# directory/errors.mojo -- the texts the directory raises.
# =============================================================================
#
# Every refusal is an `Error` whose text starts with one of the constants
# below, so a caller maps it to an HTTP status by prefix. A refusal that names
# a value (an unknown role ordinal or name, an unknown tier, an unknown invite
# status) appends it after the constant.
# =============================================================================

comptime ERR_EMAIL_TAKEN: StaticString = "directory: the email belongs to another user"
comptime ERR_INVITE_EMAIL_EMPTY: StaticString = "directory: an invite needs an email"
comptime ERR_INVITE_EXISTS: StaticString = "directory: an invite with this id exists"
comptime ERR_USER_EXISTS: StaticString = "directory: a user with this id exists"
comptime ERR_ORG_EXISTS: StaticString = "directory: an organization with this id exists"
comptime ERR_UNKNOWN_INVITE_STATUS: StaticString = "directory: unknown invite status "
comptime ERR_UNKNOWN_ROLE: StaticString = "directory: unknown role ordinal "
comptime ERR_UNKNOWN_ROLE_NAME: StaticString = "directory: unknown role name "
comptime ERR_UNKNOWN_TIER: StaticString = "directory: unknown organization tier "

# =============================================================================
# device_login -- device login (RFC 8628) for a program that cannot show a
#   sign-in page: the codes, the request's state machine and its store.
# =============================================================================
#
#   store.mojo       DeviceLoginStore[DB]: authorize, poll (redeemed once),
#                    approve, deny and refresh (rotated, a reuse revokes the
#                    family), over any db `Database`
#   decisions.mojo   PollAnswer, DecisionAnswer and the pure decisions
#   codes.mojo       the device code, the user code (XXXX-XXXX, no modulo
#                    bias) and the refresh token
#   rows.mojo        DeviceRequest, RefreshTokenRow, the statuses and the
#                    lifetimes
#   schema.mojo      the tables
#   migrations.mojo  the SQL migration chain
#   errors.mojo      the refusal texts
#
# Codes and refresh tokens are stored only as login_tokens.hash_token. The
# package reads no clock: times are microseconds given by the caller, and
# every code and token is drawn from the caller's TokenEntropy. The HTTP
# routes, the session the access token becomes and the limit on failed
# approvals are the caller's.
# =============================================================================

from .codes import (
    USER_CODE_ALPHABET,
    USER_CODE_CHARS,
    generate_device_code,
    generate_refresh_token,
    generate_user_code,
)
from .decisions import DecisionAnswer, PollAnswer, decide_approve, decide_deny, decide_poll
from .errors import ERR_ENTROPY_LENGTH, ERR_NO_APPROVER, ERR_UNKNOWN_STATUS, ERR_USER_CODE_TAKEN
from .migrations import DEVICE_LOGIN_MIGRATION_LEDGER, device_login_migrations, migrate
from .rows import (
    ACCESS_TOKEN_TTL_S,
    ACCESS_TOKEN_TTL_US,
    DEVICE_AUTHORIZED,
    DEVICE_CODE_TTL_S,
    DEVICE_CODE_TTL_US,
    DEVICE_DENIED,
    DEVICE_PENDING,
    POLL_INTERVAL_S,
    POLL_INTERVAL_US,
    REFRESH_FAMILY_TTL_US,
    DeviceRequest,
    RefreshTokenRow,
)
from .schema import DEVICE_REQUESTS, REFRESH_TOKENS, device_login_tables
from .store import (
    USER_CODE_ATTEMPTS,
    DecisionResult,
    DeviceAuthorization,
    DeviceLoginStore,
    DeviceTokens,
    PollResult,
    RefreshAnswer,
    RefreshResult,
)

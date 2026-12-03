# =============================================================================
# auth_store -- sessions, password credentials, API keys, second factors,
#   elevations and session policies, for a login service.
# =============================================================================
#
#   session_store.mojo     SessionStore[DB]: mint, resolve (valid, invalid or
#                          expired), touch, revoke one, revoke all of a user
#   credential_store.mojo  CredentialStore[DB]: create, read, change the
#                          password, and the sign-in that costs one full
#                          verify for an unknown email too
#   api_key_store.mojo     ApiKeyStore[DB]: mint with a lifetime of at most 90
#                          days, resolve (expired at expires_at), get, list,
#                          revoke by id
#   constraints.mojo       KeyConstraints (org, scope, capability mask), the
#                          mask rules, KeyDecision
#   authority.mojo         key_decision: the principal's membership, then the
#                          key's constraints
#   second_factor_store.mojo
#                          SecondFactorStore[DB]: a TOTP factor per (user,
#                          organization), pending until confirmed, and its
#                          single-use recovery codes
#   elevation_store.mojo   ElevationStore[DB]: a session's entry into an
#                          organization, until the organization's ceiling
#                          (elevation_lifetime_us)
#   session_policy_store.mojo
#                          SessionPolicyStore[DB]: an organization's idle and
#                          absolute timeouts and whether it requires a second
#                          factor; off until set
#   rows.mojo              Session, UserCredential, ApiKeyInfo,
#                          SecondFactor, Elevation, SessionPolicy,
#                          SESSION_LIFETIME_US
#   schema.mojo            the tables
#   migrations.mojo        the SQL migration chain
#   errors.mojo            the refusal texts
# =============================================================================

from .api_key_store import (
    API_KEY_DISPLAY_HEX,
    API_KEY_MAX_LIFETIME_US,
    ApiKeyStore,
    api_key_display_prefix,
    lifetime_is_valid,
)
from .authority import key_decision
from .constraints import (
    CAPABILITY_COUNT,
    KEY_MASK_UNCONSTRAINED,
    KeyConstraints,
    KeyDecision,
    mask_allows,
    mask_is_valid,
)
from .credential_store import CredentialStore, sign_in_hash
from .elevation_store import (
    ELEVATION_DEFAULT_LIFETIME_US,
    ElevationStore,
    elevation_lifetime_us,
)
from .errors import (
    ERR_API_KEY_LIFETIME,
    ERR_API_KEY_MASK,
    ERR_API_KEY_NIL_SCOPE,
    ERR_CREDENTIAL_EMAIL_TAKEN,
    ERR_CREDENTIAL_EXISTS,
    ERR_ELEVATION_CONFLICT,
    ERR_SECOND_FACTOR_CONFLICT,
    ERR_SECOND_FACTOR_ENABLED,
    ERR_SESSION_POLICY_CONFLICT,
    ERR_SESSION_POLICY_TIMEOUT,
)
from .migrations import AUTH_STORE_MIGRATION_LEDGER, auth_store_migrations, migrate
from .rows import (
    SESSION_LIFETIME_US,
    ApiKeyInfo,
    Elevation,
    SecondFactor,
    Session,
    SessionPolicy,
    UserCredential,
)
from .schema import (
    API_KEYS,
    CREDENTIALS,
    ELEVATIONS,
    SECOND_FACTORS,
    SESSION_POLICIES,
    SESSIONS,
    auth_store_tables,
)
from .second_factor_store import SecondFactorStore
from .session_policy_store import (
    SESSION_TIMEOUT_MAX_S,
    SessionPolicyStore,
    timeout_is_valid,
)
from .session_store import SessionResolution, SessionStore

# =============================================================================
# auth_store -- sessions, password credentials and API keys, for a login
#   service.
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
#   rows.mojo              Session, UserCredential, ApiKeyInfo,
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
from .errors import (
    ERR_API_KEY_LIFETIME,
    ERR_API_KEY_MASK,
    ERR_API_KEY_NIL_SCOPE,
    ERR_CREDENTIAL_EMAIL_TAKEN,
    ERR_CREDENTIAL_EXISTS,
)
from .migrations import AUTH_STORE_MIGRATION_LEDGER, auth_store_migrations, migrate
from .rows import SESSION_LIFETIME_US, ApiKeyInfo, Session, UserCredential
from .schema import API_KEYS, CREDENTIALS, SESSIONS, auth_store_tables
from .session_store import SessionResolution, SessionStore

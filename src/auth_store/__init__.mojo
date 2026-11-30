# =============================================================================
# auth_store -- sessions and password credentials, for a login service.
# =============================================================================
#
#   session_store.mojo     SessionStore[DB]: mint, resolve (valid, invalid or
#                          expired), touch, revoke one, revoke all of a user
#   credential_store.mojo  CredentialStore[DB]: create, read, change the
#                          password, and the sign-in that costs one full
#                          verify for an unknown email too
#   rows.mojo              Session, UserCredential, SESSION_LIFETIME_US
#   schema.mojo            the tables
#   migrations.mojo        the SQL migration chain
#   errors.mojo            the refusal texts
# =============================================================================

from .credential_store import CredentialStore, sign_in_hash
from .errors import ERR_CREDENTIAL_EMAIL_TAKEN, ERR_CREDENTIAL_EXISTS
from .migrations import AUTH_STORE_MIGRATION_LEDGER, auth_store_migrations, migrate
from .rows import SESSION_LIFETIME_US, Session, UserCredential
from .schema import CREDENTIALS, SESSIONS, auth_store_tables
from .session_store import SessionResolution, SessionStore

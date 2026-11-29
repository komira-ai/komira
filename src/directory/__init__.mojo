# =============================================================================
# directory -- users, organizations and memberships, for a login service.
# =============================================================================
#
#   store.mojo       DirectoryStore[DB]: users, organizations, memberships and
#                    the last-admin guard, over any db `Database`
#   role.mojo        Role: viewer, developer, admin, by privilege
#   rows.mojo        User, Organization, Membership and the organization tiers
#   email.mojo       normalize_email
#   schema.mojo      the tables
#   migrations.mojo  the SQL migration chain
#   errors.mojo      the refusal texts
# =============================================================================

from .email import normalize_email
from .errors import (
    ERR_EMAIL_TAKEN,
    ERR_ORG_EXISTS,
    ERR_UNKNOWN_ROLE,
    ERR_UNKNOWN_ROLE_NAME,
    ERR_UNKNOWN_TIER,
    ERR_USER_EXISTS,
)
from .migrations import DIRECTORY_MIGRATION_LEDGER, directory_migrations, migrate
from .role import ROLE_ADMIN, ROLE_DEVELOPER, ROLE_VIEWER, Role
from .rows import (
    TIER_ENTERPRISE,
    TIER_INDIVIDUAL,
    TIER_TEAM,
    Membership,
    Organization,
    User,
)
from .schema import MEMBERSHIPS, ORGANIZATIONS, USERS, directory_tables
from .store import GUARD_ATTEMPTS, DirectoryStore, MemberChange

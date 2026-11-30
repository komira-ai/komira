# =============================================================================
# directory -- users, organizations, memberships and invites, for a login
#   service.
# =============================================================================
#
#   store.mojo       DirectoryStore[DB]: users, organizations, memberships,
#                    the last-admin guard and invites, over any db `Database`
#   principal.mojo   the principal kinds (human, agent, service) and a
#                    machine principal's placeholder email
#   role.mojo        Role: viewer, developer, admin, by privilege
#   rows.mojo        User, Organization, Membership, Invite, the organization
#                    tiers, the invite statuses and the invite lifetime
#   email.mojo       normalize_email
#   schema.mojo      the tables
#   migrations.mojo  the SQL migration chain
#   errors.mojo      the refusal texts
# =============================================================================

from .email import normalize_email
from .errors import (
    ERR_EMAIL_TAKEN,
    ERR_INVITE_EMAIL_EMPTY,
    ERR_INVITE_EXISTS,
    ERR_ORG_EXISTS,
    ERR_PRINCIPAL_KIND,
    ERR_PRINCIPAL_SLUG,
    ERR_UNKNOWN_INVITE_STATUS,
    ERR_UNKNOWN_PRINCIPAL_KIND,
    ERR_UNKNOWN_ROLE,
    ERR_UNKNOWN_ROLE_NAME,
    ERR_UNKNOWN_TIER,
    ERR_USER_EXISTS,
)
from .migrations import DIRECTORY_MIGRATION_LEDGER, directory_migrations, migrate
from .principal import (
    PRINCIPAL_AGENT,
    PRINCIPAL_EMAIL_DOMAIN,
    PRINCIPAL_HUMAN,
    PRINCIPAL_SERVICE,
    principal_email,
)
from .role import ROLE_ADMIN, ROLE_DEVELOPER, ROLE_VIEWER, Role
from .rows import (
    INVITE_PENDING,
    INVITE_REDEEMED,
    INVITE_REVOKED,
    INVITE_TTL_US,
    TIER_ENTERPRISE,
    TIER_INDIVIDUAL,
    TIER_TEAM,
    Invite,
    Membership,
    Organization,
    User,
)
from .schema import (
    INVITES,
    MEMBERSHIPS,
    ORGANIZATIONS,
    USERS,
    directory_tables,
)
from .store import GUARD_ATTEMPTS, DirectoryStore, MemberChange

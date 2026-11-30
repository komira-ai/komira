# =============================================================================
# directory/schema.mojo -- the directory's tables, as every backend sees them.
# =============================================================================
#
# The store writes only through the backend-neutral `db.Database`
# operations. migrations.mojo creates these tables on a SQL backend.
#
#   organization     id UUID key, name TEXT, slug TEXT (unique), tier BIGINT
#                    (TIER_*), owner_user_id UUID (nullable), created_at and
#                    updated_at BIGINT (microseconds), version BIGINT
#   user_account     id UUID key, email TEXT (unique, as given), display_name
#                    TEXT, created_at and updated_at BIGINT, version BIGINT,
#                    kind BIGINT (PRINCIPAL_*, 0 for a row written before the
#                    column existed)
#   org_membership   (org, user_id) key, role_int BIGINT (the Role ordinal),
#                    created_at and updated_at BIGINT
#   org_invite       id UUID key, org UUID, token_hash TEXT (unique: the
#                    SHA-256 of the `oi_` token, never the token), role_int
#                    BIGINT (the role a redeem gives), email TEXT (normalized),
#                    status BIGINT (INVITE_*), invited_by UUID, expires_at and
#                    created_at BIGINT (microseconds), version BIGINT
#
# The organization's `version` is the last-admin guard's: every role change
# and every removal that writes moves it by one in the same transaction as its
# membership write (store.mojo); a change to the role already held writes
# nothing.
# =============================================================================

comptime ORGANIZATIONS: StaticString = "organization"
comptime USERS: StaticString = "user_account"
comptime MEMBERSHIPS: StaticString = "org_membership"
comptime INVITES: StaticString = "org_invite"


def _strs(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def organization_cols() -> List[String]:
    return _strs("id", "name", "slug", "tier", "owner_user_id", "created_at", "updated_at", "version")


def user_cols() -> List[String]:
    return _strs("id", "email", "display_name", "created_at", "updated_at", "version", "kind")


def membership_cols() -> List[String]:
    return _strs("org", "user_id", "role_int", "created_at", "updated_at")


def invite_cols() -> List[String]:
    return _strs(
        "id",
        "org",
        "token_hash",
        "role_int",
        "email",
        "status",
        "invited_by",
        "expires_at",
        "created_at",
        "version",
    )


def directory_tables() -> List[String]:
    """The tables the migration chain creates, sorted by name."""
    return _strs(
        INVITES,
        MEMBERSHIPS,
        ORGANIZATIONS,
        USERS,
    )

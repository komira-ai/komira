# =============================================================================
# directory/rows.mojo -- a user, an organization, a membership and an invite,
#   as stored.
# =============================================================================
#
# Plain values with the columns of schema.mojo, in the same order. Times are
# microseconds since the epoch, given by the caller; the store reads no clock.
# A user's credential is not here: it belongs to the credential store. A
# user's kind (principal.mojo) says whether it is a person or a machine.
#
# An invite holds the SHA-256 of its `oi_` token (login_tokens.hash_token),
# never the token. Its status is INVITE_PENDING until one redeem moves it to
# INVITE_REDEEMED or a revoke to INVITE_REVOKED; neither leaves again. A stored
# status or role this package does not know raises on read; it is never
# coerced to one it knows.
# =============================================================================

from db import DbRow, DbValue, LOGICAL_UUID, Uuid

from directory.errors import ERR_UNKNOWN_INVITE_STATUS, ERR_UNKNOWN_TIER
from directory.principal import PRINCIPAL_HUMAN, check_principal_kind
from directory.role import Role

# The organization tiers, as stored.
comptime TIER_INDIVIDUAL: Int = 0
comptime TIER_TEAM: Int = 1
comptime TIER_ENTERPRISE: Int = 2

# The invite statuses, as stored.
comptime INVITE_PENDING: Int = 0
comptime INVITE_REDEEMED: Int = 1
comptime INVITE_REVOKED: Int = 2

# How long an invite can be redeemed: 7 days, in microseconds. An invite
# issued at `t` is refused from `t + INVITE_TTL_US` on.
comptime INVITE_TTL_US: Int64 = 7 * 24 * 3600 * 1_000_000


def check_tier(tier: Int) raises:
    """Raise `ERR_UNKNOWN_TIER` followed by `tier` unless it is a TIER_*."""
    if tier != TIER_INDIVIDUAL and tier != TIER_TEAM and tier != TIER_ENTERPRISE:
        raise Error(String(ERR_UNKNOWN_TIER) + String(tier))


def check_invite_status(status: Int) raises:
    """Raise `ERR_UNKNOWN_INVITE_STATUS` followed by `status` unless it is an
    INVITE_*."""
    if status != INVITE_PENDING and status != INVITE_REDEEMED and status != INVITE_REVOKED:
        raise Error(String(ERR_UNKNOWN_INVITE_STATUS) + String(status))


@fieldwise_init
struct User(Copyable, Movable):
    """A person or machine principal: the id the credential and the
    memberships also key on, the email exactly as given, a display name, and
    its kind (PRINCIPAL_HUMAN, PRINCIPAL_AGENT or PRINCIPAL_SERVICE)."""

    var id: Uuid
    var email: String
    var display_name: String
    var created_at: Int64
    var updated_at: Int64
    var version: Int64
    var kind: Int

    def is_human(self) -> Bool:
        """True for a person; False for an agent or a service."""
        return self.kind == PRINCIPAL_HUMAN


@fieldwise_init
struct Organization(Copyable, Movable):
    """An organization. `owner_user_id` records who created it and is empty
    for one created by no person; it is never read as a role."""

    var id: Uuid
    var name: String
    var slug: String
    var tier: Int
    var owner_user_id: Optional[Uuid]
    var created_at: Int64
    var updated_at: Int64
    var version: Int64


@fieldwise_init
struct Membership(Copyable, Movable):
    """One user's role in one organization."""

    var org: Uuid
    var user_id: Uuid
    var role: Role
    var created_at: Int64
    var updated_at: Int64


@fieldwise_init
struct Invite(Copyable, Movable):
    """An invite to one organization, bound to one email. `token_hash` is
    the SHA-256 of the `oi_` token; `email` is normalized (normalize_email);
    `role` is what a redeem makes the invitee; `invited_by` is the user who
    issued it."""

    var id: Uuid
    var org: Uuid
    var token_hash: String
    var role: Role
    var email: String
    var status: Int
    var invited_by: Uuid
    var expires_at: Int64
    var created_at: Int64
    var version: Int64

    def is_pending(self) -> Bool:
        """True while neither a redeem nor a revoke has ended the invite.
        Expiry is a separate check, against `expires_at`."""
        return self.status == INVITE_PENDING


def _uuid(id: Uuid) -> DbValue:
    return DbValue.uuid(id.bytes())


def _i64(v: Int64) -> DbValue:
    return DbValue.int8(v)


def user_to_row(u: User) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(u.id))
    out.append(DbValue.text(String(u.email)))
    out.append(DbValue.text(String(u.display_name)))
    out.append(_i64(u.created_at))
    out.append(_i64(u.updated_at))
    out.append(_i64(u.version))
    out.append(_i64(Int64(u.kind)))
    return out^


def user_from_row(r: DbRow) raises -> User:
    """Raises `ERR_UNKNOWN_PRINCIPAL_KIND` for a stored kind this package does
    not know."""
    var kind = Int(r.get_int8(6))
    check_principal_kind(kind)
    return User(
        id=Uuid(r.get_uuid(0)),
        email=r.get_text(1),
        display_name=r.get_text(2),
        created_at=r.get_int8(3),
        updated_at=r.get_int8(4),
        version=r.get_int8(5),
        kind=kind,
    )


def organization_to_row(o: Organization) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(o.id))
    out.append(DbValue.text(String(o.name)))
    out.append(DbValue.text(String(o.slug)))
    out.append(_i64(Int64(o.tier)))
    if o.owner_user_id:
        out.append(_uuid(o.owner_user_id.value()))
    else:
        out.append(DbValue.null(LOGICAL_UUID))
    out.append(_i64(o.created_at))
    out.append(_i64(o.updated_at))
    out.append(_i64(o.version))
    return out^


def organization_from_row(r: DbRow) raises -> Organization:
    var tier = Int(r.get_int8(3))
    check_tier(tier)
    var owner = Optional[Uuid]()
    if not r.is_null(4):
        owner = Optional[Uuid](Uuid(r.get_uuid(4)))
    return Organization(
        id=Uuid(r.get_uuid(0)),
        name=r.get_text(1),
        slug=r.get_text(2),
        tier=tier,
        owner_user_id=owner^,
        created_at=r.get_int8(5),
        updated_at=r.get_int8(6),
        version=r.get_int8(7),
    )


def membership_to_row(m: Membership) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(m.org))
    out.append(_uuid(m.user_id))
    out.append(_i64(Int64(m.role.to_int())))
    out.append(_i64(m.created_at))
    out.append(_i64(m.updated_at))
    return out^


def membership_from_row(r: DbRow) raises -> Membership:
    return Membership(
        org=Uuid(r.get_uuid(0)),
        user_id=Uuid(r.get_uuid(1)),
        role=Role.from_int(Int(r.get_int8(2))),
        created_at=r.get_int8(3),
        updated_at=r.get_int8(4),
    )


def invite_to_row(i: Invite) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(i.id))
    out.append(_uuid(i.org))
    out.append(DbValue.text(String(i.token_hash)))
    out.append(_i64(Int64(i.role.to_int())))
    out.append(DbValue.text(String(i.email)))
    out.append(_i64(Int64(i.status)))
    out.append(_uuid(i.invited_by))
    out.append(_i64(i.expires_at))
    out.append(_i64(i.created_at))
    out.append(_i64(i.version))
    return out^


def invite_from_row(r: DbRow) raises -> Invite:
    var status = Int(r.get_int8(5))
    check_invite_status(status)
    return Invite(
        id=Uuid(r.get_uuid(0)),
        org=Uuid(r.get_uuid(1)),
        token_hash=r.get_text(2),
        role=Role.from_int(Int(r.get_int8(3))),
        email=r.get_text(4),
        status=status,
        invited_by=Uuid(r.get_uuid(6)),
        expires_at=r.get_int8(7),
        created_at=r.get_int8(8),
        version=r.get_int8(9),
    )

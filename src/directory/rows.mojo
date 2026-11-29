# =============================================================================
# directory/rows.mojo -- a user, an organization and a membership, as stored.
# =============================================================================
#
# Plain values with the columns of schema.mojo, in the same order. Times are
# microseconds since the epoch, given by the caller; the store reads no clock.
# A user's credential is not here: it belongs to the credential store.
# =============================================================================

from db import DbRow, DbValue, LOGICAL_UUID, Uuid

from directory.errors import ERR_UNKNOWN_TIER
from directory.role import Role

# The organization tiers, as stored.
comptime TIER_INDIVIDUAL: Int = 0
comptime TIER_TEAM: Int = 1
comptime TIER_ENTERPRISE: Int = 2


def check_tier(tier: Int) raises:
    """Raise `ERR_UNKNOWN_TIER` followed by `tier` unless it is a TIER_*."""
    if tier != TIER_INDIVIDUAL and tier != TIER_TEAM and tier != TIER_ENTERPRISE:
        raise Error(String(ERR_UNKNOWN_TIER) + String(tier))


@fieldwise_init
struct User(Copyable, Movable):
    """A person or principal: the id the credential and the memberships also
    key on, the email exactly as given, and a display name."""

    var id: Uuid
    var email: String
    var display_name: String
    var created_at: Int64
    var updated_at: Int64
    var version: Int64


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
    return out^


def user_from_row(r: DbRow) raises -> User:
    return User(
        id=Uuid(r.get_uuid(0)),
        email=r.get_text(1),
        display_name=r.get_text(2),
        created_at=r.get_int8(3),
        updated_at=r.get_int8(4),
        version=r.get_int8(5),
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

# =============================================================================
# auth_store/rows.mojo -- a session, a credential and an API key, as stored.
# =============================================================================
#
# Plain values with the columns of schema.mojo, in the same order. Times are
# microseconds since the epoch, given by the caller; the stores read no clock.
# No row holds a usable secret: a session keeps the SHA-256 of its bearer, a
# credential the PBKDF2 form of its password, and an API key the SHA-256 of
# the whole key. An API key is read back as an `ApiKeyInfo`, which has no
# field for that hash: the store never reads the hash column back, so no
# listing or lookup can show it.
# =============================================================================

from db import DbRow, DbValue, Uuid

from auth_store.constraints import KeyConstraints

# The lifetime of every interactive session: password sign-in, sign-up,
# accepting an invite and email-code sign-in all mint for 14 days.
comptime SESSION_LIFETIME_US: Int64 = 14 * 24 * 3600 * 1_000_000


@fieldwise_init
struct Session(Copyable, Movable):
    """One session: who it belongs to, the hash of its bearer, when it was
    minted, when it lapses (`expires_at <= now` is expired), when it was last
    resolved, whether it is revoked, and its version (moved by one on every
    revoke)."""

    var id: Uuid
    var user_id: Uuid
    var token_hash: String
    var created_at: Int64
    var expires_at: Int64
    var last_seen_at: Int64
    var revoked: Bool
    var version: Int64


@fieldwise_init
struct UserCredential(Copyable, Movable):
    """A user's password credential: the email it signs in with, exactly as
    given, and the stored password hash. A user with no credential cannot
    sign in with a password."""

    var user_id: Uuid
    var email: String
    var password_hash: String
    var created_at: Int64
    var updated_at: Int64


def _uuid(id: Uuid) -> DbValue:
    return DbValue.uuid(id.bytes())


def _i64(v: Int64) -> DbValue:
    return DbValue.int8(v)


def session_to_row(s: Session) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(s.id))
    out.append(_uuid(s.user_id))
    out.append(DbValue.text(String(s.token_hash)))
    out.append(_i64(s.created_at))
    out.append(_i64(s.expires_at))
    out.append(_i64(s.last_seen_at))
    out.append(_i64(Int64(1) if s.revoked else Int64(0)))
    out.append(_i64(s.version))
    return out^


def session_from_row(r: DbRow) raises -> Session:
    """Any stored `revoked` other than 0 reads as revoked, so a value no
    writer produced can only end a session, never keep one alive."""
    return Session(
        id=Uuid(r.get_uuid(0)),
        user_id=Uuid(r.get_uuid(1)),
        token_hash=r.get_text(2),
        created_at=r.get_int8(3),
        expires_at=r.get_int8(4),
        last_seen_at=r.get_int8(5),
        revoked=r.get_int8(6) != Int64(0),
        version=r.get_int8(7),
    )


def credential_to_row(c: UserCredential) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(c.user_id))
    out.append(DbValue.text(String(c.email)))
    out.append(DbValue.text(String(c.password_hash)))
    out.append(_i64(c.created_at))
    out.append(_i64(c.updated_at))
    return out^


def credential_from_row(r: DbRow) raises -> UserCredential:
    return UserCredential(
        user_id=Uuid(r.get_uuid(0)),
        email=r.get_text(1),
        password_hash=r.get_text(2),
        created_at=r.get_int8(3),
        updated_at=r.get_int8(4),
    )


@fieldwise_init
struct ApiKeyInfo(Copyable, Movable):
    """An API key as the store shows it, without its hash: its id, the
    principal it names (`user_id`), the constraints it narrows that
    principal by, its display prefix (`ak_` and the first 8 hex characters,
    not enough to use it), the caller's label, when it was minted, when it
    lapses (`now >= expires_at` is expired), whether it is revoked, and its
    version (moved by one on the revoke)."""

    var id: Uuid
    var user_id: Uuid
    var constraints: KeyConstraints
    var prefix: String
    var label: String
    var created_at: Int64
    var expires_at: Int64
    var revoked: Bool
    var version: Int64


def api_key_to_row(k: ApiKeyInfo, key_hash: String) -> List[DbValue]:
    """The columns of `api_key_cols()`: `k`, with `key_hash` third. An empty
    scope is stored as the nil UUID, so the column is never NULL."""
    var out = List[DbValue]()
    out.append(_uuid(k.id))
    out.append(_uuid(k.user_id))
    out.append(DbValue.text(String(key_hash)))
    out.append(_uuid(k.constraints.org))
    if k.constraints.scope:
        out.append(_uuid(k.constraints.scope.value()))
    else:
        out.append(_uuid(Uuid()))
    out.append(_i64(k.constraints.capability_mask))
    out.append(DbValue.text(String(k.prefix)))
    out.append(DbValue.text(String(k.label)))
    out.append(_i64(k.created_at))
    out.append(_i64(k.expires_at))
    out.append(_i64(Int64(1) if k.revoked else Int64(0)))
    out.append(_i64(k.version))
    return out^


def api_key_info_from_row(r: DbRow) raises -> ApiKeyInfo:
    """Decode the columns of `api_key_info_cols()`. The nil UUID reads as no
    scope, and any stored `revoked` other than 0 as revoked, so a value no
    writer produced can only end a key, never keep one alive."""
    var stored_scope = Uuid(r.get_uuid(3))
    var scope = Optional[Uuid]()
    if stored_scope != Uuid():
        scope = Optional[Uuid](stored_scope)
    return ApiKeyInfo(
        id=Uuid(r.get_uuid(0)),
        user_id=Uuid(r.get_uuid(1)),
        constraints=KeyConstraints(org=Uuid(r.get_uuid(2)), scope=scope^, capability_mask=r.get_int8(4)),
        prefix=r.get_text(5),
        label=r.get_text(6),
        created_at=r.get_int8(7),
        expires_at=r.get_int8(8),
        revoked=r.get_int8(9) != Int64(0),
        version=r.get_int8(10),
    )

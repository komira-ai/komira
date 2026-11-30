# =============================================================================
# auth_store/rows.mojo -- a session and a credential, as stored.
# =============================================================================
#
# Plain values with the columns of schema.mojo, in the same order. Times are
# microseconds since the epoch, given by the caller; the stores read no clock.
# Neither row holds a usable secret: a session keeps the SHA-256 of its
# bearer, a credential the PBKDF2 form of its password.
# =============================================================================

from db import DbRow, DbValue, Uuid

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

# =============================================================================
# auth_store/rows.mojo -- the auth stores' rows, as stored.
# =============================================================================
#
# Plain values with the columns of schema.mojo, in the same order. Times are
# microseconds since the epoch, given by the caller; the stores read no clock.
# No row holds a usable bearer: a session keeps the SHA-256 of its bearer, a
# credential the PBKDF2 form of its password, and an API key the SHA-256 of
# the whole key. An API key is read back as an `ApiKeyInfo`, which has no
# field for that hash: the store never reads the hash column back, so no
# listing or lookup can show it. A second factor keeps its TOTP secret, which
# a code is verified against, and only the SHA-256 of each recovery code.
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


@fieldwise_init
struct SecondFactor(Copyable, Movable):
    """A person's TOTP factor in one organization: the base32 secret codes
    are verified against, whether it is enabled (confirmed) or still pending,
    the stored form of its unused recovery codes (`totp.recovery_hashes_json`:
    a JSON array of SHA-256 hex), when it was enrolled, when it was confirmed
    (0 while pending), and its version (moved by one on every write)."""

    var user_id: Uuid
    var org: Uuid
    var secret_b32: String
    var enabled: Bool
    var recovery_hashes: String
    var created_at: Int64
    var confirmed_at: Int64
    var version: Int64

    def is_enabled(self) -> Bool:
        """True for a confirmed factor. A pending one counts as no factor."""
        return self.enabled


def second_factor_to_row(f: SecondFactor) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(f.user_id))
    out.append(_uuid(f.org))
    out.append(DbValue.text(String(f.secret_b32)))
    out.append(_i64(Int64(1) if f.enabled else Int64(0)))
    out.append(DbValue.text(String(f.recovery_hashes)))
    out.append(_i64(f.created_at))
    out.append(_i64(f.confirmed_at))
    out.append(_i64(f.version))
    return out^


def second_factor_from_row(r: DbRow) raises -> SecondFactor:
    """Any stored `enabled` other than 0 reads as enabled, so a value no
    writer produced asks for a code rather than skipping one."""
    return SecondFactor(
        user_id=Uuid(r.get_uuid(0)),
        org=Uuid(r.get_uuid(1)),
        secret_b32=r.get_text(2),
        enabled=r.get_int8(3) != Int64(0),
        recovery_hashes=r.get_text(4),
        created_at=r.get_int8(5),
        confirmed_at=r.get_int8(6),
        version=r.get_int8(7),
    )


@fieldwise_init
struct Elevation(Copyable, Movable):
    """That a session entered an organization: when it entered, when the
    elevation lapses (`expires_at <= now` is lapsed), and its version (moved
    by one on every write)."""

    var session_id: Uuid
    var org: Uuid
    var elevated_at: Int64
    var expires_at: Int64
    var version: Int64

    def is_live(self, now_us: Int64) -> Bool:
        """True while `now_us < expires_at`."""
        return now_us < self.expires_at


def elevation_to_row(e: Elevation) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(e.session_id))
    out.append(_uuid(e.org))
    out.append(_i64(e.elevated_at))
    out.append(_i64(e.expires_at))
    out.append(_i64(e.version))
    return out^


def elevation_from_row(r: DbRow) raises -> Elevation:
    return Elevation(
        session_id=Uuid(r.get_uuid(0)),
        org=Uuid(r.get_uuid(1)),
        elevated_at=r.get_int8(2),
        expires_at=r.get_int8(3),
        version=r.get_int8(4),
    )


@fieldwise_init
struct SessionPolicy(Copyable, Movable):
    """An organization's session policy: an idle and an absolute timeout in
    seconds (0 means no ceiling) and whether it requires a second factor.
    `updated_at` and `version` are 0 for an organization that never set one,
    whose policy is `off`."""

    var org: Uuid
    var idle_timeout_s: Int64
    var absolute_timeout_s: Int64
    var enforce_2fa: Bool
    var updated_at: Int64
    var version: Int64

    @staticmethod
    def off(org: Uuid) -> SessionPolicy:
        """The policy of an organization that never set one: no idle and no
        absolute ceiling, and no second factor required."""
        return SessionPolicy(
            org=org,
            idle_timeout_s=Int64(0),
            absolute_timeout_s=Int64(0),
            enforce_2fa=False,
            updated_at=Int64(0),
            version=Int64(0),
        )


def session_policy_to_row(p: SessionPolicy) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(p.org))
    out.append(_i64(p.idle_timeout_s))
    out.append(_i64(p.absolute_timeout_s))
    out.append(_i64(Int64(1) if p.enforce_2fa else Int64(0)))
    out.append(_i64(p.updated_at))
    out.append(_i64(p.version))
    return out^


def session_policy_from_row(r: DbRow) raises -> SessionPolicy:
    """Any stored `enforce_2fa` other than 0 reads as required, so a value no
    writer produced asks for a second factor rather than dropping it."""
    return SessionPolicy(
        org=Uuid(r.get_uuid(0)),
        idle_timeout_s=r.get_int8(1),
        absolute_timeout_s=r.get_int8(2),
        enforce_2fa=r.get_int8(3) != Int64(0),
        updated_at=r.get_int8(4),
        version=r.get_int8(5),
    )

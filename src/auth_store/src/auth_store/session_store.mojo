# =============================================================================
# auth_store/session_store.mojo -- sessions on any db `Database`.
# =============================================================================
#
# `SessionStore[DB]` owns one `Database` and uses only its structured
# operations. Ids, times and lifetimes come from the caller and the bearer's
# 32 bytes from the caller's `TokenEntropy`: the store reads no clock.
#
#   mint          a new bearer (`login_tokens.SessionToken`, 64 lowercase hex
#                 characters); the row keeps only its SHA-256, and the
#                 plaintext is returned this once
#   resolve       hash the presented bearer and look it up. Unknown, or
#                 revoked, is INVALID. A known, live session with
#                 `expires_at <= now` is EXPIRED. Anything else is VALID and
#                 carries the row. A revoked session is INVALID even past its
#                 expiry: a revoke is a hard logout, never a lapse that can be
#                 renewed
#   touch         `last_seen_at := now`, last write wins, no version move
#   revoke        `revoked := 1` and the version moved by one, keyed on the
#                 bearer's hash and guarded on `revoked = 0`; an unknown or
#                 already revoked bearer is a silent success that writes
#                 nothing, so a second logout never fails
#   revoke_all_for_user
#                 the same for every live session of a user, in one
#                 conditional update; only the session table is written
#
# The store answers; the HTTP shapes (a bare 401, `X-Auth-Reason:
# session_expired`, a touch failure that never fails the request) belong to
# the caller.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Pred, Uuid
from login_tokens import SessionToken, TokenEntropy, hash_token

from auth_store.rows import Session, session_from_row, session_to_row
from auth_store.schema import SESSIONS, session_cols


struct SessionResolution(Copyable, Movable):
    """What `SessionStore.resolve` found for a bearer: VALID with the session,
    INVALID (unknown or revoked), or EXPIRED (known, live, and past
    `expires_at`)."""

    var _code: Int
    var _session: Optional[Session]

    def __init__(out self, *, _code: Int, var _session: Optional[Session]):
        self._code = _code
        self._session = _session^

    @staticmethod
    def valid(var session: Session) -> SessionResolution:
        """A live session, which `session()` carries."""
        return SessionResolution(_code=0, _session=Optional[Session](session^))

    @staticmethod
    def invalid() -> SessionResolution:
        """No session has this bearer, or it is revoked."""
        return SessionResolution(_code=1, _session=Optional[Session]())

    @staticmethod
    def expired() -> SessionResolution:
        """The session is known and not revoked, and `expires_at <= now`."""
        return SessionResolution(_code=2, _session=Optional[Session]())

    def is_valid(self) -> Bool:
        return self._code == 0

    def is_expired(self) -> Bool:
        return self._code == 2

    def session(self) -> Optional[Session]:
        """The session when VALID; None otherwise."""
        return self._session.copy()

    def name(self) -> String:
        if self._code == 0:
            return String("valid")
        if self._code == 1:
            return String("invalid")
        return String("expired")


def _hash_is(bearer: String) -> Pred:
    return Pred.eq(String("token_hash"), DbValue.text(hash_token(bearer)))


def _live(var key: Pred) -> Filter:
    """`key` and `revoked = 0`: a revoke writes only a live session."""
    var preds = List[Pred]()
    preds.append(key^)
    preds.append(Pred.eq(String("revoked"), DbValue.int8(Int64(0))))
    return Filter.all_of(preds^)


def _revoke_updates() -> List[DbColVal]:
    var updates = List[DbColVal]()
    updates.append(DbColVal.bind(String("revoked"), DbValue.int8(Int64(1))))
    return updates^


struct SessionStore[DB: Database](Movable):
    """Sessions over one `Database` (see the module header). Owns the
    database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database, to run several calls in one transaction."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    def mint[
        RT: Runtime, E: TokenEntropy
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut entropy: E,
        id: Uuid,
        user_id: Uuid,
        now_us: Int64,
        lifetime_us: Int64,
    ) raises -> SessionToken:
        """Mint session `id` for `user_id`, live from `now_us` until
        `now_us + lifetime_us` (SESSION_LIFETIME_US for every interactive
        sign-in), at version 1. The row keeps the bearer's hash; the returned
        token is the only copy of the plaintext. A failed draw raises before
        anything is written; an `id` that exists is refused by the database,
        and the stored session is unchanged."""
        var token = SessionToken.generate(entropy)
        var row = Session(
            id=id,
            user_id=user_id,
            token_hash=token.hashed(),
            created_at=now_us,
            expires_at=now_us + lifetime_us,
            last_seen_at=now_us,
            revoked=False,
            version=Int64(1),
        )
        _ = self._db.put[RT](reactor, String(SESSIONS), session_cols(), session_to_row(row))
        return token^

    def resolve[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], bearer: String, now_us: Int64) raises -> SessionResolution:
        """VALID, INVALID or EXPIRED for the presented `bearer` at `now_us`
        (see `SessionResolution`). The bearer is hashed before the lookup and
        never compared as plaintext."""
        var got = self._db.get_by_key[RT](
            reactor,
            String(SESSIONS),
            session_cols(),
            String("token_hash"),
            DbValue.text(hash_token(bearer)),
        )
        if not got:
            return SessionResolution.invalid()
        var session = session_from_row(got.take())
        if session.revoked:
            return SessionResolution.invalid()
        if session.expires_at <= now_us:
            return SessionResolution.expired()
        return SessionResolution.valid(session^)

    def get[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], id: Uuid) raises -> Optional[Session]:
        """The session with id `id`, revoked or not; None when there is none."""
        var got = self._db.get_by_key[RT](
            reactor, String(SESSIONS), session_cols(), String("id"), DbValue.uuid(id.bytes())
        )
        if not got:
            return Optional[Session]()
        return Optional[Session](session_from_row(got.take()))

    def touch[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], bearer: String, now_us: Int64) raises:
        """Set `last_seen_at` to `now_us` on the session of `bearer`; the last
        write wins and the version does not move. An unknown bearer changes
        nothing. The expiry is not extended."""
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("last_seen_at"), DbValue.int8(now_us)))
        _ = self._db.conditional_update[RT](
            reactor,
            String(SESSIONS),
            Filter.just(_hash_is(bearer)),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )

    def revoke[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], bearer: String) raises:
        """Revoke the live session of `bearer` and move its version by one.
        An unknown or already revoked bearer is a silent success and writes
        nothing."""
        _ = self._db.conditional_update[RT](
            reactor,
            String(SESSIONS),
            _live(_hash_is(bearer)),
            _revoke_updates(),
            False,
            Optional[String](String("version")),
            List[String](),
        )

    def revoke_all_for_user[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid) raises:
        """Revoke every live session of `user_id` in one conditional update,
        moving each one's version by one; a session already revoked is not
        written, and a user with no live session is a silent success. Only
        the session table is written."""
        _ = self._db.conditional_update[RT](
            reactor,
            String(SESSIONS),
            _live(Pred.eq(String("user_id"), DbValue.uuid(user_id.bytes()))),
            _revoke_updates(),
            False,
            Optional[String](String("version")),
            List[String](),
        )

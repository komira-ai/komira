# =============================================================================
# test_session_store.mojo -- SessionStore on an in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs, times fixed integers, and the bearer's bytes come from
# a scripted entropy: nothing reads a clock or the system CSPRNG.
#
#   test_mint_returns_the_bearer_once_and_keeps_its_hash
#       the bearer is the 32 drawn bytes as 64 lowercase hex characters; the
#       row holds its SHA-256, never the bearer, with created_at and
#       last_seen_at at now, expires_at at now plus the lifetime, live, at
#       version 1; SESSION_LIFETIME_US is 14 days
#   test_stored_hash_is_not_a_usable_bearer
#       the token hash read from the table, presented as a bearer, is INVALID
#   test_resolve_valid_carries_the_session
#       the minted bearer resolves VALID with the session's id and user
#   test_unknown_bearer_is_invalid
#       an empty bearer, an unknown 64-hex bearer and a dotted token are each
#       INVALID, never EXPIRED, and carry no session
#   test_expiry_at_expires_at
#       one microsecond before expires_at is VALID; at expires_at and after it
#       is EXPIRED with no session
#   test_revoked_is_invalid_never_expired
#       a revoked session is INVALID before its expiry and also after it
#   test_touch_sets_last_seen_and_nothing_else
#       touch sets last_seen_at (the last write wins, also an earlier time)
#       and moves neither the version nor expires_at, so a touched session
#       still expires at its expires_at; touching an unknown bearer changes no
#       session
#   test_revoke_is_idempotent
#       a revoke marks the session revoked and moves its version by one; a
#       second revoke, and a revoke of an unknown bearer, raise nothing and
#       change nothing
#   test_revoke_one_spares_the_users_other_sessions
#       revoking one session of a user leaves the user's other session VALID
#   test_revoke_all_for_user
#       every live session of the user is revoked in one call and moved by one
#       version, a session already revoked is not written again, another
#       user's session is untouched, and a second call or a user with no
#       session raises nothing and changes nothing
#   test_sessions_of_many_users_stay_apart
#       sixteen sessions of eight users, minted interleaved, each resolve to
#       their own session and user; after every second one is revoked, each
#       revoked bearer is invalid and every other still resolves to its own
#       user
#   test_failed_draw_writes_nothing
#       an entropy that returns a short draw, or fails, makes mint raise with
#       no row written
#   test_taken_id_is_refused
#       a mint under an id that exists raises, and the stored session keeps
#       its hash and still resolves
#   test_two_mints_differ
#       two sessions from different bytes have different bearers and hashes,
#       and each bearer resolves to its own session
#   test_unexpected_revoked_value_is_revoked
#       a stored revoked value no writer produces (2) resolves INVALID, so it
#       can only end a session
#   test_resolution_names
#       the three answers have distinct names and predicates, and only VALID
#       carries a session
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db.blocking import db_blocking_execute
from db_sqlite import SqliteDatabase
from login_tokens import SessionToken, TokenEntropy, hash_token

from auth_store import (
    SESSION_LIFETIME_US,
    Session,
    SessionResolution,
    SessionStore,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = SessionStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime HOUR_US: Int64 = 3600 * 1_000_000

# Bytes 0x00 to 0x1f in hex, and its SHA-256.
comptime BEARER_0 = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
comptime BEARER_0_SHA256 = "6c86c6aac5fb24bcf5d9939cb7d7d5645ce39418f449e03b262dd4fa14b4b92b"


struct _Scripted(TokenEntropy):
    """Byte i of a draw is `start + i` (mod 256); with `short`, each draw is
    one byte short; with `fail`, each draw raises."""

    var start: Int
    var short: Bool
    var fail: Bool

    def __init__(out self, start: Int, short: Bool = False, fail: Bool = False):
        self.start = start
        self.short = short
        self.fail = fail

    def draw(mut self, count: Int) raises -> List[UInt8]:
        if self.fail:
            raise Error("test entropy: unavailable")
        var n = count - 1 if self.short else count
        var out = List[UInt8]()
        for i in range(n):
            out.append(UInt8((self.start + i) % 256))
        return out^


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Store(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _mint(
    mut store: Store, mut reactor: Reactor[Rt.Sink], start: Int, id: Int, user: Int
) raises -> SessionToken:
    """Session `_id(id)` for user `_id(user)`, minted at T0 for the session
    lifetime from bytes `start`, `start + 1`, ..."""
    var entropy = _Scripted(start)
    return store.mint[Rt, _Scripted](reactor, entropy, _id(id), _id(user), T0, SESSION_LIFETIME_US)


def _row(mut store: Store, mut reactor: Reactor[Rt.Sink], id: Int) raises -> Session:
    return store.get[Rt](reactor, _id(id)).value().copy()


def _answer(mut store: Store, mut reactor: Reactor[Rt.Sink], bearer: String, now_us: Int64) raises -> String:
    """The resolution's name, and for VALID the session id it carries."""
    var r = store.resolve[Rt](reactor, bearer, now_us)
    var out = r.name()
    var s = r.session()
    if s:
        out += " " + s.value().id.to_hyphenated()
    return out^


def _valid(id: Int) raises -> String:
    return "valid " + _id(id).to_hyphenated()


def test_mint_returns_the_bearer_once_and_keeps_its_hash() raises:
    assert_equal(SESSION_LIFETIME_US, Int64(14) * Int64(24) * HOUR_US, "the session lifetime is 14 days")
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    assert_equal(token.as_str(), BEARER_0)
    var row = _row(store, reactor, 1)
    assert_equal(row.token_hash, BEARER_0_SHA256, "the row keeps the SHA-256 of the bearer")
    assert_true(row.token_hash != token.as_str(), "the row never holds the bearer")
    assert_true(row.user_id == _id(10))
    assert_equal(row.created_at, T0)
    assert_equal(row.last_seen_at, T0)
    assert_equal(row.expires_at, T0 + SESSION_LIFETIME_US)
    assert_false(row.revoked)
    assert_equal(row.version, Int64(1))


def test_stored_hash_is_not_a_usable_bearer() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10)
    var stolen = _row(store, reactor, 1).token_hash
    assert_equal(_answer(store, reactor, stolen, T0), "invalid", "a read of the table yields no usable bearer")


def test_resolve_valid_carries_the_session() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    var r = store.resolve[Rt](reactor, token.as_str(), T0)
    assert_true(r.is_valid())
    assert_false(r.is_expired())
    var s = r.session().value().copy()
    assert_true(s.id == _id(1))
    assert_true(s.user_id == _id(10))


def test_unknown_bearer_is_invalid() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10)
    var unknown = List[String]()
    unknown.append(String(""))
    unknown.append(SessionToken(plaintext=String(BEARER_0).replace("1f", "20")).as_str())
    unknown.append(String("eyJhbGciOiJFUzI1NiJ9.e30.c2ln"))
    for i in range(len(unknown)):
        var r = store.resolve[Rt](reactor, unknown[i], T0)
        assert_equal(r.name(), "invalid", "unknown bearer " + String(i))
        assert_false(r.is_expired())
        assert_false(r.session().__bool__())


def test_expiry_at_expires_at() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    var expires = T0 + SESSION_LIFETIME_US
    assert_equal(_answer(store, reactor, token.as_str(), expires - 1), _valid(1))
    assert_equal(_answer(store, reactor, token.as_str(), expires), "expired", "expires_at <= now is expired")
    var after = store.resolve[Rt](reactor, token.as_str(), expires + HOUR_US)
    assert_true(after.is_expired())
    assert_false(after.is_valid())
    assert_false(after.session().__bool__(), "an expired session carries nothing")


def test_revoked_is_invalid_never_expired() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    store.revoke[Rt](reactor, token.as_str())
    assert_equal(_answer(store, reactor, token.as_str(), T0), "invalid")
    assert_equal(
        _answer(store, reactor, token.as_str(), T0 + SESSION_LIFETIME_US + HOUR_US),
        "invalid",
        "a revoked session past its expiry is invalid, not expired",
    )


def test_touch_sets_last_seen_and_nothing_else() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    var other = _mint(store, reactor, 100, 2, 10)
    store.touch[Rt](reactor, token.as_str(), T0 + 2 * HOUR_US)
    var row = _row(store, reactor, 1)
    assert_equal(row.last_seen_at, T0 + 2 * HOUR_US)
    assert_equal(row.version, Int64(1), "a touch moves no version")
    assert_equal(row.expires_at, T0 + SESSION_LIFETIME_US, "a touch does not extend the session")
    store.touch[Rt](reactor, token.as_str(), T0 + HOUR_US)
    assert_equal(_row(store, reactor, 1).last_seen_at, T0 + HOUR_US, "the last write wins")
    assert_equal(_answer(store, reactor, token.as_str(), T0 + SESSION_LIFETIME_US), "expired")
    store.touch[Rt](reactor, String(BEARER_0).replace("00", "ff"), T0 + 3 * HOUR_US)
    assert_equal(_row(store, reactor, 1).last_seen_at, T0 + HOUR_US, "an unknown bearer touches nothing")
    assert_equal(_row(store, reactor, 2).last_seen_at, T0, "nor the user's other session")
    assert_equal(_answer(store, reactor, other.as_str(), T0), _valid(2))


def test_revoke_is_idempotent() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    store.revoke[Rt](reactor, token.as_str())
    var row = _row(store, reactor, 1)
    assert_true(row.revoked)
    assert_equal(row.version, Int64(2), "a revoke moves the version by one")
    store.revoke[Rt](reactor, token.as_str())
    row = _row(store, reactor, 1)
    assert_true(row.revoked)
    assert_equal(row.version, Int64(2), "a second revoke raises nothing and writes nothing")
    store.revoke[Rt](reactor, String("no such bearer"))
    assert_equal(_row(store, reactor, 1).version, Int64(2), "an unknown bearer is a silent success")


def test_revoke_one_spares_the_users_other_sessions() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _mint(store, reactor, 0, 1, 10)
    var second = _mint(store, reactor, 100, 2, 10)
    store.revoke[Rt](reactor, first.as_str())
    assert_equal(_answer(store, reactor, first.as_str(), T0), "invalid")
    assert_equal(_answer(store, reactor, second.as_str(), T0), _valid(2))
    assert_equal(_row(store, reactor, 2).version, Int64(1))


def test_revoke_all_for_user() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var a1 = _mint(store, reactor, 0, 1, 10)
    var a2 = _mint(store, reactor, 100, 2, 10)
    var a3 = _mint(store, reactor, 200, 3, 10)
    var b = _mint(store, reactor, 50, 4, 11)
    store.revoke[Rt](reactor, a3.as_str())
    store.revoke_all_for_user[Rt](reactor, _id(10))
    assert_equal(_answer(store, reactor, a1.as_str(), T0), "invalid")
    assert_equal(_answer(store, reactor, a2.as_str(), T0), "invalid")
    assert_equal(_row(store, reactor, 1).version, Int64(2))
    assert_equal(_row(store, reactor, 2).version, Int64(2))
    assert_equal(_row(store, reactor, 3).version, Int64(2), "a session already revoked is not written again")
    assert_equal(_answer(store, reactor, b.as_str(), T0), _valid(4), "another user's session is untouched")
    assert_equal(_row(store, reactor, 4).version, Int64(1))
    store.revoke_all_for_user[Rt](reactor, _id(10))
    assert_equal(_row(store, reactor, 1).version, Int64(2), "a second call changes nothing")
    store.revoke_all_for_user[Rt](reactor, _id(99))
    assert_equal(_answer(store, reactor, b.as_str(), T0), _valid(4), "a user with no session is a no-op")


def test_sessions_of_many_users_stay_apart() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var tokens = List[String]()
    for n in range(16):
        # Session n belongs to user 10 + n % 8, so each user's two sessions
        # are minted eight apart.
        tokens.append(_mint(store, reactor, n * 7, n + 1, 10 + n % 8).as_str())
    for n in range(16):
        var s = store.resolve[Rt](reactor, tokens[n], T0).session().value().copy()
        assert_true(s.id == _id(n + 1), "session " + String(n) + " resolves to itself")
        assert_true(s.user_id == _id(10 + n % 8), "session " + String(n) + " resolves to its user")
    for n in range(0, 16, 2):
        store.revoke[Rt](reactor, tokens[n])
    for n in range(16):
        var r = store.resolve[Rt](reactor, tokens[n], T0)
        if n % 2 == 0:
            assert_equal(r.name(), "invalid", "revoked session " + String(n))
        else:
            assert_true(r.session().value().user_id == _id(10 + n % 8), "live session " + String(n))


def test_failed_draw_writes_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var short = _Scripted(0, short=True)
    var got = String(OK)
    try:
        _ = store.mint[Rt, _Scripted](reactor, short, _id(1), _id(10), T0, SESSION_LIFETIME_US)
    except e:
        got = String(e)
    assert_equal(got, "LoginTokenError: entropy returned 31 bytes, wanted 32")
    assert_false(store.get[Rt](reactor, _id(1)).__bool__(), "a short draw writes no session")
    var failing = _Scripted(0, fail=True)
    got = String(OK)
    try:
        _ = store.mint[Rt, _Scripted](reactor, failing, _id(1), _id(10), T0, SESSION_LIFETIME_US)
    except e:
        got = String(e)
    assert_equal(got, "test entropy: unavailable")
    assert_false(store.get[Rt](reactor, _id(1)).__bool__(), "a failed draw writes no session")


def test_taken_id_is_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _mint(store, reactor, 0, 1, 10)
    var refused = False
    try:
        _ = _mint(store, reactor, 100, 1, 11)
    except:
        refused = True
    assert_true(refused, "a mint under a taken id raises")
    var row = _row(store, reactor, 1)
    assert_equal(row.token_hash, BEARER_0_SHA256, "the stored session keeps its hash")
    assert_true(row.user_id == _id(10))
    assert_equal(_answer(store, reactor, first.as_str(), T0), _valid(1))


def test_two_mints_differ() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var a = _mint(store, reactor, 0, 1, 10)
    var b = _mint(store, reactor, 1, 2, 10)
    assert_true(a.as_str() != b.as_str())
    assert_true(_row(store, reactor, 1).token_hash != _row(store, reactor, 2).token_hash)
    assert_equal(_row(store, reactor, 2).token_hash, hash_token(b.as_str()))
    assert_equal(_answer(store, reactor, a.as_str(), T0), _valid(1))
    assert_equal(_answer(store, reactor, b.as_str(), T0), _valid(2))


def test_unexpected_revoked_value_is_revoked() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10)
    var params = List[DbValue]()
    params.append(DbValue.int8(Int64(2)))
    _ = db_blocking_execute(store.database(), String("UPDATE session SET revoked = ?1"), params^)
    assert_true(_row(store, reactor, 1).revoked, "2 reads as revoked")
    assert_equal(_answer(store, reactor, token.as_str(), T0), "invalid")


def test_resolution_names() raises:
    var row = Session(
        id=_id(1),
        user_id=_id(10),
        token_hash=String(BEARER_0_SHA256),
        created_at=T0,
        expires_at=T0 + 1,
        last_seen_at=T0,
        revoked=False,
        version=Int64(1),
    )
    var valid = SessionResolution.valid(row^)
    assert_equal(valid.name(), "valid")
    assert_true(valid.is_valid())
    assert_false(valid.is_expired())
    assert_true(valid.session().value().id == _id(1), "only valid carries a session")
    assert_false(SessionResolution.invalid().session().__bool__())
    assert_equal(SessionResolution.invalid().name(), "invalid")
    assert_equal(SessionResolution.expired().name(), "expired")
    assert_false(SessionResolution.invalid().is_valid())
    assert_false(SessionResolution.invalid().is_expired())
    assert_true(SessionResolution.expired().is_expired())
    assert_false(SessionResolution.expired().is_valid())


def main() raises:
    test_mint_returns_the_bearer_once_and_keeps_its_hash()
    test_stored_hash_is_not_a_usable_bearer()
    test_resolve_valid_carries_the_session()
    test_unknown_bearer_is_invalid()
    test_expiry_at_expires_at()
    test_revoked_is_invalid_never_expired()
    test_touch_sets_last_seen_and_nothing_else()
    test_revoke_is_idempotent()
    test_revoke_one_spares_the_users_other_sessions()
    test_revoke_all_for_user()
    test_sessions_of_many_users_stay_apart()
    test_failed_draw_writes_nothing()
    test_taken_id_is_refused()
    test_two_mints_differ()
    test_unexpected_revoked_value_is_revoked()
    test_resolution_names()
    print("PASS auth_store test_session_store")

# =============================================================================
# test_api_key_store.mojo -- ApiKeyStore on an in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs, times fixed integers, and a key's bytes come from a
# scripted entropy: nothing reads a clock or the system CSPRNG.
#
#   test_mint_returns_the_key_once_and_keeps_its_hash
#       the key is `ak_` and the 32 drawn bytes in lowercase hex; the row
#       holds the SHA-256 of the whole key, never the key; the key reads back
#       with its principal, constraints, label, the display prefix `ak_` and
#       8 hex characters, created_at at now, expires_at at now plus the
#       lifetime, live, at version 1
#   test_stored_hash_is_not_a_usable_key
#       the stored hash, bare or behind `ak_`, resolves to nothing
#   test_lifetime_is_more_than_0_and_at_most_90_days
#       a lifetime of exactly 90 days mints; 90 days and 1 microsecond, 0 and
#       a negative lifetime are refused with ERR_API_KEY_LIFETIME before any
#       byte is drawn, and nothing is written
#   test_expiry_at_resolve
#       one microsecond before expires_at the key resolves; at expires_at and
#       after it resolves to nothing, while `get` still shows it
#   test_unknown_keys_resolve_to_nothing
#       an empty bearer, another key, the same bytes with no prefix (a
#       session bearer), the prefix in upper case and a dotted token each
#       resolve to nothing
#   test_revoke_by_id_is_idempotent
#       a revoke by id makes the key resolve to nothing, marks it revoked and
#       moves its version by one, and leaves another key of the same
#       principal live; a second revoke and a revoke of an unknown id raise
#       nothing and change nothing
#   test_revoke_all_sessions_spares_api_keys
#       on one database, revoking every session of a user ends the user's
#       session and leaves the user's API key live and unwritten
#   test_mask_is_checked_at_mint
#       -1, 0 and the mask of every capability mint and read back as given;
#       -2, the lowest negative value, a bit at the capability count and the
#       top bit are refused with ERR_API_KEY_MASK before any byte is drawn,
#       and nothing is written
#   test_scope_reads_back_and_nil_is_refused
#       no scope reads back as none, a scope reads back as itself, and a
#       scope that is the nil UUID is refused with ERR_API_KEY_NIL_SCOPE
#   test_list_shows_prefix_and_label_never_the_hash
#       an organization's list holds its keys in id order, a revoked and an
#       expired one included, each with its prefix and label; no listed text
#       holds the key or its hash; a scope narrows the list to that scope's
#       keys; another organization's keys and an unknown organization's
#       list are apart
#   test_failed_draw_writes_nothing
#       an entropy that returns a short draw, or fails, makes mint raise with
#       nothing written
#   test_taken_id_is_refused
#       a mint under an id that exists raises; the stored key still resolves
#       and the refused one does not
#   test_unexpected_revoked_value_is_revoked
#       a stored revoked value no writer produces (2) resolves to nothing
#   test_display_prefix
#       the display prefix is the first 11 bytes, and all of a shorter text
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db_sqlite import SqliteDatabase
from login_tokens import ApiKeyToken, TokenEntropy, hash_token

from auth_store import (
    API_KEY_MAX_LIFETIME_US,
    ApiKeyInfo,
    ApiKeyStore,
    CAPABILITY_COUNT,
    ERR_API_KEY_LIFETIME,
    ERR_API_KEY_MASK,
    ERR_API_KEY_NIL_SCOPE,
    KEY_MASK_UNCONSTRAINED,
    KeyConstraints,
    SESSION_LIFETIME_US,
    SessionStore,
    api_key_display_prefix,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = ApiKeyStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime HOUR_US: Int64 = 3600 * 1_000_000
comptime DAY_US: Int64 = 24 * HOUR_US

# `ak_` and bytes 0x00 to 0x1f in hex, the same bytes with no prefix, and
# the SHA-256 of the whole key.
comptime KEY_0 = "ak_000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
comptime BODY_0 = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
comptime KEY_0_SHA256 = "c4bc36b977fb1a5e680739a21324d172138c7ccad08e3f2addc54cc2ecd62104"


struct _Scripted(TokenEntropy):
    """Byte i of a draw is `start + i` (mod 256); with `short`, each draw is
    one byte short; with `fail`, each draw raises. `draws` counts the
    draws."""

    var start: Int
    var short: Bool
    var fail: Bool
    var draws: Int

    def __init__(out self, start: Int, short: Bool = False, fail: Bool = False):
        self.start = start
        self.short = short
        self.fail = fail
        self.draws = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        self.draws += 1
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


def _wide(org: Int) raises -> KeyConstraints:
    """Organization `_id(org)`, no scope, no capability narrowing."""
    return KeyConstraints(org=_id(org), scope=Optional[Uuid](), capability_mask=KEY_MASK_UNCONSTRAINED)


def _mint(
    mut store: Store,
    mut reactor: Reactor[Rt.Sink],
    start: Int,
    id: Int,
    user: Int,
    constraints: KeyConstraints,
    lifetime_us: Int64,
) raises -> ApiKeyToken:
    """Key `_id(id)` for principal `_id(user)`, minted at T0, labelled
    `key <id>`, from bytes `start`, `start + 1`, ..."""
    var entropy = _Scripted(start)
    return store.mint[Rt, _Scripted](
        reactor, entropy, _id(id), _id(user), constraints, "key " + String(id), T0, lifetime_us
    )


def _info(mut store: Store, mut reactor: Reactor[Rt.Sink], id: Int) raises -> ApiKeyInfo:
    return store.get[Rt](reactor, _id(id)).value().copy()


def _resolves_to(mut store: Store, mut reactor: Reactor[Rt.Sink], bearer: String, now_us: Int64) raises -> String:
    """The key id `bearer` resolves to at `now_us`, or `none`."""
    var got = store.resolve[Rt](reactor, bearer, now_us)
    if not got:
        return String("none")
    return got.value().id.to_hyphenated()


def _key_rows(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int:
    var rows = store.database().query[Rt](reactor, String("SELECT id FROM api_key"), List[DbValue]())
    return rows.__len__()


def _mint_refusal(
    mut store: Store, mut reactor: Reactor[Rt.Sink], constraints: KeyConstraints, lifetime_us: Int64
) raises -> String:
    """What a mint of key `_id(99)` with these arguments raised (`ok` when it
    minted), and that no byte was drawn when it raised."""
    var entropy = _Scripted(0)
    try:
        _ = store.mint[Rt, _Scripted](reactor, entropy, _id(99), _id(10), constraints, "refused", T0, lifetime_us)
    except e:
        assert_equal(entropy.draws, 0, "a refused mint draws nothing")
        return String(e)
    return String(OK)


def test_mint_returns_the_key_once_and_keeps_its_hash() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var scoped = KeyConstraints(org=_id(20), scope=Optional[Uuid](_id(30)), capability_mask=Int64(5))
    var token = _mint(store, reactor, 0, 1, 10, scoped, DAY_US)
    assert_equal(token.as_str(), KEY_0)
    assert_equal(token.hashed(), KEY_0_SHA256)
    var rows = store.database().query[Rt](reactor, String("SELECT key_hash FROM api_key"), List[DbValue]())
    assert_equal(rows.__len__(), 1)
    assert_equal(rows.row(0).get_text(0), KEY_0_SHA256, "the row keeps the SHA-256 of the whole key")
    var info = _info(store, reactor, 1)
    assert_true(info.user_id == _id(10), "the key names its principal")
    assert_true(info.constraints.org == _id(20))
    assert_true(info.constraints.scope.value() == _id(30))
    assert_equal(info.constraints.capability_mask, Int64(5))
    assert_equal(info.prefix, "ak_00010203", "the prefix and 8 hex characters")
    assert_equal(info.label, "key 1")
    assert_equal(info.created_at, T0)
    assert_equal(info.expires_at, T0 + DAY_US)
    assert_false(info.revoked)
    assert_equal(info.version, Int64(1))


def test_stored_hash_is_not_a_usable_key() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    assert_equal(_resolves_to(store, reactor, KEY_0_SHA256, T0), "none", "the hash is not a key")
    assert_equal(_resolves_to(store, reactor, "ak_" + KEY_0_SHA256, T0), "none", "nor the hash behind the prefix")


def test_lifetime_is_more_than_0_and_at_most_90_days() raises:
    assert_equal(API_KEY_MAX_LIFETIME_US, Int64(90) * DAY_US, "the limit is 90 days")
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10, _wide(20), API_KEY_MAX_LIFETIME_US)
    assert_equal(_info(store, reactor, 1).expires_at, T0 + API_KEY_MAX_LIFETIME_US, "exactly 90 days mints")
    var refused = List[Int64]()
    refused.append(API_KEY_MAX_LIFETIME_US + 1)
    refused.append(Int64(0))
    refused.append(Int64(-1))
    for i in range(len(refused)):
        assert_equal(
            _mint_refusal(store, reactor, _wide(20), refused[i]),
            String(ERR_API_KEY_LIFETIME),
            "lifetime " + String(refused[i]),
        )
    assert_equal(_key_rows(store, reactor), 1, "a refused mint writes nothing")


def test_expiry_at_resolve() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    var expires = T0 + DAY_US
    assert_equal(_resolves_to(store, reactor, token.as_str(), T0), _id(1).to_hyphenated())
    assert_equal(_resolves_to(store, reactor, token.as_str(), expires - 1), _id(1).to_hyphenated())
    assert_equal(_resolves_to(store, reactor, token.as_str(), expires), "none", "now >= expires_at is expired")
    assert_equal(_resolves_to(store, reactor, token.as_str(), expires + HOUR_US), "none")
    assert_true(store.get[Rt](reactor, _id(1)).__bool__(), "an expired key is still there to list")


def test_unknown_keys_resolve_to_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    var unknown = List[String]()
    unknown.append(String(""))
    unknown.append(String(KEY_0).replace("1f", "20"))
    unknown.append(String(BODY_0))
    unknown.append("AK_" + String(BODY_0))
    unknown.append(String("eyJhbGciOiJFUzI1NiJ9.e30.c2ln"))
    for i in range(len(unknown)):
        assert_equal(_resolves_to(store, reactor, unknown[i], T0), "none", "unknown bearer " + String(i))


def test_revoke_by_id_is_idempotent() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    var other = _mint(store, reactor, 100, 2, 10, _wide(20), DAY_US)
    store.revoke[Rt](reactor, _id(1))
    assert_equal(_resolves_to(store, reactor, token.as_str(), T0), "none", "a revoked key resolves to nothing")
    var info = _info(store, reactor, 1)
    assert_true(info.revoked)
    assert_equal(info.version, Int64(2), "the revoke moves the version by one")
    assert_equal(
        _resolves_to(store, reactor, other.as_str(), T0),
        _id(2).to_hyphenated(),
        "the principal's other key stays live",
    )
    store.revoke[Rt](reactor, _id(1))
    assert_equal(_info(store, reactor, 1).version, Int64(2), "a second revoke writes nothing")
    store.revoke[Rt](reactor, _id(77))
    assert_false(store.get[Rt](reactor, _id(77)).__bool__(), "revoking an unknown id creates nothing")
    assert_equal(_info(store, reactor, 2).version, Int64(1), "and changes no other key")


def test_revoke_all_sessions_spares_api_keys() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var keys = _store()
    var token = _mint(keys, reactor, 0, 1, 10, _wide(20), DAY_US)
    var sessions = SessionStore[SqliteDatabase](keys^.into_database())
    var entropy = _Scripted(100)
    var bearer = sessions.mint[Rt, _Scripted](reactor, entropy, _id(5), _id(10), T0, SESSION_LIFETIME_US)
    sessions.revoke_all_for_user[Rt](reactor, _id(10))
    assert_equal(sessions.resolve[Rt](reactor, bearer.as_str(), T0).name(), "invalid", "the session is revoked")
    var after = Store(sessions^.into_database())
    assert_equal(
        _resolves_to(after, reactor, token.as_str(), T0),
        _id(1).to_hyphenated(),
        "the user's API key still resolves",
    )
    var info = _info(after, reactor, 1)
    assert_false(info.revoked)
    assert_equal(info.version, Int64(1), "the API key was not written")


def test_mask_is_checked_at_mint() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var accepted = List[Int64]()
    accepted.append(KEY_MASK_UNCONSTRAINED)
    accepted.append(Int64(0))
    accepted.append((Int64(1) << Int64(CAPABILITY_COUNT)) - 1)
    for i in range(len(accepted)):
        var c = KeyConstraints(org=_id(20), scope=Optional[Uuid](), capability_mask=accepted[i])
        _ = _mint(store, reactor, i, i + 1, 10, c, DAY_US)
        assert_equal(_info(store, reactor, i + 1).constraints.capability_mask, accepted[i], "mask " + String(accepted[i]))
    var refused = List[Int64]()
    refused.append(Int64(-2))
    refused.append(Int64(-9223372036854775807) - 1)
    refused.append(Int64(1) << Int64(CAPABILITY_COUNT))
    refused.append(Int64(1) << Int64(62))
    for i in range(len(refused)):
        var c = KeyConstraints(org=_id(20), scope=Optional[Uuid](), capability_mask=refused[i])
        assert_equal(_mint_refusal(store, reactor, c, DAY_US), String(ERR_API_KEY_MASK), "mask " + String(refused[i]))
    assert_equal(_key_rows(store, reactor), len(accepted), "a refused mask writes nothing")


def test_scope_reads_back_and_nil_is_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    assert_false(_info(store, reactor, 1).constraints.scope.__bool__(), "no scope reads back as none")
    var scoped = KeyConstraints(org=_id(20), scope=Optional[Uuid](_id(30)), capability_mask=KEY_MASK_UNCONSTRAINED)
    _ = _mint(store, reactor, 100, 2, 10, scoped, DAY_US)
    assert_true(_info(store, reactor, 2).constraints.scope.value() == _id(30), "a scope reads back as itself")
    var nil = KeyConstraints(org=_id(20), scope=Optional[Uuid](Uuid()), capability_mask=KEY_MASK_UNCONSTRAINED)
    assert_equal(_mint_refusal(store, reactor, nil, DAY_US), String(ERR_API_KEY_NIL_SCOPE))
    assert_equal(_key_rows(store, reactor), 2, "the nil scope writes nothing")


def _listed(keys: List[ApiKeyInfo]) -> String:
    var out = String()
    for i in range(len(keys)):
        if i > 0:
            out += ","
        out += keys[i].prefix + " " + keys[i].label
    return out^


def test_list_shows_prefix_and_label_never_the_hash() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var scoped = KeyConstraints(org=_id(20), scope=Optional[Uuid](_id(30)), capability_mask=Int64(1))
    var a = _mint(store, reactor, 0x10, 3, 10, _wide(20), DAY_US)
    var b = _mint(store, reactor, 0x20, 1, 11, scoped, DAY_US)
    var c = _mint(store, reactor, 0x30, 2, 10, _wide(20), HOUR_US)
    _ = _mint(store, reactor, 0x40, 4, 12, _wide(21), DAY_US)
    store.revoke[Rt](reactor, _id(3))
    var listed = store.list_keys[Rt](reactor, _id(20), Optional[Uuid]())
    assert_equal(
        _listed(listed),
        "ak_20212223 key 1,ak_30313233 key 2,ak_10111213 key 3",
        "in id order, the revoked and the soon expired one included",
    )
    assert_true(listed[2].revoked, "the revoked key is listed as revoked")
    var tokens = List[String]()
    tokens.append(a.as_str())
    tokens.append(b.as_str())
    tokens.append(c.as_str())
    var text = _listed(listed)
    for i in range(len(tokens)):
        assert_true(tokens[i] not in text, "no listed text holds a key")
        assert_true(
            hash_token(tokens[i]) not in text, "no listed text holds a hash"
        )
    assert_equal(
        _listed(store.list_keys[Rt](reactor, _id(20), Optional[Uuid](_id(30)))),
        "ak_20212223 key 1",
        "a scope narrows the list",
    )
    assert_equal(_listed(store.list_keys[Rt](reactor, _id(21), Optional[Uuid]())), "ak_40414243 key 4")
    assert_equal(len(store.list_keys[Rt](reactor, _id(22), Optional[Uuid]())), 0, "an unknown organization lists none")


def test_failed_draw_writes_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var short = _Scripted(0, short=True)
    var failing = _Scripted(0, fail=True)
    var raised = 0
    try:
        _ = store.mint[Rt, _Scripted](reactor, short, _id(1), _id(10), _wide(20), "short", T0, DAY_US)
    except:
        raised += 1
    try:
        _ = store.mint[Rt, _Scripted](reactor, failing, _id(2), _id(10), _wide(20), "failing", T0, DAY_US)
    except:
        raised += 1
    assert_equal(raised, 2, "both mints raise")
    assert_equal(_key_rows(store, reactor), 0, "neither writes a row")


def test_taken_id_is_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    var raised = False
    var entropy = _Scripted(100)
    try:
        _ = store.mint[Rt, _Scripted](reactor, entropy, _id(1), _id(11), _wide(21), "again", T0, DAY_US)
    except:
        raised = True
    assert_true(raised, "a taken id is refused")
    assert_equal(_resolves_to(store, reactor, first.as_str(), T0), _id(1).to_hyphenated())
    assert_true(_info(store, reactor, 1).user_id == _id(10), "the stored key is unchanged")
    var again = _Scripted(100)
    var refused = ApiKeyToken.generate(again)
    assert_equal(_resolves_to(store, reactor, refused.as_str(), T0), "none", "the refused key does not resolve")


def test_unexpected_revoked_value_is_revoked() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var token = _mint(store, reactor, 0, 1, 10, _wide(20), DAY_US)
    _ = store.database().execute[Rt](reactor, String("UPDATE api_key SET revoked = 2"), List[DbValue]())
    assert_equal(_resolves_to(store, reactor, token.as_str(), T0), "none", "any revoked value but 0 ends the key")
    assert_true(_info(store, reactor, 1).revoked)


def test_display_prefix() raises:
    assert_equal(api_key_display_prefix(KEY_0), "ak_00010203")
    assert_equal(api_key_display_prefix("ak_12"), "ak_12", "a shorter text is shown whole")
    assert_equal(api_key_display_prefix(""), "")


def main() raises:
    test_mint_returns_the_key_once_and_keeps_its_hash()
    test_stored_hash_is_not_a_usable_key()
    test_lifetime_is_more_than_0_and_at_most_90_days()
    test_expiry_at_resolve()
    test_unknown_keys_resolve_to_nothing()
    test_revoke_by_id_is_idempotent()
    test_revoke_all_sessions_spares_api_keys()
    test_mask_is_checked_at_mint()
    test_scope_reads_back_and_nil_is_refused()
    test_list_shows_prefix_and_label_never_the_hash()
    test_failed_draw_writes_nothing()
    test_taken_id_is_refused()
    test_unexpected_revoked_value_is_revoked()
    test_display_prefix()
    print("PASS auth_store test_api_key_store")

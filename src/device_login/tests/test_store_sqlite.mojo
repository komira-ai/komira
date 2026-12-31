# =============================================================================
# test_store_sqlite.mojo -- DeviceLoginStore's requests on an in-memory
#   db_sqlite database: the migration chain, authorize, poll, approve, deny.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs, times fixed integers and the entropy scripted: nothing
# reads a clock or the system's randomness.
#
#   test_migration_chain_applies_once
#       the chain applies every step on an empty database, a second run
#       applies none, the tables it creates are exactly device_login_tables(),
#       and a migrated database takes `migrate` again and keeps its rows
#   test_authorize_stores_only_hashes
#       the device code is 64 hex characters and the user code XXXX-XXXX;
#       the request reads back pending with both hashes, the label, the
#       device key, no approver, expiry 300 s on and the authorize as its
#       last poll; no column holds either code; the answer's exact JSON
#   test_poll_answers_through_the_store
#       a missing code is invalid_request; an unknown code, the code in
#       upper case and a stored hash presented as the code are
#       expired_token; right after the authorize, slow_down; at 5 s,
#       authorization_pending, which stamps the last poll; 2 s later
#       slow_down, which stamps it again; at expiry expired_token, and no
#       stamp moves after it
#   test_each_approve_row
#       a missing code (422) and an unknown code (404) write nothing, nor do
#       the code in lower case, without its hyphen or with a space; an
#       expired request (409) stays pending; a pending one is done (200),
#       authorized, with the approver, the approver key and the time; a
#       second approve by another user is unchanged and keeps the first
#       approver; approving a denied request is a conflict (409)
#   test_each_deny_row
#       the deny's rows: missing, unknown, expired (stays pending), pending
#       done and denied with no approver, a second deny unchanged, denying
#       an authorized request a conflict that leaves it authorized; a denied
#       request polls access_denied
#   test_tokens_are_not_minted_at_approval
#       after the approve no refresh token row exists; the poll mints them
#   test_user_code_collision_draws_again
#       a new user code another request holds is drawn again with a new
#       device code; when every attempt collides, ERR_USER_CODE_TAKEN and
#       nothing is written; a device id that exists is refused by the
#       database and the stored request is unchanged
#   test_public_keys_pass_through
#       a device key and an approver key with quotes, a backslash and
#       non-ASCII text are stored and read back unchanged
#   test_row_round_trip
#       a request with every field set (an approver, both keys, every time)
#       written by the row encoder reads back field for field
#   test_unknown_stored_status_is_an_error
#       a stored status the package does not know raises ERR_UNKNOWN_STATUS
#       naming it, on read, on poll, on approve and on deny, and is never
#       answered
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbRows, DbValue, MigrationRunner, Uuid, from_hyphenated
from db_sqlite import SqliteDatabase
from login_tokens import TokenEntropy, hash_token

from device_login.rows import request_to_row
from device_login.schema import request_cols
from device_login import (
    DEVICE_AUTHORIZED,
    DEVICE_CODE_TTL_US,
    DEVICE_DENIED,
    DEVICE_LOGIN_MIGRATION_LEDGER,
    DEVICE_PENDING,
    ERR_UNKNOWN_STATUS,
    ERR_USER_CODE_TAKEN,
    POLL_INTERVAL_US,
    REFRESH_TOKENS,
    DecisionAnswer,
    DeviceAuthorization,
    DeviceLoginStore,
    DeviceRequest,
    PollAnswer,
    device_login_migrations,
    device_login_tables,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = DeviceLoginStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime S: Int64 = 1_000_000


struct Script(TokenEntropy):
    """A draw of more than one byte starts with the draw's number (two
    bytes) and runs on from it, so no two such draws are equal. One-byte
    draws (the user code's) take `narrow` in order, then 0, 1, ..., 247
    and round again."""

    var draws: Int
    var narrow: List[UInt8]
    var at: Int
    var counter: Int

    def __init__(out self, var narrow: List[UInt8] = List[UInt8]()):
        self.draws = 0
        self.narrow = narrow^
        self.at = 0
        self.counter = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        if count == 1:
            if self.at < len(self.narrow):
                out.append(self.narrow[self.at])
                self.at += 1
            else:
                out.append(UInt8(self.counter % 248))
                self.counter += 1
            return out^
        self.draws += 1
        out.append(UInt8(self.draws % 256))
        out.append(UInt8(self.draws // 256))
        for i in range(2, count):
            out.append(UInt8((self.draws + i) % 256))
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


def _auth(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, n: Int) raises -> DeviceAuthorization:
    """A request for device `_id(n)` at T0, labelled `device-<n>` with key
    `key-<n>`."""
    return store.authorize[Rt](reactor, e, _id(n), "key-" + String(n), "device-" + String(n), T0)


def _hex64(c: StaticString) -> String:
    var out = String()
    for _ in range(64):
        out += c
    return out^


def _bytes(*values: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def _same(bytes: List[UInt8], text: String) -> Bool:
    var t = text.as_bytes()
    if len(bytes) != len(t):
        return False
    for i in range(len(bytes)):
        if bytes[i] != t[i]:
            return False
    return True


def _stored_anywhere(mut store: Store, mut reactor: Reactor[Rt.Sink], value: String) raises -> Bool:
    """True when any column of any row of the two tables holds `value`."""
    var tables = device_login_tables()
    for t in range(len(tables)):
        var rows = store.database().query[Rt](reactor, "SELECT * FROM " + tables[t], List[DbValue]())
        for i in range(rows.__len__()):
            ref r = rows.row(i)
            for c in range(r.col_count()):
                if not r.is_null(c) and _same(r.raw_bytes(c), value):
                    return True
    return False


def _count(mut store: Store, mut reactor: Reactor[Rt.Sink], table: StaticString) raises -> Int:
    var rows = store.database().query[Rt](reactor, "SELECT * FROM " + String(table), List[DbValue]())
    return rows.__len__()


def _state(mut store: Store, mut reactor: Reactor[Rt.Sink], n: Int) raises -> String:
    """`<status>/<last_polled_at - T0>/<decided_at - T0 or 0>` of device
    `_id(n)`, or `none`."""
    var got = store.get_request[Rt](reactor, _id(n))
    if not got:
        return String("none")
    ref r = got.value()
    var decided = r.decided_at - T0 if r.decided_at != 0 else Int64(0)
    return r.status_name() + "/" + String(r.last_polled_at - T0) + "/" + String(decided)


def test_migration_chain_applies_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(DEVICE_LOGIN_MIGRATION_LEDGER)
    )
    var steps = device_login_migrations()
    assert_equal(runner.run[Rt](reactor, steps), len(steps), "every step applies on an empty database")
    assert_equal(runner.run[Rt](reactor, steps), 0, "a second run applies nothing")
    assert_equal(runner.current_version[Rt](reactor), len(steps))
    var rows = runner.db().query[Rt](
        reactor,
        String(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            " AND name != '_komira_device_login_migrations' ORDER BY name"
        ),
        List[DbValue](),
    )
    var created = String()
    for i in range(rows.__len__()):
        created += rows.row(i).get_text(0) + "\n"
    var declared = device_login_tables()
    var listed = String()
    for i in range(len(declared)):
        listed += declared[i] + "\n"
    assert_equal(created, listed, "the chain creates exactly device_login_tables()")
    var store = Store(migrate[Rt, SqliteDatabase](runner^.into_db(), reactor))
    var e = Script()
    _ = _auth(store, reactor, e, 1)
    var again = Store(migrate[Rt, SqliteDatabase](store^.into_database(), reactor))
    assert_true(again.get_request[Rt](reactor, _id(1)).__bool__(), "a re-run keeps the rows")


def test_authorize_stores_only_hashes() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script(_bytes(0, 1, 2, 3, 4, 5, 6, 7))
    var a = _auth(store, reactor, e, 1)
    assert_equal(a.user_code, "ABCD-EFGH")
    assert_equal(a.device_code.byte_length(), 64)
    assert_equal(a.device_code, "01" + "00" + "030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20")
    var got = store.get_request[Rt](reactor, _id(1))
    assert_true(got.__bool__())
    ref r = got.value()
    assert_equal(r.device_id.to_hyphenated(), _id(1).to_hyphenated())
    assert_equal(r.status, DEVICE_PENDING)
    assert_equal(r.device_code_hash, hash_token(a.device_code))
    assert_equal(r.user_code_hash, hash_token(a.user_code))
    assert_equal(r.device_label, "device-1")
    assert_equal(r.device_public_key, "key-1")
    assert_equal(r.approver_public_key, "")
    assert_false(r.approver_user_id.__bool__())
    assert_equal(r.created_at, T0)
    assert_equal(r.expires_at, T0 + 300 * S)
    assert_equal(r.last_polled_at, T0)
    assert_equal(r.decided_at, Int64(0))
    assert_equal(r.redeemed_at, Int64(0))
    assert_equal(r.family_revoked_at, Int64(0))
    assert_equal(a.request.user_code_hash, r.user_code_hash, "the request handed back is the one stored")
    assert_false(_stored_anywhere(store, reactor, a.device_code), "no column holds the device code")
    assert_false(_stored_anywhere(store, reactor, a.user_code), "no column holds the user code")
    assert_true(_stored_anywhere(store, reactor, hash_token(a.user_code)), "the scan finds what is stored")
    assert_equal(
        a.response("https://login.example/device").render(),
        String('{"device_code":"')
        + a.device_code
        + '","user_code":"ABCD-EFGH","verification_uri":"https://login.example/device",'
        + '"verification_uri_complete":"https://login.example/device?c=ABCD-EFGH",'
        + '"expires_in":300,"interval":5}',
    )


def _poll(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, code: String, now: Int64) raises -> String:
    var got = store.poll[Rt](reactor, e, code, now)
    assert_equal(got.tokens.__bool__(), got.answer.is_issued(), "tokens come only with issued")
    return got.answer.name()


def test_poll_answers_through_the_store() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e, 1)
    assert_equal(_poll(store, reactor, e, "", T0 + 9 * S), "invalid_request")
    assert_equal(_poll(store, reactor, e, _hex64("f"), T0 + 9 * S), "expired_token")
    assert_equal(_poll(store, reactor, e, a.device_code.upper(), T0 + 9 * S), "expired_token")
    assert_equal(_poll(store, reactor, e, hash_token(a.device_code), T0 + 9 * S), "expired_token")
    assert_equal(_state(store, reactor, 1), "pending/0/0", "a refused code stamps nothing")
    assert_equal(_poll(store, reactor, e, a.device_code, T0 + 1), "slow_down")
    assert_equal(_state(store, reactor, 1), "pending/1/0", "slow_down stamps the poll")
    assert_equal(_poll(store, reactor, e, a.device_code, T0 + 1 + POLL_INTERVAL_US), "authorization_pending")
    assert_equal(_state(store, reactor, 1), "pending/5000001/0")
    assert_equal(_poll(store, reactor, e, a.device_code, T0 + 7 * S), "slow_down")
    assert_equal(_state(store, reactor, 1), "pending/7000000/0")
    assert_equal(_poll(store, reactor, e, a.device_code, T0 + DEVICE_CODE_TTL_US), "expired_token")
    assert_equal(_state(store, reactor, 1), "pending/7000000/0", "an expired poll stamps nothing")


def _approve(mut store: Store, mut reactor: Reactor[Rt.Sink], code: String, user: Int, now: Int64) raises -> String:
    var got = store.approve[Rt](reactor, code, _id(user), "web-" + String(user), now)
    assert_equal(got.request.__bool__(), got.answer.is_success(), "the request comes only with a success")
    return got.answer.name() + " " + String(got.answer.http_status())


def _deny(mut store: Store, mut reactor: Reactor[Rt.Sink], code: String, now: Int64) raises -> String:
    var got = store.deny[Rt](reactor, code, now)
    assert_equal(got.request.__bool__(), got.answer.is_success(), "the request comes only with a success")
    return got.answer.name() + " " + String(got.answer.http_status())


def test_each_approve_row() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script(_bytes(0, 1, 2, 3, 4, 5, 6, 7))
    var a = _auth(store, reactor, e, 1)
    assert_equal(a.user_code, "ABCD-EFGH")
    var now = T0 + 10 * S
    assert_equal(_approve(store, reactor, "", 100, now), "missing_code 422")
    assert_equal(_approve(store, reactor, "ZZZZ-ZZZZ", 100, now), "unknown_code 404")
    assert_equal(_approve(store, reactor, "abcd-efgh", 100, now), "unknown_code 404")
    assert_equal(_approve(store, reactor, "ABCDEFGH", 100, now), "unknown_code 404")
    assert_equal(_approve(store, reactor, "ABCD-EFGH ", 100, now), "unknown_code 404")
    assert_equal(_approve(store, reactor, hash_token(a.user_code), 100, now), "unknown_code 404")
    assert_equal(_approve(store, reactor, a.user_code, 100, T0 + DEVICE_CODE_TTL_US), "expired 409")
    assert_equal(_state(store, reactor, 1), "pending/0/0", "the refusals wrote nothing")

    var done = store.approve[Rt](reactor, a.user_code, _id(100), "web-100", now)
    assert_equal(done.answer.name(), "done")
    ref r = done.request.value()
    assert_equal(r.device_id.to_hyphenated(), _id(1).to_hyphenated())
    assert_equal(r.device_label, "device-1")
    assert_equal(r.status_name(), "authorized")
    assert_equal(r.approver_user_id.value().to_hyphenated(), _id(100).to_hyphenated())
    assert_equal(r.approver_public_key, "web-100")
    assert_equal(r.decided_at, now)
    assert_equal(_state(store, reactor, 1), "authorized/0/10000000")

    var again = store.approve[Rt](reactor, a.user_code, _id(200), "web-200", now + S)
    assert_equal(again.answer.name(), "unchanged")
    assert_equal(again.request.value().approver_user_id.value().to_hyphenated(), _id(100).to_hyphenated(), "the first approver stays")
    assert_equal(again.request.value().approver_public_key, "web-100")
    var stored = store.get_request[Rt](reactor, _id(1))
    assert_equal(stored.value().approver_user_id.value().to_hyphenated(), _id(100).to_hyphenated())
    assert_equal(stored.value().approver_public_key, "web-100")
    assert_equal(stored.value().decided_at, now, "an unchanged approve writes nothing")

    var b = _auth(store, reactor, e, 2)
    assert_equal(_deny(store, reactor, b.user_code, now), "done 200")
    assert_equal(_approve(store, reactor, b.user_code, 100, now), "conflict 409")
    assert_equal(_state(store, reactor, 2), "denied/0/10000000")


def test_each_deny_row() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e, 1)
    var now = T0 + 10 * S
    assert_equal(_deny(store, reactor, "", now), "missing_code 422")
    assert_equal(_deny(store, reactor, "ZZZZ-ZZZZ", now), "unknown_code 404")
    assert_equal(_deny(store, reactor, a.user_code.lower(), now), "unknown_code 404")
    assert_equal(_deny(store, reactor, a.user_code, T0 + DEVICE_CODE_TTL_US), "expired 409")
    assert_equal(_state(store, reactor, 1), "pending/0/0")

    var done = store.deny[Rt](reactor, a.user_code, now)
    assert_equal(done.answer.name(), "done")
    assert_equal(done.request.value().status_name(), "denied")
    assert_false(done.request.value().approver_user_id.__bool__(), "a deny records no approver")
    assert_equal(_deny(store, reactor, a.user_code, now + S), "unchanged 200")
    assert_equal(_state(store, reactor, 1), "denied/0/10000000", "the second deny wrote nothing")
    assert_equal(_poll(store, reactor, e, a.device_code, now + S), "access_denied")

    var b = _auth(store, reactor, e, 2)
    assert_equal(_approve(store, reactor, b.user_code, 100, now), "done 200")
    assert_equal(_deny(store, reactor, b.user_code, now), "conflict 409")
    assert_equal(_state(store, reactor, 2), "authorized/0/10000000")


def test_tokens_are_not_minted_at_approval() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e, 1)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", T0 + S)
    assert_equal(_count(store, reactor, REFRESH_TOKENS), 0, "no refresh token at the approve")
    var got = store.poll[Rt](reactor, e, a.device_code, T0 + 2 * S)
    assert_equal(got.answer.name(), "issued")
    assert_equal(_count(store, reactor, REFRESH_TOKENS), 1, "the poll minted the refresh token")


def test_user_code_collision_draws_again() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script(_bytes(0, 1, 2, 3, 4, 5, 6, 7, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15))
    var a = _auth(store, reactor, e, 1)
    var b = _auth(store, reactor, e, 2)
    assert_equal(a.user_code, "ABCD-EFGH")
    assert_equal(b.user_code, "JKMN-PQRS", "the colliding code was drawn again")
    assert_true(a.device_code != b.device_code)
    assert_equal(_approve(store, reactor, b.user_code, 100, T0 + S), "done 200")
    assert_equal(_state(store, reactor, 1), "pending/0/0", "the other request is untouched")

    # Every attempt draws ABCD-EFGH, which request 1 holds.
    var same = List[UInt8]()
    for _ in range(3):
        for i in range(8):
            same.append(UInt8(i))
    var f = Script(same^)
    f.draws = 100
    var refused = String(OK)
    try:
        _ = _auth(store, reactor, f, 3)
    except err:
        refused = String(err)
    assert_equal(refused, String(ERR_USER_CODE_TAKEN))
    assert_equal(_state(store, reactor, 3), "none", "nothing was written")
    assert_equal(_count(store, reactor, "device_request"), 2)

    var g = Script()
    g.draws = 200
    g.counter = 16
    refused = String(OK)
    try:
        _ = store.authorize[Rt](reactor, g, _id(1), "other", "other", T0 + S)
    except err:
        refused = String(err)
    assert_true(refused != String(OK), "a device id that exists is refused")
    assert_true(refused != String(ERR_USER_CODE_TAKEN), "by the key constraint, not as a taken user code")
    assert_equal(_count(store, reactor, "device_request"), 2, "no second request was written")
    var kept = store.get_request[Rt](reactor, _id(1))
    assert_equal(kept.value().device_label, "device-1", "the stored request is unchanged")


def test_public_keys_pass_through() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var device_key = String('{"k":"x\\"y"} \\ é ✓')
    var approver_key = String("web\tkey\n'quoted'")
    var a = store.authorize[Rt](reactor, e, _id(1), device_key, "label é", T0)
    assert_equal(a.request.device_public_key, device_key)
    var done = store.approve[Rt](reactor, a.user_code, _id(100), approver_key, T0 + S)
    assert_equal(done.request.value().approver_public_key, approver_key)
    var stored = store.get_request[Rt](reactor, _id(1))
    assert_equal(stored.value().device_public_key, device_key)
    assert_equal(stored.value().approver_public_key, approver_key)
    assert_equal(stored.value().device_label, "label é")
    var got = store.poll[Rt](reactor, e, a.device_code, T0 + 2 * S)
    assert_equal(got.tokens.value().approver_public_key, approver_key)


def test_row_round_trip() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var full = DeviceRequest(
        device_id=_id(7),
        device_code_hash=hash_token("d"),
        user_code_hash=hash_token("u"),
        status=DEVICE_AUTHORIZED,
        device_label=String("label"),
        device_public_key=String("dk"),
        approver_public_key=String("ak"),
        approver_user_id=Optional[Uuid](_id(100)),
        created_at=T0,
        expires_at=T0 + 1,
        last_polled_at=T0 + 2,
        decided_at=T0 + 3,
        redeemed_at=T0 + 4,
        family_revoked_at=T0 + 5,
    )
    _ = store.database().put[Rt](reactor, String("device_request"), request_cols(), request_to_row(full))
    var got = store.get_request[Rt](reactor, _id(7))
    ref r = got.value()
    assert_equal(r.device_code_hash, full.device_code_hash)
    assert_equal(r.user_code_hash, full.user_code_hash)
    assert_equal(r.status, DEVICE_AUTHORIZED)
    assert_equal(r.device_label, "label")
    assert_equal(r.device_public_key, "dk")
    assert_equal(r.approver_public_key, "ak")
    assert_equal(r.approver_user_id.value().to_hyphenated(), _id(100).to_hyphenated())
    var times = String()
    for t in [r.created_at, r.expires_at, r.last_polled_at, r.decided_at, r.redeemed_at, r.family_revoked_at]:
        times += String(t - T0) + ","
    assert_equal(times, "0,1,2,3,4,5,")


def _raised(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, a: DeviceAuthorization, which: Int) -> String:
    try:
        if which == 0:
            _ = store.get_request[Rt](reactor, _id(1))
        elif which == 1:
            _ = store.poll[Rt](reactor, e, a.device_code, T0 + 9 * S)
        elif which == 2:
            _ = store.approve[Rt](reactor, a.user_code, _id(100), "", T0 + 9 * S)
        else:
            _ = store.deny[Rt](reactor, a.user_code, T0 + 9 * S)
    except err:
        return String(err)
    return String(OK)


def test_unknown_stored_status_is_an_error() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e, 1)
    var params = List[DbValue]()
    params.append(DbValue.uuid(_id(1).bytes()))
    _ = store.database().execute[Rt](reactor, String("UPDATE device_request SET status = 7 WHERE device_id = ?1"), params^)
    for which in range(4):
        assert_equal(_raised(store, reactor, e, a, which), String(ERR_UNKNOWN_STATUS) + "7")
    assert_equal(_count(store, reactor, REFRESH_TOKENS), 0, "nothing was issued")


def main() raises:
    test_migration_chain_applies_once()
    test_authorize_stores_only_hashes()
    test_poll_answers_through_the_store()
    test_each_approve_row()
    test_each_deny_row()
    test_tokens_are_not_minted_at_approval()
    test_user_code_collision_draws_again()
    test_public_keys_pass_through()
    test_row_round_trip()
    test_unknown_stored_status_is_an_error()
    print("PASS device_login test_store_sqlite")

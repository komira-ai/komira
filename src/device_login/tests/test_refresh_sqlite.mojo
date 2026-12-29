# =============================================================================
# test_refresh_sqlite.mojo -- DeviceLoginStore's tokens on an in-memory
#   db_sqlite database: the poll that redeems a request, and the refresh
#   family.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# A request is authorized at T0, approved at TA (10 s on) by user 100 with
# the approver key `web-key`, and polled at TP (20 s on). Ids are fixed
# UUIDs, times fixed integers and the entropy scripted.
#
#   test_poll_redeems_once_and_mints_tokens
#       the first poll of an approved request answers issued (200) with an
#       access token and a refresh token (64 hex characters each, distinct),
#       the device id, the approver and its key, expires_in 3600 and the
#       access expiry an hour on; the request records the redeem; a second
#       poll answers expired_token with no tokens, and one refresh token row
#       remains
#   test_codes_and_tokens_stored_only_as_hashes
#       after the redeem and two refreshes no column of either table holds
#       the device code, the user code, an access token or a refresh token;
#       each refresh token row holds the token's hash and the device id
#   test_refresh_rotation
#       a refresh answers refreshed with new tokens for the same device and
#       approver, marks the old token used and stores the new one unused;
#       the new token refreshes in turn
#   test_reuse_revokes_the_family
#       presenting a used token answers reused, names the device and revokes
#       the family: the newest token is then refused, and so is the used
#       token presented again, since the family is revoked, and the revocation
#       time stays; another device's family still refreshes
#   test_family_ends_14_days_after_approval
#       one microsecond before 14 days after the approve a token refreshes;
#       at 14 days it is refused, and the refusal marks nothing used
#   test_refresh_refusals
#       an empty token answers missing_token; an unknown token, a stored
#       hash, the device code, the access token, the token in upper case and
#       a token whose request is gone answer refused and write nothing
#   test_missing_approver_is_an_error
#       an authorized request that names no approver raises ERR_NO_APPROVER
#       on the poll and stays unredeemed, and a refresh of its family raises
#       the same and leaves the token unused
#   test_refresh_answer_names
#       the four refresh answers have distinct names and statuses
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db_sqlite import SqliteDatabase
from login_tokens import TokenEntropy, hash_token

from device_login import (
    ACCESS_TOKEN_TTL_US,
    ERR_NO_APPROVER,
    REFRESH_FAMILY_TTL_US,
    REFRESH_TOKENS,
    DeviceAuthorization,
    DeviceLoginStore,
    DeviceTokens,
    RefreshAnswer,
    device_login_tables,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = DeviceLoginStore[SqliteDatabase]
comptime OK = "ok"
comptime S: Int64 = 1_000_000
comptime T0: Int64 = 1790000000000000
comptime TA: Int64 = T0 + 10 * S
comptime TP: Int64 = T0 + 20 * S


struct Script(TokenEntropy):
    """A draw of more than one byte starts with the draw's number (two
    bytes) and runs on from it, so no two such draws are equal; one-byte
    draws take 0, 1, ..., 247 and round again."""

    var draws: Int
    var counter: Int

    def __init__(out self):
        self.draws = 0
        self.counter = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        if count == 1:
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
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Store(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _approved(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, n: Int) raises -> DeviceAuthorization:
    """Device `_id(n)` authorized at T0 and approved at TA by user 100."""
    var a = store.authorize[Rt](reactor, e, _id(n), "", "device-" + String(n), T0)
    var d = store.approve[Rt](reactor, a.user_code, _id(100), "web-key", TA)
    assert_equal(d.answer.name(), "done")
    return a^


def _redeemed(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, n: Int) raises -> DeviceTokens:
    """`_approved`, then polled at TP: the tokens."""
    var a = _approved(store, reactor, e, n)
    var got = store.poll[Rt](reactor, e, a.device_code, TP)
    assert_equal(got.answer.name(), "issued")
    return got.tokens.value().copy()


def _hex64(c: StaticString) -> String:
    var out = String()
    for _ in range(64):
        out += c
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


def _used_at(mut store: Store, mut reactor: Reactor[Rt.Sink], token: String) raises -> String:
    """The `used_at` of `token`'s row, as an offset from T0 or `0`, or
    `none`."""
    var p = List[DbValue]()
    p.append(DbValue.text(hash_token(token)))
    var rows = store.database().query[Rt](
        reactor, String("SELECT used_at FROM device_refresh_token WHERE token_hash = ?1"), p^
    )
    if rows.__len__() == 0:
        return String("none")
    var at = rows.row(0).get_int8(0)
    if at == 0:
        return String("0")
    return String(at - T0)


def _count(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int:
    var rows = store.database().query[Rt](reactor, String("SELECT token_hash FROM device_refresh_token"), List[DbValue]())
    return rows.__len__()


def _refresh(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script, token: String, now: Int64) raises -> String:
    """The answer's name, checking that tokens come only with `refreshed`."""
    var got = store.refresh[Rt](reactor, e, token, now)
    assert_equal(got.tokens.__bool__(), got.answer == RefreshAnswer.refreshed(), "tokens come only with refreshed")
    return got.answer.name()


def test_poll_redeems_once_and_mints_tokens() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _approved(store, reactor, e, 1)
    var got = store.poll[Rt](reactor, e, a.device_code, TP)
    assert_equal(got.answer.name(), "issued")
    assert_equal(got.answer.http_status(), 200)
    ref t = got.tokens.value()
    assert_equal(t.access_token.as_str().byte_length(), 64)
    assert_equal(t.refresh_token.byte_length(), 64)
    assert_true(t.access_token.as_str() != t.refresh_token, "two different tokens")
    assert_equal(t.device_id.to_hyphenated(), _id(1).to_hyphenated())
    assert_equal(t.approver_user_id.to_hyphenated(), _id(100).to_hyphenated())
    assert_equal(t.approver_public_key, "web-key")
    assert_equal(t.expires_in, Int64(3600))
    assert_equal(t.access_expires_at, TP + 3600 * S)
    assert_equal(ACCESS_TOKEN_TTL_US, 3600 * S)
    var r = store.get_request[Rt](reactor, _id(1))
    assert_equal(r.value().redeemed_at, TP, "the request records the redeem")
    assert_equal(_used_at(store, reactor, t.refresh_token), "0", "the refresh token is stored unused")

    var second = store.poll[Rt](reactor, e, a.device_code, TP + 6 * S)
    assert_equal(second.answer.name(), "expired_token", "a redeemed code is spent")
    assert_false(second.tokens.__bool__())
    assert_equal(_count(store, reactor), 1, "the second poll minted nothing")


def test_codes_and_tokens_stored_only_as_hashes() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _approved(store, reactor, e, 1)
    var t1 = store.poll[Rt](reactor, e, a.device_code, TP).tokens.value().copy()
    var t2 = store.refresh[Rt](reactor, e, t1.refresh_token, TP + S).tokens.value().copy()
    var t3 = store.refresh[Rt](reactor, e, t2.refresh_token, TP + 2 * S).tokens.value().copy()
    var secrets = List[String]()
    secrets.append(a.device_code)
    secrets.append(a.user_code)
    for t in [t1.copy(), t2.copy(), t3.copy()]:
        secrets.append(t.access_token.as_str())
        secrets.append(t.refresh_token)
    for i in range(len(secrets)):
        assert_false(_stored_anywhere(store, reactor, secrets[i]), "a secret is stored: " + String(i))
    assert_equal(_count(store, reactor), 3)
    for t in [t1.copy(), t2.copy(), t3.copy()]:
        var p = List[DbValue]()
        p.append(DbValue.text(hash_token(t.refresh_token)))
        var rows = store.database().query[Rt](
            reactor, String("SELECT device_id FROM device_refresh_token WHERE token_hash = ?1"), p^
        )
        assert_equal(rows.__len__(), 1, "the row holds the token's hash")
        assert_equal(Uuid(rows.row(0).get_uuid(0)).to_hyphenated(), _id(1).to_hyphenated())


def test_refresh_rotation() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var t1 = _redeemed(store, reactor, e, 1)
    var got = store.refresh[Rt](reactor, e, t1.refresh_token, TP + 60 * S)
    assert_equal(got.answer.name(), "refreshed")
    assert_equal(got.answer.http_status(), 200)
    assert_equal(got.device_id.value().to_hyphenated(), _id(1).to_hyphenated())
    ref t2 = got.tokens.value()
    assert_true(t2.refresh_token != t1.refresh_token, "a new refresh token")
    assert_true(t2.access_token.as_str() != t1.access_token.as_str(), "a new access token")
    assert_equal(t2.device_id.to_hyphenated(), _id(1).to_hyphenated())
    assert_equal(t2.approver_user_id.to_hyphenated(), _id(100).to_hyphenated())
    assert_equal(t2.approver_public_key, "web-key")
    assert_equal(t2.expires_in, Int64(3600))
    assert_equal(t2.access_expires_at, TP + 60 * S + 3600 * S)
    assert_equal(_used_at(store, reactor, t1.refresh_token), String(20 * S + 60 * S), "the old token is used")
    assert_equal(_used_at(store, reactor, t2.refresh_token), "0", "the new token is unused")
    assert_equal(_refresh(store, reactor, e, t2.refresh_token, TP + 120 * S), "refreshed")


def test_reuse_revokes_the_family() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var t1 = _redeemed(store, reactor, e, 1)
    var other = _redeemed(store, reactor, e, 2)
    var t2 = store.refresh[Rt](reactor, e, t1.refresh_token, TP + S).tokens.value().copy()
    var reused = store.refresh[Rt](reactor, e, t1.refresh_token, TP + 2 * S)
    assert_equal(reused.answer.name(), "reused")
    assert_equal(reused.answer.http_status(), 400)
    assert_false(reused.tokens.__bool__())
    assert_equal(reused.device_id.value().to_hyphenated(), _id(1).to_hyphenated(), "names the device")
    var r = store.get_request[Rt](reactor, _id(1))
    assert_equal(r.value().family_revoked_at, TP + 2 * S, "the family is revoked")
    assert_equal(_refresh(store, reactor, e, t2.refresh_token, TP + 3 * S), "refused", "the newest token is refused")
    assert_equal(_used_at(store, reactor, t2.refresh_token), "0", "the refusal marked nothing")
    assert_equal(_refresh(store, reactor, e, t1.refresh_token, TP + 4 * S), "refused")
    r = store.get_request[Rt](reactor, _id(1))
    assert_equal(r.value().family_revoked_at, TP + 2 * S, "a revoked family refuses the used token, and the time stays")
    assert_equal(_refresh(store, reactor, e, other.refresh_token, TP + 5 * S), "refreshed", "another family")


def test_family_ends_14_days_after_approval() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var t1 = _redeemed(store, reactor, e, 1)
    assert_equal(REFRESH_FAMILY_TTL_US, 14 * 86400 * S)
    var end = TA + REFRESH_FAMILY_TTL_US
    var got = store.refresh[Rt](reactor, e, t1.refresh_token, end - 1)
    assert_equal(got.answer.name(), "refreshed")
    var t2 = got.tokens.value().copy()
    assert_equal(_refresh(store, reactor, e, t2.refresh_token, end), "refused")
    assert_equal(_used_at(store, reactor, t2.refresh_token), "0")
    assert_equal(_refresh(store, reactor, e, t2.refresh_token, end + S), "refused")
    var r = store.get_request[Rt](reactor, _id(1))
    assert_equal(r.value().family_revoked_at, Int64(0), "an ended family is not revoked")


def test_refresh_refusals() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _approved(store, reactor, e, 1)
    var t1 = store.poll[Rt](reactor, e, a.device_code, TP).tokens.value().copy()
    var now = TP + S
    var empty = store.refresh[Rt](reactor, e, "", now)
    assert_equal(empty.answer.name(), "missing_token")
    assert_equal(empty.answer.http_status(), 400)
    assert_false(empty.device_id.__bool__())
    assert_equal(_refresh(store, reactor, e, _hex64("a"), now), "refused")
    assert_equal(_refresh(store, reactor, e, hash_token(t1.refresh_token), now), "refused")
    assert_equal(_refresh(store, reactor, e, a.device_code, now), "refused")
    assert_equal(_refresh(store, reactor, e, t1.access_token.as_str(), now), "refused")
    assert_equal(_refresh(store, reactor, e, t1.refresh_token.upper(), now), "refused")
    assert_equal(_used_at(store, reactor, t1.refresh_token), "0", "the refusals marked nothing")
    assert_equal(_count(store, reactor), 1)

    var p = List[DbValue]()
    p.append(DbValue.uuid(_id(1).bytes()))
    _ = store.database().execute[Rt](reactor, String("DELETE FROM device_request WHERE device_id = ?1"), p^)
    var gone = store.refresh[Rt](reactor, e, t1.refresh_token, now)
    assert_equal(gone.answer.name(), "refused", "a token whose request is gone")
    assert_false(gone.device_id.__bool__())
    assert_equal(_used_at(store, reactor, t1.refresh_token), "0")


def test_missing_approver_is_an_error() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _approved(store, reactor, e, 1)
    var b = _approved(store, reactor, e, 2)
    var t = store.poll[Rt](reactor, e, b.device_code, TP).tokens.value().copy()
    var p = List[DbValue]()
    p.append(DbValue.uuid(_id(1).bytes()))
    p.append(DbValue.uuid(_id(2).bytes()))
    _ = store.database().execute[Rt](
        reactor,
        String("UPDATE device_request SET approver_user_id = NULL WHERE device_id = ?1 OR device_id = ?2"),
        p^,
    )
    var got = String(OK)
    try:
        _ = store.poll[Rt](reactor, e, a.device_code, TP)
    except err:
        got = String(err)
    assert_equal(got, String(ERR_NO_APPROVER))
    assert_equal(store.get_request[Rt](reactor, _id(1)).value().redeemed_at, Int64(0), "still unredeemed")
    got = String(OK)
    try:
        _ = store.refresh[Rt](reactor, e, t.refresh_token, TP + S)
    except err:
        got = String(err)
    assert_equal(got, String(ERR_NO_APPROVER))
    assert_equal(_used_at(store, reactor, t.refresh_token), "0", "the token is still unused")


def test_refresh_answer_names() raises:
    var names = String()
    for answer in [
        RefreshAnswer.missing_token(),
        RefreshAnswer.refused(),
        RefreshAnswer.reused(),
        RefreshAnswer.refreshed(),
    ]:
        names += String(answer) + " " + String(answer.http_status()) + ","
    assert_equal(names, "missing_token 400,refused 400,reused 400,refreshed 200,")
    assert_true(RefreshAnswer.refused() != RefreshAnswer.reused())
    assert_false(RefreshAnswer.reused() != RefreshAnswer.reused())


def main() raises:
    test_poll_redeems_once_and_mints_tokens()
    test_codes_and_tokens_stored_only_as_hashes()
    test_refresh_rotation()
    test_reuse_revokes_the_family()
    test_family_ends_14_days_after_approval()
    test_refresh_refusals()
    test_missing_approver_is_an_error()
    test_refresh_answer_names()
    print("PASS device_login test_refresh_sqlite")

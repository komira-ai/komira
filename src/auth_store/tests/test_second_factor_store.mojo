# =============================================================================
# test_second_factor_store.mojo -- SecondFactorStore on an in-memory db_sqlite
#   database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs, times fixed integers, and the recovery codes come from
# fixed bytes: nothing reads a clock or the system CSPRNG.
#
#   test_enrol_is_pending_until_confirmed
#       an enrolment is pending (not enabled, confirmed_at 0) at version 1
#       with the secret and the stored recovery hashes; confirm enables it,
#       stamps confirmed_at and moves the version by one
#   test_no_factor_is_none
#       a person who never enrolled has no factor; confirm, disable and a
#       recovery code each answer False and write nothing
#   test_factors_are_per_organization
#       one person's factors in two organizations are separate: confirming or
#       disabling one leaves the other as it was, and another person in the
#       same organization has none
#   test_recovery_code_works_once
#       an unused recovery code of an enabled factor is accepted once and then
#       refused; the other codes still work; an unknown code, the code in
#       upper case, and a code presented where the person has no factor are
#       refused and write nothing
#   test_recovery_code_needs_an_enabled_factor
#       a recovery code of a pending factor, and of a disabled one, is
#       refused and stays unused; once the factor is confirmed it works
#   test_recovery_codes_are_per_organization
#       a code of the factor in one organization is refused in the other, even
#       after it was used where it belongs
#   test_every_recovery_code_used_leaves_none
#       after all ten codes are used the stored array is empty and each code
#       is refused again
#   test_stored_recovery_hashes_hold_no_code
#       the stored column is the JSON array of the codes' SHA-256 hex and
#       holds no code
#   test_reenrol_replaces_a_pending_factor
#       enrolling again over a pending factor stores the new secret and
#       codes, keeps it pending, moves the version by one, and once confirmed
#       the old codes no longer work and the new ones do
#   test_enrol_is_refused_while_enabled
#       enrolling over an enabled factor raises ERR_SECOND_FACTOR_ENABLED and
#       the factor keeps its secret, its codes, its state and its version
#   test_disable_keeps_the_row_and_allows_enrolment
#       disable turns the factor off and keeps its secret and codes; a pending
#       or disabled factor counts as no factor; a new enrolment then replaces
#       it, pending
#   test_unexpected_enabled_value_reads_enabled
#       a stored enabled value no writer produces (2) reads as enabled, so it
#       asks for a code, and an enrolment over it is refused
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db.blocking import db_blocking_execute, db_blocking_query
from db_sqlite import SqliteDatabase
from totp import recovery_code_hash, recovery_codes_from_bytes, recovery_hashes_json

from auth_store import (
    ERR_SECOND_FACTOR_ENABLED,
    SecondFactor,
    SecondFactorStore,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = SecondFactorStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000060000000
comptime T2: Int64 = 1790000120000000
comptime SECRET_A = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
comptime SECRET_B = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"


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


def _codes(start: Int) raises -> List[String]:
    """Ten recovery codes from bytes `start`, `start + 1`, ... (mod 256)."""
    var bytes = List[UInt8]()
    for i in range(100):
        bytes.append(UInt8((start + i) % 256))
    return recovery_codes_from_bytes(Span(bytes))


def _enrol(
    mut store: Store,
    mut reactor: Reactor[Rt.Sink],
    user: Int,
    org: Int,
    secret: StaticString,
    codes: List[String],
    now: Int64,
) raises -> SecondFactor:
    return store.enrol[Rt](reactor, _id(user), _id(org), String(secret), recovery_hashes_json(codes), now)


def _factor(mut store: Store, mut reactor: Reactor[Rt.Sink], user: Int, org: Int) raises -> SecondFactor:
    return store.get[Rt](reactor, _id(user), _id(org)).value().copy()


def _rows(mut store: Store) raises -> Int:
    var rows = db_blocking_query(store.database(), String("SELECT user_id FROM user_2fa"), List[DbValue]())
    return rows.__len__()


def _enrol_refusal(
    mut store: Store, mut reactor: Reactor[Rt.Sink], user: Int, org: Int, secret: StaticString, codes: List[String]
) raises -> String:
    """What an enrolment with these arguments raised; `ok` when it enrolled."""
    try:
        _ = _enrol(store, reactor, user, org, secret, codes, T2)
    except e:
        return String(e)
    return String(OK)


def _assert_fresh(f: SecondFactor, codes: List[String]) raises:
    """`f` is the pending factor of `_id(10)` in `_id(20)` enrolled at T0."""
    assert_true(f.user_id == _id(10))
    assert_true(f.org == _id(20))
    assert_equal(f.secret_b32, SECRET_A)
    assert_false(f.enabled, "an enrolment is pending")
    assert_false(f.is_enabled(), "a pending factor counts as no factor")
    assert_equal(f.recovery_hashes, recovery_hashes_json(codes))
    assert_equal(f.created_at, T0)
    assert_equal(f.confirmed_at, Int64(0), "a pending factor has no confirmation time")
    assert_equal(f.version, Int64(1))


def test_enrol_is_pending_until_confirmed() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _assert_fresh(_enrol(store, reactor, 10, 20, SECRET_A, codes, T0), codes)
    _assert_fresh(_factor(store, reactor, 10, 20), codes)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    var on = _factor(store, reactor, 10, 20)
    assert_true(on.is_enabled(), "confirm turns the factor on")
    assert_equal(on.confirmed_at, T1)
    assert_equal(on.created_at, T0)
    assert_equal(on.secret_b32, SECRET_A)
    assert_equal(on.version, Int64(2))


def test_no_factor_is_none() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_false(store.get[Rt](reactor, _id(10), _id(20)).__bool__(), "no enrolment, no factor")
    assert_false(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_false(store.disable[Rt](reactor, _id(10), _id(20)))
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), _codes(0)[0]))
    assert_equal(_rows(store), 0, "nothing is written for a missing factor")


def test_factors_are_per_organization() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _enrol(store, reactor, 10, 20, SECRET_A, _codes(0), T0)
    _ = _enrol(store, reactor, 10, 21, SECRET_B, _codes(100), T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_true(_factor(store, reactor, 10, 20).is_enabled())
    var other = _factor(store, reactor, 10, 21)
    assert_false(other.is_enabled(), "confirming in one organization leaves the other pending")
    assert_equal(other.secret_b32, SECRET_B, "each organization keeps its own secret")
    assert_equal(other.version, Int64(1))
    assert_true(store.confirm[Rt](reactor, _id(10), _id(21), T1))
    assert_true(store.disable[Rt](reactor, _id(10), _id(20)))
    assert_false(_factor(store, reactor, 10, 20).is_enabled())
    assert_true(_factor(store, reactor, 10, 21).is_enabled(), "disabling one leaves the other on")
    assert_false(store.get[Rt](reactor, _id(11), _id(20)).__bool__(), "another person in the organization has none")


def test_recovery_code_works_once() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[3]), "an unused code is accepted")
    assert_equal(_factor(store, reactor, 10, 20).version, Int64(3), "using a code moves the version")
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[3]), "a used code is refused")
    var before = _factor(store, reactor, 10, 20)
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), "00000000000000000000"))
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[4].upper()), "a code is matched as typed")
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(21), codes[4]), "no factor in that organization")
    var after = _factor(store, reactor, 10, 20)
    assert_equal(after.version, before.version, "a refused code writes nothing")
    assert_equal(after.recovery_hashes, before.recovery_hashes)
    for i in range(len(codes)):
        if i != 3:
            assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[i]), "the other codes still work")
    assert_true(_factor(store, reactor, 10, 20).is_enabled(), "using codes leaves the factor on")


def test_recovery_codes_are_per_organization() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes_a = _codes(0)
    var codes_b = _codes(100)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes_a, T0)
    _ = _enrol(store, reactor, 10, 21, SECRET_B, codes_b, T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_true(store.confirm[Rt](reactor, _id(10), _id(21), T1))
    assert_false(
        store.consume_recovery[Rt](reactor, _id(10), _id(21), codes_a[0]),
        "a code of one organization is refused in another",
    )
    assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes_a[0]))
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(21), codes_a[0]))
    var other = _factor(store, reactor, 10, 21)
    assert_equal(other.recovery_hashes, recovery_hashes_json(codes_b), "the other set is whole")


def test_recovery_code_needs_an_enabled_factor() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    assert_false(
        store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[0]), "a pending factor's code is refused"
    )
    var pending = _factor(store, reactor, 10, 20)
    assert_equal(pending.recovery_hashes, recovery_hashes_json(codes), "and stays unused")
    assert_equal(pending.version, Int64(1), "the refusal writes nothing")
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_true(store.disable[Rt](reactor, _id(10), _id(20)))
    assert_false(
        store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[0]), "a disabled factor's code is refused"
    )
    assert_equal(_factor(store, reactor, 10, 20).recovery_hashes, recovery_hashes_json(codes))
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T2))
    assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[0]), "an enabled factor's code works")


def test_every_recovery_code_used_leaves_none() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(7)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    for i in range(len(codes)):
        assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[i]))
    assert_equal(_factor(store, reactor, 10, 20).recovery_hashes, "[]", "no code is left")
    for i in range(len(codes)):
        assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[i]))


def test_stored_recovery_hashes_hold_no_code() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    var rows = db_blocking_query(store.database(), String("SELECT recovery_hashes FROM user_2fa"), List[DbValue]())
    var stored = rows.row(0).get_text(0)
    var want = String("[")
    for i in range(len(codes)):
        if i > 0:
            want += ","
        want += '"' + recovery_code_hash(codes[i]) + '"'
        assert_false(codes[i] in stored, "the column never holds a code")
    want += "]"
    assert_equal(stored, want, "the column is the array of the codes' SHA-256 hex")


def test_reenrol_replaces_a_pending_factor() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var old_codes = _codes(0)
    var new_codes = _codes(100)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, old_codes, T0)
    var again = _enrol(store, reactor, 10, 20, SECRET_B, new_codes, T1)
    assert_equal(again.version, Int64(2))
    var f = _factor(store, reactor, 10, 20)
    assert_equal(f.secret_b32, SECRET_B, "the new secret replaces the old")
    assert_false(f.is_enabled())
    assert_equal(f.created_at, T1)
    assert_equal(f.confirmed_at, Int64(0))
    assert_equal(f.version, Int64(2))
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T2))
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), old_codes[0]), "the old codes are gone")
    assert_true(store.consume_recovery[Rt](reactor, _id(10), _id(20), new_codes[0]))
    assert_equal(_rows(store), 1, "still one factor for the pair")


def test_enrol_is_refused_while_enabled() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_equal(
        _enrol_refusal(store, reactor, 10, 20, SECRET_B, _codes(100)),
        String(ERR_SECOND_FACTOR_ENABLED),
        "an enabled factor is not replaced",
    )
    var f = _factor(store, reactor, 10, 20)
    assert_equal(f.secret_b32, SECRET_A, "the enabled secret is kept")
    assert_true(f.is_enabled())
    assert_equal(f.recovery_hashes, recovery_hashes_json(codes))
    assert_equal(f.confirmed_at, T1)
    assert_equal(f.version, Int64(2), "the refusal writes nothing")


def test_disable_keeps_the_row_and_allows_enrolment() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var codes = _codes(0)
    _ = _enrol(store, reactor, 10, 20, SECRET_A, codes, T0)
    assert_true(store.confirm[Rt](reactor, _id(10), _id(20), T1))
    assert_true(store.disable[Rt](reactor, _id(10), _id(20)))
    var off = _factor(store, reactor, 10, 20)
    assert_false(off.is_enabled(), "a disabled factor counts as no factor")
    assert_equal(off.secret_b32, SECRET_A, "the row is kept")
    assert_equal(off.recovery_hashes, recovery_hashes_json(codes))
    assert_equal(off.version, Int64(3))
    assert_equal(_enrol_refusal(store, reactor, 10, 20, SECRET_B, _codes(100)), String(OK))
    var fresh = _factor(store, reactor, 10, 20)
    assert_equal(fresh.secret_b32, SECRET_B)
    assert_false(fresh.is_enabled(), "the new enrolment is pending")
    assert_equal(fresh.created_at, T2)
    assert_equal(fresh.version, Int64(4))


def test_unexpected_enabled_value_reads_enabled() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _enrol(store, reactor, 10, 20, SECRET_A, _codes(0), T0)
    var params = List[DbValue]()
    params.append(DbValue.int8(Int64(2)))
    _ = db_blocking_execute(store.database(), String("UPDATE user_2fa SET enabled = ?1"), params^)
    assert_true(_factor(store, reactor, 10, 20).is_enabled(), "2 reads as enabled")
    assert_equal(_enrol_refusal(store, reactor, 10, 20, SECRET_B, _codes(100)), String(ERR_SECOND_FACTOR_ENABLED))


def main() raises:
    test_enrol_is_pending_until_confirmed()
    test_no_factor_is_none()
    test_factors_are_per_organization()
    test_recovery_code_works_once()
    test_recovery_codes_are_per_organization()
    test_recovery_code_needs_an_enabled_factor()
    test_every_recovery_code_used_leaves_none()
    test_stored_recovery_hashes_hold_no_code()
    test_reenrol_replaces_a_pending_factor()
    test_enrol_is_refused_while_enabled()
    test_disable_keeps_the_row_and_allows_enrolment()
    test_unexpected_enabled_value_reads_enabled()
    print("PASS auth_store test_second_factor_store")

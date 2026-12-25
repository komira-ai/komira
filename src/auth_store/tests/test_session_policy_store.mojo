# =============================================================================
# test_session_policy_store.mojo -- SessionPolicyStore on an in-memory
#   db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs and times fixed integers: nothing reads a clock.
#
#   test_policy_defaults_to_off
#       an organization that never set a policy reads (0, 0, not required) at
#       version 0, and the read writes nothing
#   test_set_then_read_back
#       a first set stores every field at version 1 with updated_at now and
#       answers what it stored
#   test_a_field_left_out_keeps_its_value
#       each later set changes only the fields it gives, keeps the others,
#       stamps updated_at and moves the version by one; a set that gives
#       nothing only stamps and moves
#   test_zero_turns_a_ceiling_off
#       a timeout set back to 0 means no ceiling again, and enforce_2fa can be
#       turned off
#   test_timeouts_out_of_range_are_refused
#       a timeout below 0 or above SESSION_TIMEOUT_MAX_S, idle or absolute,
#       raises ERR_SESSION_POLICY_TIMEOUT and writes nothing, on a fresh
#       organization and over a stored policy; 0, 1 and SESSION_TIMEOUT_MAX_S
#       are accepted
#   test_policies_are_per_organization
#       one organization's policy leaves another's off
#   test_unexpected_enforce_value_reads_required
#       a stored enforce_2fa value no writer produces (2) reads as required
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db.blocking import db_blocking_execute, db_blocking_query
from db_sqlite import SqliteDatabase

from auth_store import (
    ERR_SESSION_POLICY_TIMEOUT,
    SESSION_TIMEOUT_MAX_S,
    SessionPolicy,
    SessionPolicyStore,
    migrate,
    timeout_is_valid,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = SessionPolicyStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000060000000
comptime T2: Int64 = 1790000120000000
comptime T3: Int64 = 1790000180000000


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


def _none_i() -> Optional[Int64]:
    return Optional[Int64]()


def _none_b() -> Optional[Bool]:
    return Optional[Bool]()


def _rows(mut store: Store) raises -> Int:
    var rows = db_blocking_query(store.database(), String("SELECT org FROM org_session_policy"), List[DbValue]())
    return rows.__len__()


def _shape(p: SessionPolicy) -> String:
    """`idle absolute enforce updated_at version`, to compare a policy whole."""
    return (
        String(p.idle_timeout_s)
        + " "
        + String(p.absolute_timeout_s)
        + " "
        + ("on" if p.enforce_2fa else "off")
        + " "
        + String(p.updated_at)
        + " v"
        + String(p.version)
    )


def _read(mut store: Store, mut reactor: Reactor[Rt.Sink], org: Int) raises -> String:
    return _shape(store.get[Rt](reactor, _id(org)))


def _refusal(
    mut store: Store, mut reactor: Reactor[Rt.Sink], org: Int, idle: Optional[Int64], absolute: Optional[Int64]
) raises -> String:
    """What a set of these timeouts raised; `ok` when it was stored."""
    try:
        _ = store.set[Rt](reactor, _id(org), idle, absolute, _none_b(), T3)
    except e:
        return String(e)
    return String(OK)


def test_policy_defaults_to_off() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var p = store.get[Rt](reactor, _id(20))
    assert_true(p.org == _id(20))
    assert_equal(p.idle_timeout_s, Int64(0), "no idle ceiling")
    assert_equal(p.absolute_timeout_s, Int64(0), "no absolute ceiling")
    assert_false(p.enforce_2fa, "no second factor required")
    assert_equal(p.version, Int64(0), "never set")
    assert_equal(_shape(p), _shape(SessionPolicy.off(_id(20))))
    assert_equal(_rows(store), 0, "a read writes nothing")


def test_set_then_read_back() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var answered = store.set[Rt](
        reactor, _id(20), Optional[Int64](900), Optional[Int64](3600), Optional[Bool](True), T0
    )
    assert_true(answered.org == _id(20))
    assert_equal(_shape(answered), "900 3600 on " + String(T0) + " v1")
    assert_equal(_read(store, reactor, 20), _shape(answered), "the stored policy is the one answered")
    assert_equal(_rows(store), 1)


def test_a_field_left_out_keeps_its_value() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.set[Rt](reactor, _id(20), Optional[Int64](900), Optional[Int64](3600), Optional[Bool](True), T0)
    var p = store.set[Rt](reactor, _id(20), _none_i(), _none_i(), Optional[Bool](False), T1)
    assert_equal(_shape(p), "900 3600 off " + String(T1) + " v2", "setting enforce_2fa keeps the timeouts")
    p = store.set[Rt](reactor, _id(20), Optional[Int64](60), _none_i(), _none_b(), T2)
    assert_equal(_shape(p), "60 3600 off " + String(T2) + " v3", "setting idle keeps the rest")
    p = store.set[Rt](reactor, _id(20), _none_i(), Optional[Int64](120), _none_b(), T3)
    assert_equal(_shape(p), "60 120 off " + String(T3) + " v4", "setting absolute keeps the rest")
    p = store.set[Rt](reactor, _id(20), _none_i(), _none_i(), _none_b(), T3 + 1)
    assert_equal(_shape(p), "60 120 off " + String(T3 + 1) + " v5", "a set of nothing only stamps")
    assert_equal(_read(store, reactor, 20), _shape(p))
    var first = store.set[Rt](reactor, _id(21), _none_i(), _none_i(), _none_b(), T0)
    assert_equal(_shape(first), "0 0 off " + String(T0) + " v1", "a first set of nothing stores the off policy")
    assert_equal(_read(store, reactor, 21), _shape(first))


def test_zero_turns_a_ceiling_off() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.set[Rt](reactor, _id(20), Optional[Int64](900), Optional[Int64](3600), Optional[Bool](True), T0)
    var p = store.set[Rt](reactor, _id(20), Optional[Int64](0), Optional[Int64](0), Optional[Bool](False), T1)
    assert_equal(_shape(p), "0 0 off " + String(T1) + " v2")
    assert_equal(_read(store, reactor, 20), _shape(p))


def test_timeouts_out_of_range_are_refused() raises:
    assert_false(timeout_is_valid(-1))
    assert_true(timeout_is_valid(0))
    assert_true(timeout_is_valid(1))
    assert_true(timeout_is_valid(SESSION_TIMEOUT_MAX_S))
    assert_false(timeout_is_valid(SESSION_TIMEOUT_MAX_S + 1))
    var refused = String(ERR_SESSION_POLICY_TIMEOUT)
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_equal(_refusal(store, reactor, 20, Optional[Int64](-1), _none_i()), refused, "a negative idle timeout")
    assert_equal(_refusal(store, reactor, 20, _none_i(), Optional[Int64](-1)), refused, "a negative absolute timeout")
    assert_equal(_refusal(store, reactor, 20, Optional[Int64](SESSION_TIMEOUT_MAX_S + 1), _none_i()), refused)
    assert_equal(_refusal(store, reactor, 20, _none_i(), Optional[Int64](SESSION_TIMEOUT_MAX_S + 1)), refused)
    assert_equal(_rows(store), 0, "a refused set on a fresh organization writes nothing")
    _ = store.set[Rt](reactor, _id(20), Optional[Int64](900), Optional[Int64](3600), Optional[Bool](True), T0)
    var before = _read(store, reactor, 20)
    assert_equal(_refusal(store, reactor, 20, Optional[Int64](-1), Optional[Int64](60)), refused)
    assert_equal(_refusal(store, reactor, 20, Optional[Int64](60), Optional[Int64](-1)), refused)
    assert_equal(_read(store, reactor, 20), before, "a refused set over a stored policy changes nothing")
    assert_equal(_refusal(store, reactor, 20, Optional[Int64](0), Optional[Int64](0)), String(OK))
    assert_equal(_read(store, reactor, 20), "0 0 on " + String(T3) + " v2", "0 is accepted")
    assert_equal(
        _refusal(store, reactor, 20, Optional[Int64](SESSION_TIMEOUT_MAX_S), Optional[Int64](1)), String(OK)
    )
    assert_equal(
        _read(store, reactor, 20), String(SESSION_TIMEOUT_MAX_S) + " 1 on " + String(T3) + " v3", "the bounds are kept"
    )


def test_policies_are_per_organization() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.set[Rt](reactor, _id(20), Optional[Int64](900), Optional[Int64](3600), Optional[Bool](True), T0)
    assert_equal(_read(store, reactor, 21), _shape(SessionPolicy.off(_id(21))), "another organization stays off")
    _ = store.set[Rt](reactor, _id(21), Optional[Int64](60), _none_i(), _none_b(), T1)
    assert_equal(_read(store, reactor, 20), "900 3600 on " + String(T0) + " v1", "and its set leaves the first alone")


def test_unexpected_enforce_value_reads_required() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.set[Rt](reactor, _id(20), _none_i(), _none_i(), Optional[Bool](False), T0)
    var params = List[DbValue]()
    params.append(DbValue.int8(Int64(2)))
    _ = db_blocking_execute(store.database(), String("UPDATE org_session_policy SET enforce_2fa = ?1"), params^)
    assert_true(store.get[Rt](reactor, _id(20)).enforce_2fa, "2 reads as required")


def main() raises:
    test_policy_defaults_to_off()
    test_set_then_read_back()
    test_a_field_left_out_keeps_its_value()
    test_zero_turns_a_ceiling_off()
    test_timeouts_out_of_range_are_refused()
    test_policies_are_per_organization()
    test_unexpected_enforce_value_reads_required()
    print("PASS auth_store test_session_policy_store")

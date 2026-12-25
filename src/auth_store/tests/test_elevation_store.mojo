# =============================================================================
# test_elevation_store.mojo -- ElevationStore and elevation_lifetime_us on an
#   in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs and times fixed integers: nothing reads a clock.
#
#   test_elevation_is_live_until_expires_at
#       an elevation entered at now is live from now until one microsecond
#       before now + lifetime, and lapsed at that time and after it; it is
#       stored at version 1
#   test_never_entered_is_not_elevated
#       a session that never entered has no elevation, is not elevated, and a
#       revoke answers False and writes nothing
#   test_elevations_are_per_session_and_organization
#       one session in two organizations, and two sessions in one, each have
#       their own elevation and their own end
#   test_entering_again_starts_a_new_lifetime
#       entering again, after a lapse or while live, replaces the elevation
#       with the new start and end (a shorter one too) and moves its version by
#       one
#   test_revoke_ends_it_now
#       a revoke ends a live elevation at once, keeps the row with expires_at
#       0 and moves the version; entering again elevates the session anew
#   test_lifetime_is_the_smaller_nonzero_timeout
#       no ceiling is 365 days; idle only, absolute only, both (each the
#       smaller one), both equal; a timeout below 0 counts as no ceiling
#   test_elevation_ends_at_the_organizations_ceiling
#       with the stores together: an organization with a 900-second idle
#       timeout lets an elevation live 900 seconds; an organization with no
#       policy lets it live 365 days, also while the person belongs to the
#       stricter one
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Uuid, from_hyphenated
from db.blocking import db_blocking_query
from db_sqlite import SqliteDatabase

from auth_store import (
    ELEVATION_DEFAULT_LIFETIME_US,
    Elevation,
    ElevationStore,
    SessionPolicy,
    SessionPolicyStore,
    elevation_lifetime_us,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = ElevationStore[SqliteDatabase]
comptime T0: Int64 = 1790000000000000
comptime SECOND_US: Int64 = 1_000_000
comptime HOUR_US: Int64 = 3600 * SECOND_US
comptime DAY_US: Int64 = 24 * HOUR_US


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


def _elevated(mut store: Store, mut reactor: Reactor[Rt.Sink], session: Int, org: Int, now: Int64) raises -> Bool:
    return store.is_elevated[Rt](reactor, _id(session), _id(org), now)


def _row(mut store: Store, mut reactor: Reactor[Rt.Sink], session: Int, org: Int) raises -> Elevation:
    return store.get[Rt](reactor, _id(session), _id(org)).value().copy()


def _policy(idle_s: Int64, absolute_s: Int64) raises -> SessionPolicy:
    return SessionPolicy(
        org=_id(20),
        idle_timeout_s=idle_s,
        absolute_timeout_s=absolute_s,
        enforce_2fa=True,
        updated_at=T0,
        version=Int64(1),
    )


def test_elevation_is_live_until_expires_at() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = store.elevate[Rt](reactor, _id(1), _id(20), T0, HOUR_US)
    assert_equal(e.elevated_at, T0)
    assert_equal(e.expires_at, T0 + HOUR_US)
    assert_equal(e.version, Int64(1))
    var stored = _row(store, reactor, 1, 20)
    assert_true(stored.session_id == _id(1))
    assert_true(stored.org == _id(20))
    assert_equal(stored.elevated_at, T0)
    assert_equal(stored.expires_at, T0 + HOUR_US)
    assert_equal(stored.version, Int64(1))
    assert_true(_elevated(store, reactor, 1, 20, T0), "live when entered")
    assert_true(_elevated(store, reactor, 1, 20, T0 + HOUR_US - 1), "live one microsecond before the end")
    assert_false(_elevated(store, reactor, 1, 20, T0 + HOUR_US), "lapsed at expires_at")
    assert_false(_elevated(store, reactor, 1, 20, T0 + DAY_US), "lapsed after it")
    assert_true(stored.is_live(T0 + HOUR_US - 1))
    assert_false(stored.is_live(T0 + HOUR_US))


def test_never_entered_is_not_elevated() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_false(store.get[Rt](reactor, _id(1), _id(20)).__bool__())
    assert_false(_elevated(store, reactor, 1, 20, T0))
    assert_false(store.revoke[Rt](reactor, _id(1), _id(20)), "nothing to revoke")
    var rows = db_blocking_query(
        store.database(), String("SELECT session_id FROM session_org_elevation"), List[DbValue]()
    )
    assert_equal(rows.__len__(), 0, "a revoke of nothing writes nothing")


def test_elevations_are_per_session_and_organization() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.elevate[Rt](reactor, _id(1), _id(20), T0, HOUR_US)
    _ = store.elevate[Rt](reactor, _id(1), _id(21), T0, DAY_US)
    _ = store.elevate[Rt](reactor, _id(2), _id(21), T0, 2 * HOUR_US)
    var later = T0 + 90 * 60 * SECOND_US
    assert_false(_elevated(store, reactor, 1, 20, later), "session 1 in organization 20 lapsed at one hour")
    assert_true(_elevated(store, reactor, 1, 21, later), "session 1 in organization 21 lasts a day")
    assert_true(_elevated(store, reactor, 2, 21, later), "session 2 in organization 21 lasts two hours")
    assert_false(_elevated(store, reactor, 2, 20, T0), "session 2 never entered organization 20")
    assert_true(store.revoke[Rt](reactor, _id(1), _id(21)))
    assert_true(_elevated(store, reactor, 2, 21, later), "revoking one session's elevation spares the other's")


def test_entering_again_starts_a_new_lifetime() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.elevate[Rt](reactor, _id(1), _id(20), T0, HOUR_US)
    var late = T0 + 2 * HOUR_US
    assert_false(_elevated(store, reactor, 1, 20, late))
    var again = store.elevate[Rt](reactor, _id(1), _id(20), late, HOUR_US)
    assert_equal(again.version, Int64(2))
    assert_true(_elevated(store, reactor, 1, 20, late), "entering again after a lapse elevates the session")
    var row = _row(store, reactor, 1, 20)
    assert_equal(row.elevated_at, late)
    assert_equal(row.expires_at, late + HOUR_US)
    assert_equal(row.version, Int64(2))
    _ = store.elevate[Rt](reactor, _id(1), _id(20), late + SECOND_US, SECOND_US)
    assert_false(
        _elevated(store, reactor, 1, 20, late + 2 * SECOND_US), "the newer, shorter lifetime replaces the longer one"
    )
    assert_equal(_row(store, reactor, 1, 20).version, Int64(3))


def test_revoke_ends_it_now() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.elevate[Rt](reactor, _id(1), _id(20), T0, DAY_US)
    assert_true(store.revoke[Rt](reactor, _id(1), _id(20)))
    assert_false(_elevated(store, reactor, 1, 20, T0), "a revoked elevation is not live")
    var row = _row(store, reactor, 1, 20)
    assert_equal(row.expires_at, Int64(0), "the row is kept, ended")
    assert_equal(row.elevated_at, T0)
    assert_equal(row.version, Int64(2))
    _ = store.elevate[Rt](reactor, _id(1), _id(20), T0 + SECOND_US, DAY_US)
    assert_true(_elevated(store, reactor, 1, 20, T0 + SECOND_US), "the session can enter again")


def test_lifetime_is_the_smaller_nonzero_timeout() raises:
    assert_equal(ELEVATION_DEFAULT_LIFETIME_US, Int64(365) * DAY_US, "no ceiling is 365 days")
    assert_equal(elevation_lifetime_us(SessionPolicy.off(_id(20))), ELEVATION_DEFAULT_LIFETIME_US)
    assert_equal(elevation_lifetime_us(_policy(0, 0)), ELEVATION_DEFAULT_LIFETIME_US)
    assert_equal(elevation_lifetime_us(_policy(900, 0)), 900 * SECOND_US, "idle only")
    assert_equal(elevation_lifetime_us(_policy(0, 7200)), 7200 * SECOND_US, "absolute only")
    assert_equal(elevation_lifetime_us(_policy(900, 7200)), 900 * SECOND_US, "idle is the smaller")
    assert_equal(elevation_lifetime_us(_policy(7200, 900)), 900 * SECOND_US, "absolute is the smaller")
    assert_equal(elevation_lifetime_us(_policy(600, 600)), 600 * SECOND_US, "both equal")
    assert_equal(elevation_lifetime_us(_policy(-5, 0)), ELEVATION_DEFAULT_LIFETIME_US, "below 0 is no ceiling")
    assert_equal(elevation_lifetime_us(_policy(-5, 300)), 300 * SECOND_US)
    assert_equal(elevation_lifetime_us(_policy(300, -5)), 300 * SECOND_US)
    assert_equal(elevation_lifetime_us(_policy(1, 0)), SECOND_US, "the shortest ceiling is one second")


def test_elevation_ends_at_the_organizations_ceiling() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var policies = SessionPolicyStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    )
    _ = policies.set[Rt](
        reactor, _id(20), Optional[Int64](900), Optional[Int64](0), Optional[Bool](True), T0
    )
    var strict = elevation_lifetime_us(policies.get[Rt](reactor, _id(20)))
    var lenient = elevation_lifetime_us(policies.get[Rt](reactor, _id(21)))
    var store = Store(policies^.into_database())
    _ = store.elevate[Rt](reactor, _id(1), _id(20), T0, strict)
    _ = store.elevate[Rt](reactor, _id(1), _id(21), T0, lenient)
    assert_true(_elevated(store, reactor, 1, 20, T0 + 899 * SECOND_US))
    assert_false(_elevated(store, reactor, 1, 20, T0 + 900 * SECOND_US), "the ceiling of 900 seconds ends it")
    assert_true(
        _elevated(store, reactor, 1, 21, T0 + 364 * DAY_US), "the stricter organization never shortens the other's"
    )
    assert_false(_elevated(store, reactor, 1, 21, T0 + 365 * DAY_US), "no ceiling ends at 365 days")


def main() raises:
    test_elevation_is_live_until_expires_at()
    test_never_entered_is_not_elevated()
    test_elevations_are_per_session_and_organization()
    test_entering_again_starts_a_new_lifetime()
    test_revoke_ends_it_now()
    test_lifetime_is_the_smaller_nonzero_timeout()
    test_elevation_ends_at_the_organizations_ceiling()
    print("PASS auth_store test_elevation_store")

# =============================================================================
# auth_store/elevation_store.mojo -- a session's entry into an organization,
#   on any db `Database`.
# =============================================================================
#
# `ElevationStore[DB]` owns one `Database` and uses only its structured
# operations. An elevation records that a session entered an organization,
# and until when; it is keyed by (session, organization), so one session can
# hold several, each with its own end. An organization that requires a second
# factor admits a session to its data only while the session holds a live
# elevation there. Times come from the caller; the store reads no clock.
#
#   elevate      the elevation of (session, organization) from now until
#                now + lifetime, at version 1; when one exists (live or
#                lapsed), the same in its place with its version moved by one
#                (entering again starts a new lifetime)
#   is_elevated  True while an elevation exists and `now < expires_at`
#   revoke       expires_at := 0, so the session enters again; False when
#                there is none
#   get          the elevation of (session, organization), or None
#
# `elevation_lifetime_us` is how long one lasts: the organization's ceiling,
# the smaller non-zero one of its idle and absolute session timeouts, or
# ELEVATION_DEFAULT_LIFETIME_US (365 days) when it sets neither. A ceiling
# binds only through this lifetime, and only that organization's: another
# organization's stricter policy never shortens it.
#
# Every write over an existing elevation is guarded on the version the store
# read and moves it by one, so a write another call overtook changes nothing
# and raises ERR_ELEVATION_CONFLICT.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Order, Pred, Uuid

from auth_store.errors import ERR_ELEVATION_CONFLICT
from auth_store.rows import Elevation, SessionPolicy, elevation_from_row, elevation_to_row
from auth_store.schema import ELEVATIONS, elevation_cols

# How long an elevation lasts in an organization that sets neither session
# timeout: 365 days. A 14-day session ends long before it does.
comptime ELEVATION_DEFAULT_LIFETIME_US: Int64 = 365 * 24 * 3600 * 1_000_000


def elevation_lifetime_us(policy: SessionPolicy) -> Int64:
    """How long an elevation into `policy`'s organization lasts, in
    microseconds: the smaller of its idle and absolute timeouts that is above
    0, or ELEVATION_DEFAULT_LIFETIME_US when neither is. A stored value below 0
    counts as no ceiling."""
    var ceiling_s = Int64(0)
    if policy.idle_timeout_s > 0:
        ceiling_s = policy.idle_timeout_s
    if policy.absolute_timeout_s > 0 and (ceiling_s == 0 or policy.absolute_timeout_s < ceiling_s):
        ceiling_s = policy.absolute_timeout_s
    if ceiling_s == 0:
        return ELEVATION_DEFAULT_LIFETIME_US
    return ceiling_s * 1_000_000


def _key(session_id: Uuid, org: Uuid) -> List[Pred]:
    var key = List[Pred]()
    key.append(Pred.eq(String("session_id"), DbValue.uuid(session_id.bytes())))
    key.append(Pred.eq(String("org"), DbValue.uuid(org.bytes())))
    return key^


struct ElevationStore[DB: Database](Movable):
    """Elevations over one `Database` (see the module header). Owns the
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

    def get[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], session_id: Uuid, org: Uuid) raises -> Optional[Elevation]:
        """The elevation of `session_id` into `org`, live or lapsed; None when
        the session never entered it."""
        var rows = self._db.query_rows[RT](
            reactor,
            String(ELEVATIONS),
            elevation_cols(),
            Filter.all_of(_key(session_id, org)),
            List[Order](),
            Optional[UInt32](),
        )
        if rows.__len__() == 0:
            return Optional[Elevation]()
        return Optional[Elevation](elevation_from_row(rows.row(0)))

    def _write[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        session_id: Uuid,
        org: Uuid,
        version: Int64,
        var updates: List[DbColVal],
    ) raises:
        """Apply `updates` to the elevation at `version` and move the version
        by one; ERR_ELEVATION_CONFLICT when another call moved it first."""
        var `guard` = _key(session_id, org)
        `guard`.append(Pred.eq(String("version"), DbValue.int8(version)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(ELEVATIONS),
            Filter.all_of(`guard`^),
            updates^,
            False,
            Optional[String](String("version")),
            List[String](),
        )
        if n != 1:
            raise Error(String(ERR_ELEVATION_CONFLICT))

    def elevate[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        session_id: Uuid,
        org: Uuid,
        now_us: Int64,
        lifetime_us: Int64,
    ) raises -> Elevation:
        """Record that `session_id` entered `org` at `now_us`, live until
        `now_us + lifetime_us` (`elevation_lifetime_us` of the organization's
        policy), and answer the elevation. An existing one, live or lapsed, is
        replaced with its version moved by one. Raises ERR_ELEVATION_CONFLICT
        when another call wrote it between this call's read and its write."""
        var found = self.get[RT](reactor, session_id, org)
        if not found:
            var fresh = Elevation(
                session_id=session_id,
                org=org,
                elevated_at=now_us,
                expires_at=now_us + lifetime_us,
                version=Int64(1),
            )
            var conflict = List[String]()
            conflict.append(String("session_id"))
            conflict.append(String("org"))
            if not self._db.create_if_absent_composite[RT](
                reactor, String(ELEVATIONS), conflict^, elevation_cols(), elevation_to_row(fresh)
            ):
                raise Error(String(ERR_ELEVATION_CONFLICT))
            return fresh^
        var version = found.value().version
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("elevated_at"), DbValue.int8(now_us)))
        updates.append(DbColVal.bind(String("expires_at"), DbValue.int8(now_us + lifetime_us)))
        self._write[RT](reactor, session_id, org, version, updates^)
        return Elevation(
            session_id=session_id,
            org=org,
            elevated_at=now_us,
            expires_at=now_us + lifetime_us,
            version=version + 1,
        )

    def is_elevated[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], session_id: Uuid, org: Uuid, now_us: Int64) raises -> Bool:
        """True while `session_id` holds an elevation into `org` and
        `now_us < expires_at`; False when it never entered or the elevation
        lapsed or was revoked."""
        var found = self.get[RT](reactor, session_id, org)
        if not found:
            return False
        return found.value().is_live(now_us)

    def revoke[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], session_id: Uuid, org: Uuid) raises -> Bool:
        """End the elevation of `session_id` into `org` now (expires_at := 0),
        keeping its row, so the session has to enter again; False, writing
        nothing, when there is none. Raises ERR_ELEVATION_CONFLICT when another
        call wrote it first."""
        var found = self.get[RT](reactor, session_id, org)
        if not found:
            return False
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("expires_at"), DbValue.int8(Int64(0))))
        self._write[RT](reactor, session_id, org, found.value().version, updates^)
        return True

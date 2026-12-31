# =============================================================================
# auth_store/session_policy_store.mojo -- an organization's session policy,
#   on any db `Database`.
# =============================================================================
#
# `SessionPolicyStore[DB]` owns one `Database` and uses only its structured
# operations. A policy is one row per organization: an idle and an absolute
# session timeout in seconds, where 0 means no ceiling, and whether the
# organization requires a second factor. Times come from the caller; the store
# reads no clock.
#
#   get   the organization's policy; `SessionPolicy.off` (0, 0, not required)
#         when it never set one, so the default is off
#   set   change the fields given and keep the ones left out (None). Writes
#         the row at version 1 the first time and moves its version by one
#         after. A timeout below 0 or above SESSION_TIMEOUT_MAX_S is refused
#         (ERR_SESSION_POLICY_TIMEOUT) before anything is read or written
#
# The timeouts bind only through the elevation lifetime
# (`elevation_lifetime_us`), so only an organization that requires a second
# factor is bound by them, and only its own elevations: there is no ceiling
# taken across all of a person's organizations.
#
# A write over an existing policy is guarded on the version the store read, so
# a write another call overtook changes nothing and raises
# ERR_SESSION_POLICY_CONFLICT.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Pred, Uuid

from auth_store.errors import ERR_SESSION_POLICY_CONFLICT, ERR_SESSION_POLICY_TIMEOUT
from auth_store.rows import SessionPolicy, session_policy_from_row, session_policy_to_row
from auth_store.schema import SESSION_POLICIES, session_policy_cols

# The longest session timeout a policy holds, in seconds (about 68 years): the
# largest a signed 32-bit count of seconds can say, so a ceiling in
# microseconds never overflows.
comptime SESSION_TIMEOUT_MAX_S: Int64 = 2147483647


def timeout_is_valid(timeout_s: Int64) -> Bool:
    """True for 0 (no ceiling) and for 1 to SESSION_TIMEOUT_MAX_S seconds."""
    return timeout_s >= 0 and timeout_s <= SESSION_TIMEOUT_MAX_S


def _org_is(org: Uuid) -> Pred:
    return Pred.eq(String("org"), DbValue.uuid(org.bytes()))


struct SessionPolicyStore[DB: Database](Movable):
    """Session policies over one `Database` (see the module header). Owns the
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

    def _find[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], org: Uuid) raises -> Optional[SessionPolicy]:
        var got = self._db.get_by_key[RT](
            reactor, String(SESSION_POLICIES), session_policy_cols(), String("org"), DbValue.uuid(org.bytes())
        )
        if not got:
            return Optional[SessionPolicy]()
        return Optional[SessionPolicy](session_policy_from_row(got.take()))

    def get[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], org: Uuid) raises -> SessionPolicy:
        """The session policy of `org`; `SessionPolicy.off(org)` when it
        never set one."""
        var found = self._find[RT](reactor, org)
        if not found:
            return SessionPolicy.off(org)
        return found.take()

    def set[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        org: Uuid,
        idle_timeout_s: Optional[Int64],
        absolute_timeout_s: Optional[Int64],
        enforce_2fa: Optional[Bool],
        now_us: Int64,
    ) raises -> SessionPolicy:
        """Set the given fields of `org`'s policy, keep the ones that are None,
        stamp `updated_at` with `now_us`, and answer the policy as stored.
        Raises ERR_SESSION_POLICY_TIMEOUT, before anything is read or written,
        for a given timeout that is not `timeout_is_valid`, and
        ERR_SESSION_POLICY_CONFLICT when another call wrote the policy between
        this call's read and its write."""
        if idle_timeout_s and not timeout_is_valid(idle_timeout_s.value()):
            raise Error(String(ERR_SESSION_POLICY_TIMEOUT))
        if absolute_timeout_s and not timeout_is_valid(absolute_timeout_s.value()):
            raise Error(String(ERR_SESSION_POLICY_TIMEOUT))
        var found = self._find[RT](reactor, org)
        var stored = found.__bool__()
        var policy = SessionPolicy.off(org)
        if stored:
            policy = found.take()
        var seen = policy.version
        if idle_timeout_s:
            policy.idle_timeout_s = idle_timeout_s.value()
        if absolute_timeout_s:
            policy.absolute_timeout_s = absolute_timeout_s.value()
        if enforce_2fa:
            policy.enforce_2fa = enforce_2fa.value()
        policy.updated_at = now_us
        policy.version = seen + 1
        if not stored:
            if not self._db.create_if_absent[RT](
                reactor,
                String(SESSION_POLICIES),
                String("org"),
                DbValue.uuid(org.bytes()),
                session_policy_cols(),
                session_policy_to_row(policy),
            ):
                raise Error(String(ERR_SESSION_POLICY_CONFLICT))
            return policy^
        var `guard` = List[Pred]()
        `guard`.append(_org_is(org))
        `guard`.append(Pred.eq(String("version"), DbValue.int8(seen)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("idle_timeout_s"), DbValue.int8(policy.idle_timeout_s)))
        updates.append(DbColVal.bind(String("absolute_timeout_s"), DbValue.int8(policy.absolute_timeout_s)))
        updates.append(
            DbColVal.bind(String("enforce_2fa"), DbValue.int8(Int64(1) if policy.enforce_2fa else Int64(0)))
        )
        updates.append(DbColVal.bind(String("updated_at"), DbValue.int8(now_us)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(SESSION_POLICIES),
            Filter.all_of(`guard`^),
            updates^,
            False,
            Optional[String](String("version")),
            List[String](),
        )
        if n != 1:
            raise Error(String(ERR_SESSION_POLICY_CONFLICT))
        return policy^

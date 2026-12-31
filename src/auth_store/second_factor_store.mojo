# =============================================================================
# auth_store/second_factor_store.mojo -- TOTP second factors per organization,
#   on any db `Database`.
# =============================================================================
#
# `SecondFactorStore[DB]` owns one `Database` and uses only its structured
# operations. A factor is keyed by (user, organization): a person enrols one
# per organization that asks for it, so one organization's policy never binds
# the person's others. Times come from the caller; the store reads no clock,
# draws no secret and checks no code: the caller makes the secret and the
# recovery codes (`totp`) and verifies a code against `secret_b32` before it
# confirms or disables.
#
#   enrol     a PENDING factor with the caller's secret and the stored form of
#             its recovery codes (`totp.recovery_hashes_json`), at version 1;
#             over a pending or disabled factor, the same in its place (a new
#             secret, new recovery codes, pending again, the version moved by
#             one). Refused (ERR_SECOND_FACTOR_ENABLED) while the factor is
#             enabled: replacing one would let anyone holding a session swap
#             in their own authenticator, so it is disabled first, which takes
#             a code
#   confirm   enabled := 1 and confirmed_at := now. A pending factor counts as
#             no factor until this
#   disable   enabled := 0; the row is kept and a later enrol replaces it
#   consume_recovery
#             remove one unused recovery code from an enabled factor, so it
#             works once (`totp.recovery_code_consume`); False when it is not
#             one, and for a pending or disabled factor, which counts as no
#             factor: the codes an enrolment just showed never stand in for
#             a confirmed one
#   get       the factor of (user, organization), or None
#
# Every write is guarded on the version the store read and moves it by one, so
# a write that another call overtook changes nothing and raises
# ERR_SECOND_FACTOR_CONFLICT: two uses of one recovery code at once are never
# both accepted. The answers to a missing factor (False, None) are answers,
# not refusals.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Order, Pred, Uuid
from totp import recovery_code_consume

from auth_store.errors import ERR_SECOND_FACTOR_CONFLICT, ERR_SECOND_FACTOR_ENABLED
from auth_store.rows import SecondFactor, second_factor_from_row, second_factor_to_row
from auth_store.schema import SECOND_FACTORS, second_factor_cols


def _key(user_id: Uuid, org: Uuid) -> List[Pred]:
    var key = List[Pred]()
    key.append(Pred.eq(String("user_id"), DbValue.uuid(user_id.bytes())))
    key.append(Pred.eq(String("org"), DbValue.uuid(org.bytes())))
    return key^


def _at_version(user_id: Uuid, org: Uuid, version: Int64) -> Filter:
    """The factor of (user, organization), only while it is at `version`."""
    var `guard` = _key(user_id, org)
    `guard`.append(Pred.eq(String("version"), DbValue.int8(version)))
    return Filter.all_of(`guard`^)


struct SecondFactorStore[DB: Database](Movable):
    """Second factors over one `Database` (see the module header). Owns the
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
    ](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid, org: Uuid) raises -> Optional[SecondFactor]:
        """The factor of `user_id` in `org`, pending, enabled or disabled; None
        when the person never enrolled there."""
        var rows = self._db.query_rows[RT](
            reactor,
            String(SECOND_FACTORS),
            second_factor_cols(),
            Filter.all_of(_key(user_id, org)),
            List[Order](),
            Optional[UInt32](),
        )
        if rows.__len__() == 0:
            return Optional[SecondFactor]()
        return Optional[SecondFactor](second_factor_from_row(rows.row(0)))

    def _write[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_id: Uuid,
        org: Uuid,
        version: Int64,
        var updates: List[DbColVal],
    ) raises:
        """Apply `updates` to the factor at `version` and move the version by
        one; ERR_SECOND_FACTOR_CONFLICT when another call moved it first."""
        var n = self._db.conditional_update[RT](
            reactor,
            String(SECOND_FACTORS),
            _at_version(user_id, org, version),
            updates^,
            False,
            Optional[String](String("version")),
            List[String](),
        )
        if n != 1:
            raise Error(String(ERR_SECOND_FACTOR_CONFLICT))

    def enrol[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_id: Uuid,
        org: Uuid,
        secret_b32: String,
        recovery_hashes: String,
        now_us: Int64,
    ) raises -> SecondFactor:
        """Store a pending factor for `user_id` in `org` with `secret_b32` and
        `recovery_hashes`, enrolled at `now_us`, and answer it. Over a pending
        or disabled factor it takes that one's place with its version moved by
        one. Raises ERR_SECOND_FACTOR_ENABLED, writing nothing, while the
        factor is enabled, and ERR_SECOND_FACTOR_CONFLICT when another call
        wrote the factor between this call's read and its write."""
        var found = self.get[RT](reactor, user_id, org)
        if not found:
            var fresh = SecondFactor(
                user_id=user_id,
                org=org,
                secret_b32=String(secret_b32),
                enabled=False,
                recovery_hashes=String(recovery_hashes),
                created_at=now_us,
                confirmed_at=Int64(0),
                version=Int64(1),
            )
            var conflict = List[String]()
            conflict.append(String("user_id"))
            conflict.append(String("org"))
            if not self._db.create_if_absent_composite[RT](
                reactor, String(SECOND_FACTORS), conflict^, second_factor_cols(), second_factor_to_row(fresh)
            ):
                raise Error(String(ERR_SECOND_FACTOR_CONFLICT))
            return fresh^
        var prev = found.take()
        if prev.is_enabled():
            raise Error(String(ERR_SECOND_FACTOR_ENABLED))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("secret_b32"), DbValue.text(String(secret_b32))))
        updates.append(DbColVal.bind(String("enabled"), DbValue.int8(Int64(0))))
        updates.append(DbColVal.bind(String("recovery_hashes"), DbValue.text(String(recovery_hashes))))
        updates.append(DbColVal.bind(String("created_at"), DbValue.int8(now_us)))
        updates.append(DbColVal.bind(String("confirmed_at"), DbValue.int8(Int64(0))))
        self._write[RT](reactor, user_id, org, prev.version, updates^)
        return SecondFactor(
            user_id=user_id,
            org=org,
            secret_b32=String(secret_b32),
            enabled=False,
            recovery_hashes=String(recovery_hashes),
            created_at=now_us,
            confirmed_at=Int64(0),
            version=prev.version + 1,
        )

    def confirm[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid, org: Uuid, now_us: Int64) raises -> Bool:
        """Enable the factor of `user_id` in `org`, confirmed at `now_us`;
        False, writing nothing, when there is none. The caller has verified a
        code against its secret first. Raises ERR_SECOND_FACTOR_CONFLICT when
        another call wrote the factor first."""
        var found = self.get[RT](reactor, user_id, org)
        if not found:
            return False
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("enabled"), DbValue.int8(Int64(1))))
        updates.append(DbColVal.bind(String("confirmed_at"), DbValue.int8(now_us)))
        self._write[RT](reactor, user_id, org, found.value().version, updates^)
        return True

    def disable[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid, org: Uuid) raises -> Bool:
        """Disable the factor of `user_id` in `org`, keeping its row; False,
        writing nothing, when there is none. The caller has verified a code or
        consumed a recovery code first. Raises ERR_SECOND_FACTOR_CONFLICT when
        another call wrote the factor first."""
        var found = self.get[RT](reactor, user_id, org)
        if not found:
            return False
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("enabled"), DbValue.int8(Int64(0))))
        self._write[RT](reactor, user_id, org, found.value().version, updates^)
        return True

    def consume_recovery[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid, org: Uuid, code: String) raises -> Bool:
        """Use up recovery code `code` of the factor of `user_id` in `org`:
        True when it was an unused code there, which is now removed, so it never
        works again; False, writing nothing, for no factor, a pending or
        disabled one, or a code that is not an unused one of this factor. Raises ERR_SECOND_FACTOR_CONFLICT when
        another call wrote the factor first, so one code is never accepted
        twice."""
        var found = self.get[RT](reactor, user_id, org)
        if not found:
            return False
        var prev = found.take()
        if not prev.is_enabled():
            return False
        var remaining = recovery_code_consume(prev.recovery_hashes, code)
        if not remaining:
            return False
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("recovery_hashes"), DbValue.text(remaining.take())))
        self._write[RT](reactor, user_id, org, prev.version, updates^)
        return True

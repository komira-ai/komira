# =============================================================================
# app_registry/db_store.mojo -- `DbRegistryStore[DB]`, the registry's store
#   on a `db` `Database` (Postgres through `db_postgres.PgDatabase`, or
#   SQLite).
# =============================================================================
#
# The tables are schema.mojo's; the store uses only the backend-neutral
# `Database` operations and its transactions. A write reads the app's head
# row and its current version row, decides with rules.mojo, and then, in one
# transaction, moves the head from the version it read (a conditional update
# guarded on that version, or an insert-if-absent of the key for a new app)
# and inserts the new version row. When another writer moved the head first,
# nothing is written and the write starts again from a fresh read, so it is
# judged against the version the other writer made. After WRITE_ATTEMPTS
# lost races the write is refused as unavailable.
#
# A failure of the backend (an error the database raised, a head row without
# its version row, a stored record that does not parse) is raised as
# unavailable with the backend's text; a refusal of the rules is raised with
# its own code. The inner methods report a refusal through their `refusal`
# argument, so each public method turns backend errors into RegistryError in
# one place.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from app_record import AppRecord, parse_record, render_record
from db import Database, DbColVal, DbRow, DbValue, Filter, Order, Pred, Uuid

from app_registry.envelope import AppKey, AppPage, ChangedBy, Envelope, RetireResult, VersionPage, WriteResult
from app_registry.errors import INTERNAL, RegistryError, UNAVAILABLE, VERSION_NOT_FOUND
from app_registry.ports import IssuerPort, NotificationPort, pass_on
from app_registry.rules import (
    Decision,
    KEEP,
    REFUSE,
    check_after_version,
    check_base_version,
    check_limit,
    check_version,
    checked,
    decide_register,
    decide_retire,
    decide_update,
    next_envelope,
    not_found,
)
from app_registry.schema import HEADS, VERSIONS, head_cols, version_cols
from app_registry.store import RegistryStore

# How many times a write starts again after another writer moved the app.
comptime WRITE_ATTEMPTS: Int = 8

comptime _REGISTER: Int = 0
comptime _UPDATE: Int = 1
comptime _RETIRE: Int = 2


@fieldwise_init
struct _Head(Copyable, Movable):
    var key: AppKey
    var app_id: Uuid
    var version: Int64
    var pending: Bool


def _head_from_row(r: DbRow) raises -> _Head:
    return _Head(
        key=AppKey(environment_id=r.get_text(0), name=r.get_text(1)),
        app_id=Uuid(r.get_uuid(2)),
        version=r.get_int8(3),
        pending=r.get_int8(5) != 0,
    )


def _envelope_from_row(r: DbRow) raises -> Envelope:
    var record: AppRecord
    try:
        record = parse_record(r.get_text(6))
    except e:
        raise Error(String("a stored record does not parse: ") + String(e))
    return Envelope(
        app_id=Uuid(r.get_uuid(0)),
        version=r.get_int8(1),
        retired=r.get_int8(2) != 0,
        changed_by=ChangedBy(kind=r.get_text(3), id=r.get_text(4)),
        changed_at_us=r.get_int8(5),
        record=record^,
    )


def _flag(b: Bool) -> DbValue:
    if b:
        return DbValue.int8(1)
    return DbValue.int8(0)


def _key_filter(key: AppKey) -> List[Pred]:
    var preds = List[Pred]()
    preds.append(Pred.eq(String("environment_id"), DbValue.text(key.environment_id.copy())))
    preds.append(Pred.eq(String("name"), DbValue.text(key.name.copy())))
    return preds^


def _unwrap[T: Copyable & Movable](found: Optional[T], refusal: Optional[RegistryError]) raises RegistryError -> T:
    """`found`, or the refusal an inner method reported instead."""
    if refusal:
        raise refusal.value().copy()
    return found.value().copy()


struct DbRegistryStore[DB: Database](RegistryStore):
    """The registry's store on one `Database` (see the module header). Owns
    the database by value; the caller migrates it first
    (`app_registry.migrate`)."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    # ---- reads ----

    def _head[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], key: AppKey) raises -> Optional[_Head]:
        var rows = self._db.query_rows[RT](
            reactor, String(HEADS), head_cols(), Filter.all_of(_key_filter(key)), List[Order](), Optional[UInt32]()
        )
        if rows.__len__() == 0:
            return Optional[_Head]()
        return Optional[_Head](_head_from_row(rows.row(0)))

    def _version[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], app_id: Uuid, version: Int64) raises -> Optional[Envelope]:
        var preds = List[Pred]()
        preds.append(Pred.eq(String("app_id"), DbValue.uuid(app_id.bytes())))
        preds.append(Pred.eq(String("version"), DbValue.int8(version)))
        var rows = self._db.query_rows[RT](
            reactor, String(VERSIONS), version_cols(), Filter.all_of(preds^), List[Order](), Optional[UInt32]()
        )
        if rows.__len__() == 0:
            return Optional[Envelope]()
        return Optional[Envelope](_envelope_from_row(rows.row(0)))

    def _current_of[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], head: _Head) raises -> Envelope:
        var found = self._version[RT](reactor, head.app_id, head.version)
        if not found:
            raise Error("the head of an app names a version that is not stored")
        return found.take()

    def _current[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], key: AppKey) raises -> Optional[Envelope]:
        var head = self._head[RT](reactor, key)
        if not head:
            return Optional[Envelope]()
        return Optional[Envelope](self._current_of[RT](reactor, head.value()))

    def _app_id_taken[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], app_id: Uuid) raises -> Bool:
        var rows = self._db.query_rows[RT](
            reactor,
            String(HEADS),
            head_cols(),
            Filter.just(Pred.eq(String("app_id"), DbValue.uuid(app_id.bytes()))),
            List[Order](),
            Optional[UInt32](UInt32(1)),
        )
        return rows.__len__() > 0

    # ---- writes ----

    def _move_head[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, seen: Optional[Envelope], next: Envelope) raises -> Bool:
        """Move the head from the version `seen` to `next`, or create it for
        a new app; False when another writer came first."""
        if not seen:
            var vals = List[DbValue]()
            vals.append(DbValue.text(key.environment_id.copy()))
            vals.append(DbValue.text(key.name.copy()))
            vals.append(DbValue.uuid(next.app_id.bytes()))
            vals.append(DbValue.int8(next.version))
            vals.append(_flag(next.retired))
            vals.append(_flag(next.retired))
            var conflict = List[String]()
            conflict.append(String("environment_id"))
            conflict.append(String("name"))
            return self._db.create_if_absent_composite[RT](reactor, String(HEADS), conflict^, head_cols(), vals^)
        var `guard` = _key_filter(key)
        `guard`.append(Pred.eq(String("version"), DbValue.int8(seen.value().version)))
        `guard`.append(Pred.eq(String("retired"), DbValue.int8(0)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("version"), DbValue.int8(next.version)))
        updates.append(DbColVal.bind(String("retired"), _flag(next.retired)))
        updates.append(DbColVal.bind(String("retire_pending"), _flag(next.retired)))
        var n = self._db.conditional_update[RT](
            reactor, String(HEADS), Filter.all_of(`guard`^), updates^, False, Optional[String](), List[String]()
        )
        return n > 0

    def _store_next[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, seen: Optional[Envelope], next: Envelope) raises -> Bool:
        """Move the head and insert the version row of `next` in one
        transaction; False, with nothing written, when another writer moved
        the head first."""
        self._db.begin[RT](reactor)
        try:
            if not self._move_head[RT](reactor, key, seen, next):
                self._db.rollback[RT](reactor)
                return False
            var vals = List[DbValue]()
            vals.append(DbValue.uuid(next.app_id.bytes()))
            vals.append(DbValue.int8(next.version))
            vals.append(_flag(next.retired))
            vals.append(DbValue.text(next.changed_by.kind.copy()))
            vals.append(DbValue.text(next.changed_by.id.copy()))
            vals.append(DbValue.int8(next.changed_at_us))
            vals.append(DbValue.text(render_record(next.record)))
            _ = self._db.put[RT](reactor, String(VERSIONS), version_cols(), vals^)
            self._db.commit[RT](reactor)
        except e:
            self._db.rollback[RT](reactor)
            raise e^
        return True

    def _write[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        op: Int,
        key: AppKey,
        app_id: Uuid,
        base_version: Int64,
        record: Optional[AppRecord],
        changed_by: ChangedBy,
        now_us: Int64,
        mut refusal: Optional[RegistryError],
    ) raises -> Optional[WriteResult]:
        """The write loop of the module header: Register, Update or Retire by
        `op`. `record` is None for a Retire, which keeps the current one."""
        for _ in range(WRITE_ATTEMPTS):
            var current = self._current[RT](reactor, key)
            var decision: Decision
            if op == _REGISTER:
                decision = decide_register(current, record.value())
            elif op == _UPDATE:
                decision = decide_update(current, base_version, record.value())
            else:
                decision = decide_retire(current)
            if decision.kind == REFUSE:
                refusal = decision.refusal.take()
                return Optional[WriteResult]()
            if decision.kind == KEEP:
                return Optional[WriteResult](WriteResult(envelope=current.take(), wrote=False))
            if not current and self._app_id_taken[RT](reactor, app_id):
                refusal = RegistryError(INTERNAL, String("another app has the app id"))
                return Optional[WriteResult]()
            var stored: AppRecord
            if record:
                stored = record.value().copy()
            else:
                stored = current.value().record.copy()
            var next = next_envelope(current, app_id, op == _RETIRE, changed_by, now_us, stored^)
            if self._store_next[RT](reactor, key, current, next):
                return Optional[WriteResult](WriteResult(envelope=next^, wrote=True))
        refusal = RegistryError(UNAVAILABLE, String("other writers kept changing the app; try again"))
        return Optional[WriteResult]()

    def _clear_pending[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], key: AppKey) raises:
        var `guard` = _key_filter(key)
        `guard`.append(Pred.eq(String("retire_pending"), DbValue.int8(1)))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("retire_pending"), DbValue.int8(0)))
        _ = self._db.conditional_update[RT](
            reactor, String(HEADS), Filter.all_of(`guard`^), updates^, False, Optional[String](), List[String]()
        )

    def _retire[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut issuer: I,
        mut notifier: N,
        key: AppKey,
        changed_by: ChangedBy,
        now_us: Int64,
        mut refusal: Optional[RegistryError],
    ) raises -> Optional[RetireResult]:
        var written = self._write[RT](
            reactor, _RETIRE, key, Uuid(), 0, Optional[AppRecord](), changed_by, now_us, refusal
        )
        if not written:
            return Optional[RetireResult]()
        var envelope = written.value().envelope.copy()
        if not written.value().wrote:
            return Optional[RetireResult](RetireResult(envelope=envelope^, retired_now=False, pass_on_failure=None))
        var failure = pass_on(issuer, notifier, envelope.app_id, key)
        if not failure:
            self._clear_pending[RT](reactor, key)
        return Optional[RetireResult](RetireResult(envelope=envelope^, retired_now=True, pass_on_failure=failure^))

    def _pass_on_retired[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](mut self, mut reactor: Reactor[RT.Sink], mut issuer: I, mut notifier: N) raises -> Int:
        var order = List[Order]()
        order.append(Order.asc(String("environment_id")))
        order.append(Order.asc(String("name")))
        var rows = self._db.query_rows[RT](
            reactor,
            String(HEADS),
            head_cols(),
            Filter.just(Pred.eq(String("retire_pending"), DbValue.int8(1))),
            order^,
            Optional[UInt32](),
        )
        var heads = List[_Head]()
        for i in range(rows.__len__()):
            heads.append(_head_from_row(rows.row(i)))
        var still = 0
        for i in range(len(heads)):
            if pass_on(issuer, notifier, heads[i].app_id, heads[i].key):
                still += 1
            else:
                self._clear_pending[RT](reactor, heads[i].key)
        return still

    def _get[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        key: AppKey,
        version: Optional[Int64],
        mut refusal: Optional[RegistryError],
    ) raises -> Optional[Envelope]:
        var head = self._head[RT](reactor, key)
        if not head:
            refusal = not_found()
            return Optional[Envelope]()
        if not version:
            return Optional[Envelope](self._current_of[RT](reactor, head.value()))
        var found = self._version[RT](reactor, head.value().app_id, version.value())
        if not found:
            refusal = RegistryError(VERSION_NOT_FOUND, String("the app has no such version"), param=String("version"))
        return found^

    def _list[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        environment_id: String,
        include_retired: Bool,
        after_name: Optional[String],
        limit: Int,
    ) raises -> AppPage:
        var preds = List[Pred]()
        preds.append(Pred.eq(String("environment_id"), DbValue.text(environment_id.copy())))
        if not include_retired:
            preds.append(Pred.eq(String("retired"), DbValue.int8(0)))
        if after_name:
            preds.append(Pred.gte(String("name"), DbValue.text(after_name.value().copy())))
            preds.append(Pred.ne(String("name"), DbValue.text(after_name.value().copy())))
        var order = List[Order]()
        order.append(Order.asc(String("name")))
        var rows = self._db.query_rows[RT](
            reactor, String(HEADS), head_cols(), Filter.all_of(preds^), order^, Optional[UInt32](UInt32(limit + 1))
        )
        var heads = List[_Head]()
        for i in range(min(rows.__len__(), limit)):
            heads.append(_head_from_row(rows.row(i)))
        var apps = List[Envelope]()
        for i in range(len(heads)):
            apps.append(self._current_of[RT](reactor, heads[i]))
        var next_after = Optional[String]()
        if rows.__len__() > limit:
            next_after = Optional[String](heads[len(heads) - 1].key.name.copy())
        return AppPage(apps=apps^, next_after=next_after^)

    def _versions[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        key: AppKey,
        after_version: Int64,
        limit: Int,
        mut refusal: Optional[RegistryError],
    ) raises -> Optional[VersionPage]:
        var head = self._head[RT](reactor, key)
        if not head:
            refusal = not_found()
            return Optional[VersionPage]()
        var preds = List[Pred]()
        preds.append(Pred.eq(String("app_id"), DbValue.uuid(head.value().app_id.bytes())))
        preds.append(Pred.gte(String("version"), DbValue.int8(after_version + 1)))
        var order = List[Order]()
        order.append(Order.asc(String("version")))
        var rows = self._db.query_rows[RT](
            reactor, String(VERSIONS), version_cols(), Filter.all_of(preds^), order^, Optional[UInt32](UInt32(limit + 1))
        )
        var out = List[Envelope]()
        for i in range(min(rows.__len__(), limit)):
            out.append(_envelope_from_row(rows.row(i)))
        var next_after = Optional[Int64]()
        if rows.__len__() > limit:
            next_after = Optional[Int64](out[len(out) - 1].version)
        return Optional[VersionPage](VersionPage(versions=out^, next_after=next_after^))

    # ---- RegistryStore ----

    def register[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        app_id: Uuid,
        record: AppRecord,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> WriteResult:
        checked(record, "")
        var refusal = Optional[RegistryError]()
        var out = Optional[WriteResult]()
        try:
            out = self._write[RT](
                reactor, _REGISTER, AppKey.of(record), app_id, 0, Optional[AppRecord](record.copy()), changed_by, now_us, refusal
            )
        except e:
            raise RegistryError.store_failed(String(e))
        return _unwrap(out, refusal)

    def update[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        base_version: Int64,
        record: AppRecord,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> WriteResult:
        check_base_version(base_version)
        checked(record, "/record")
        var refusal = Optional[RegistryError]()
        var out = Optional[WriteResult]()
        try:
            out = self._write[RT](
                reactor,
                _UPDATE,
                AppKey.of(record),
                Uuid(),
                base_version,
                Optional[AppRecord](record.copy()),
                changed_by,
                now_us,
                refusal,
            )
        except e:
            raise RegistryError.store_failed(String(e))
        return _unwrap(out, refusal)

    def retire[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut issuer: I,
        mut notifier: N,
        key: AppKey,
        changed_by: ChangedBy,
        now_us: Int64,
    ) raises RegistryError -> RetireResult:
        var refusal = Optional[RegistryError]()
        var out = Optional[RetireResult]()
        try:
            out = self._retire[RT, I, N](reactor, issuer, notifier, key, changed_by, now_us, refusal)
        except e:
            raise RegistryError.store_failed(String(e))
        return _unwrap(out, refusal)

    def pass_on_retired[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](mut self, mut reactor: Reactor[RT.Sink], mut issuer: I, mut notifier: N) raises RegistryError -> Int:
        try:
            return self._pass_on_retired[RT, I, N](reactor, issuer, notifier)
        except e:
            raise RegistryError.store_failed(String(e))

    def get[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, version: Optional[Int64]) raises RegistryError -> Envelope:
        check_version(version)
        var refusal = Optional[RegistryError]()
        var out = Optional[Envelope]()
        try:
            out = self._get[RT](reactor, key, version, refusal)
        except e:
            raise RegistryError.store_failed(String(e))
        return _unwrap(out, refusal)

    def list[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        environment_id: String,
        include_retired: Bool,
        after_name: Optional[String],
        limit: Int,
    ) raises RegistryError -> AppPage:
        check_limit(limit)
        try:
            return self._list[RT](reactor, environment_id, include_retired, after_name, limit)
        except e:
            raise RegistryError.store_failed(String(e))

    def versions[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], key: AppKey, after_version: Int64, limit: Int
    ) raises RegistryError -> VersionPage:
        check_after_version(after_version)
        check_limit(limit)
        var refusal = Optional[RegistryError]()
        var out = Optional[VersionPage]()
        try:
            out = self._versions[RT](reactor, key, after_version, limit, refusal)
        except e:
            raise RegistryError.store_failed(String(e))
        return _unwrap(out, refusal)

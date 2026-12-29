# =============================================================================
# app_registry/memory_store.mojo -- `MemoryRegistryStore`, the registry's
#   store in memory.
# =============================================================================
#
# Each app is its key, its id, its versions in order and whether its
# retirement is still to be passed on. A write appends to the versions; no
# method replaces or removes one. Lookups scan the apps, which is fine for the
# registry's tests and for a single process that needs no durable store. It
# runs the same rules as `DbRegistryStore` (rules.mojo) and answers the same.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from app_record import AppRecord
from db import Uuid

from app_registry.envelope import AppKey, AppPage, ChangedBy, Envelope, RetireResult, VersionPage, WriteResult
from app_registry.errors import INTERNAL, RegistryError, VERSION_NOT_FOUND
from app_registry.ports import IssuerPort, NotificationPort, pass_on
from app_registry.rules import (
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
from app_registry.store import RegistryStore


@fieldwise_init
struct _App(Copyable, Movable):
    var key: AppKey
    var versions: List[Envelope]
    var pending: Bool


struct MemoryRegistryStore(RegistryStore):
    """The registry's store in memory (see the module header)."""

    var _apps: List[_App]

    def __init__(out self):
        self._apps = List[_App]()

    def _find(self, key: AppKey) -> Int:
        for i in range(len(self._apps)):
            if self._apps[i].key == key:
                return i
        return -1

    def _current(self, at: Int) -> Optional[Envelope]:
        if at < 0:
            return Optional[Envelope]()
        ref versions = self._apps[at].versions
        return Optional[Envelope](versions[len(versions) - 1].copy())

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
        _ = reactor
        checked(record, "")
        var key = AppKey.of(record)
        var at = self._find(key)
        var current = self._current(at)
        var decision = decide_register(current, record)
        if decision.kind == REFUSE:
            raise decision.refusal.take()
        if decision.kind == KEEP:
            return WriteResult(envelope=current.take(), wrote=False)
        for i in range(len(self._apps)):
            if self._apps[i].versions[0].app_id == app_id:
                raise RegistryError(INTERNAL, String("another app has the app id"))
        var next = next_envelope(current, app_id, False, changed_by, now_us, record.copy())
        var versions = List[Envelope]()
        versions.append(next.copy())
        self._apps.append(_App(key=key^, versions=versions^, pending=False))
        return WriteResult(envelope=next^, wrote=True)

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
        _ = reactor
        check_base_version(base_version)
        checked(record, "/record")
        var at = self._find(AppKey.of(record))
        var current = self._current(at)
        var decision = decide_update(current, base_version, record)
        if decision.kind == REFUSE:
            raise decision.refusal.take()
        if decision.kind == KEEP:
            return WriteResult(envelope=current.take(), wrote=False)
        var next = next_envelope(current, current.value().app_id, False, changed_by, now_us, record.copy())
        self._apps[at].versions.append(next.copy())
        return WriteResult(envelope=next^, wrote=True)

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
        _ = reactor
        var at = self._find(key)
        var current = self._current(at)
        var decision = decide_retire(current)
        if decision.kind == REFUSE:
            raise decision.refusal.take()
        if decision.kind == KEEP:
            return RetireResult(envelope=current.take(), retired_now=False, pass_on_failure=None)
        ref cur = current.value()
        var next = next_envelope(current, cur.app_id, True, changed_by, now_us, cur.record.copy())
        self._apps[at].versions.append(next.copy())
        self._apps[at].pending = True
        var failure = pass_on(issuer, notifier, next.app_id, key)
        if not failure:
            self._apps[at].pending = False
        return RetireResult(envelope=next^, retired_now=True, pass_on_failure=failure^)

    def pass_on_retired[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](mut self, mut reactor: Reactor[RT.Sink], mut issuer: I, mut notifier: N) raises RegistryError -> Int:
        _ = reactor
        var still = 0
        for i in _key_order(self._apps):
            if not self._apps[i].pending:
                continue
            var failure = pass_on(issuer, notifier, self._apps[i].versions[0].app_id, self._apps[i].key)
            if failure:
                still += 1
            else:
                self._apps[i].pending = False
        return still

    def get[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, version: Optional[Int64]) raises RegistryError -> Envelope:
        _ = reactor
        check_version(version)
        var at = self._find(key)
        if at < 0:
            raise not_found()
        ref versions = self._apps[at].versions
        if not version:
            return versions[len(versions) - 1].copy()
        var n = version.value()
        if n > Int64(len(versions)):
            raise RegistryError(VERSION_NOT_FOUND, String("the app has no such version"), param=String("version"))
        return versions[Int(n) - 1].copy()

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
        _ = reactor
        check_limit(limit)
        var apps = List[Envelope]()
        var next_after = Optional[String]()
        for i in _key_order(self._apps):
            ref app = self._apps[i]
            if app.key.environment_id != environment_id:
                continue
            if after_name and not (after_name.value() < app.key.name):
                continue
            ref current = app.versions[len(app.versions) - 1]
            if current.retired and not include_retired:
                continue
            if len(apps) == limit:
                next_after = Optional[String](apps[len(apps) - 1].record.name.copy())
                break
            apps.append(current.copy())
        return AppPage(apps=apps^, next_after=next_after^)

    def versions[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], key: AppKey, after_version: Int64, limit: Int
    ) raises RegistryError -> VersionPage:
        _ = reactor
        check_after_version(after_version)
        check_limit(limit)
        var at = self._find(key)
        if at < 0:
            raise not_found()
        ref all = self._apps[at].versions
        var out = List[Envelope]()
        var next_after = Optional[Int64]()
        for i in range(len(all)):
            if all[i].version <= after_version:
                continue
            if len(out) == limit:
                next_after = Optional[Int64](out[len(out) - 1].version)
                break
            out.append(all[i].copy())
        return VersionPage(versions=out^, next_after=next_after^)


def _key_order(apps: List[_App]) -> List[Int]:
    """The indexes of `apps` in key order: environment, then name, each
    bytewise."""
    var order = List[Int]()
    for i in range(len(apps)):
        var at = len(order)
        while at > 0 and _key_less(apps[i].key, apps[order[at - 1]].key):
            at -= 1
        order.insert(at, i)
    return order^


def _key_less(a: AppKey, b: AppKey) -> Bool:
    if a.environment_id != b.environment_id:
        return a.environment_id < b.environment_id
    return a.name < b.name

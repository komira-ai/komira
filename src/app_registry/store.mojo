# =============================================================================
# app_registry/store.mojo -- `RegistryStore`, the registry's append-only
#   store of versioned app records.
# =============================================================================
#
# One trait, two implementations: `MemoryRegistryStore` (memory_store.mojo)
# and `DbRegistryStore[DB]` over a `db` `Database` (db_store.mojo), which
# runs on Postgres (`db_postgres.PgDatabase`) and SQLite. The registry's
# tests run one suite over both.
#
# Every write appends a version and never edits one: Register stores version
# 1, an Update that changes the record stores n + 1, a Retire stores n + 1
# with the record unchanged and the app retired. What each write does with
# the current version is rules.mojo's. Writes to one app are a compare-and-
# swap on its current version, so two writes at once are applied one after
# the other and the second is judged against the version the first made.
#
# A store does not check permissions, the path, the environment or the
# organization against the registry's own (the wire does, before it calls);
# it checks every record with `app_record.check_record` before it stores it,
# so nothing a record must never hold reaches the store.
#
# Every method takes the reactor of the `db` I/O surface; the memory store
# ignores it. Ids and times come from the caller: a store reads no clock and
# draws no id.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from app_record import AppRecord
from db import Uuid

from app_registry.envelope import AppKey, AppPage, ChangedBy, Envelope, RetireResult, VersionPage, WriteResult
from app_registry.errors import RegistryError
from app_registry.ports import IssuerPort, NotificationPort


trait RegistryStore(Deinitable, Movable):
    """The registry's store (see the module header)."""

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
        """Store `record` as version 1 of a new app with id `app_id`, or keep
        the current version when the app is active with an equal record.
        Raises name_retired, name_taken, internal when another app has
        `app_id`, or what `check_record` refuses."""
        ...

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
        """Replace the record of the app `AppKey.of(record)` names, from
        `base_version`, by the base_version rule. Raises invalid_value for a
        base_version under 1, what `check_record` refuses (its pointer under
        `/record`), app_not_found, app_retired, immutable_field,
        invalid_value for a base_version above the current one, or
        version_conflict."""
        ...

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
        """Store a retired version with the record unchanged, then pass it on
        to both ports; a retired app is kept as it is and the ports are not
        called. A port that fails leaves the app marked as not passed on, for
        `pass_on_retired`. Raises app_not_found."""
        ...

    def pass_on_retired[
        RT: Runtime, I: IssuerPort, N: NotificationPort
    ](mut self, mut reactor: Reactor[RT.Sink], mut issuer: I, mut notifier: N) raises RegistryError -> Int:
        """Pass on every retirement not passed on yet, in key order, and
        answer how many are still not passed on."""
        ...

    def get[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], key: AppKey, version: Optional[Int64]) raises RegistryError -> Envelope:
        """The current version of the app, retired or not, or `version`.
        Raises invalid_param for a version under 1, app_not_found or
        version_not_found."""
        ...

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
        """Up to `limit` current versions of the environment's apps whose
        names sort after `after_name`, in name order (bytewise), retired ones
        only with `include_retired`. Raises invalid_param for a limit outside
        1 to 200."""
        ...

    def versions[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], key: AppKey, after_version: Int64, limit: Int
    ) raises RegistryError -> VersionPage:
        """Up to `limit` versions of the app after `after_version` (0 for the
        first page), oldest first. Raises invalid_cursor for a cursor under
        0, invalid_param for a limit outside 1 to 200, or app_not_found."""
        ...

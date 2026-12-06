# =============================================================================
# app_registry -- the app registry's append-only store of versioned app
#   records.
# =============================================================================
#
# The registry of the app integration framework keeps every version of every
# app's registration record (docs/design/app_integration_framework.md, "The
# v1 wire"). This package holds its store:
#
#   * `RegistryStore`, the trait: register, update (a compare-and-swap on
#     `base_version`), retire, get (the current or a given version), list and
#     versions (store.mojo);
#   * `MemoryRegistryStore`, in memory (memory_store.mojo), and
#     `DbRegistryStore[DB]` on a `db` `Database`, Postgres or SQLite, with
#     its migration chain (db_store.mojo, schema.mojo);
#   * `IssuerPort` and `NotificationPort`, what a Retire passes on to
#     (ports.mojo);
#   * the version envelope, the key and the results (envelope.mojo), and
#     `RegistryError` with its codes (errors.mojo).
#
# A version is never edited; a retired app keeps its history; an app name and
# an app id are never reused. The store reads no clock and draws no id.
# =============================================================================

from app_registry.db_store import DbRegistryStore, WRITE_ATTEMPTS
from app_registry.envelope import (
    AppKey,
    AppPage,
    CHANGED_BY_APP,
    CHANGED_BY_PERSON,
    ChangedBy,
    Envelope,
    RetireResult,
    STATE_ACTIVE,
    STATE_RETIRED,
    VersionPage,
    WriteResult,
)
from app_registry.errors import (
    APP_NOT_FOUND,
    APP_RETIRED,
    IMMUTABLE_FIELD,
    INTERNAL,
    INVALID_CURSOR,
    INVALID_PARAM,
    INVALID_VALUE,
    NAME_RETIRED,
    NAME_TAKEN,
    RegistryError,
    UNAVAILABLE,
    VERSION_CONFLICT,
    VERSION_NOT_FOUND,
)
from app_registry.memory_store import MemoryRegistryStore
from app_registry.ports import IssuerPort, NotificationPort
from app_registry.rules import PAGE_MAX_LIMIT
from app_registry.schema import (
    HEADS,
    REGISTRY_MIGRATION_LEDGER,
    VERSIONS,
    migrate,
    registry_migrations,
)
from app_registry.store import RegistryStore

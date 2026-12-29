# =============================================================================
# app_registry/schema.mojo -- the registry's tables and their migration chain.
# =============================================================================
#
#   app_registry_head     (environment_id, name) key; app_id UUID (unique: an
#                         app id is never reused); version BIGINT, the
#                         current version; retired BIGINT (0 active, 1
#                         retired); retire_pending BIGINT (1 while a
#                         retirement is still to be passed on to the ports)
#   app_registry_version  (app_id, version) key; retired BIGINT;
#                         changed_by_kind and changed_by_id TEXT; changed_at
#                         BIGINT (microseconds since the epoch); record TEXT
#                         (the canonical form, `app_record.render_record`)
#
# A version row is inserted once and never updated or deleted. The head row
# is the compare-and-swap point: a write moves `version` from the version it
# read, in the same transaction as it inserts the new version row, so a write
# that lost the race inserts nothing.
#
# The migration chain is one statement per step (SQLite prepares only the
# first statement of a string), every step `IF NOT EXISTS`, recorded by name
# in REGISTRY_MIGRATION_LEDGER, so a second run applies nothing. Steps are
# only ever added at the end. On Postgres `name` is `COLLATE "C"`, so List's
# name order is bytewise there as it is on SQLite (whose default is BINARY)
# and in memory: a locale collation would sort `ab-c` and `abc` by their
# letters alone.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from db import Migration, MigrationRunner, SqlDatabase

comptime HEADS: StaticString = "app_registry_head"
comptime VERSIONS: StaticString = "app_registry_version"

# The ledger table of the registry's migration chain.
comptime REGISTRY_MIGRATION_LEDGER: StaticString = "_komira_app_registry_migrations"


def _strs(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def head_cols() -> List[String]:
    return _strs("environment_id", "name", "app_id", "version", "retired", "retire_pending")


def version_cols() -> List[String]:
    return _strs("app_id", "version", "retired", "changed_by_kind", "changed_by_id", "changed_at", "record")


def _step(mut out: List[Migration], var sql: String, name: StaticString):
    out.append(Migration(len(out) + 1, sql^, String(name)))


def registry_migrations(dialect: String) -> List[Migration]:
    """The registry's schema for a SQL backend whose `SqlDatabase.dialect()`
    is `dialect`, one statement per step."""
    var name_type = String("TEXT NOT NULL")
    if dialect == "pg":
        name_type = String('TEXT COLLATE "C" NOT NULL')
    var out = List[Migration]()
    _step(
        out,
        String("CREATE TABLE IF NOT EXISTS app_registry_head (environment_id TEXT NOT NULL, name ")
        + name_type
        + ", app_id UUID NOT NULL UNIQUE, version BIGINT NOT NULL, retired BIGINT NOT NULL,"
        " retire_pending BIGINT NOT NULL, PRIMARY KEY (environment_id, name))",
        "app_registry_v1_head",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS app_registry_version (app_id UUID NOT NULL,"
            " version BIGINT NOT NULL, retired BIGINT NOT NULL, changed_by_kind TEXT NOT NULL,"
            " changed_by_id TEXT NOT NULL, changed_at BIGINT NOT NULL, record TEXT NOT NULL,"
            " PRIMARY KEY (app_id, version))"
        ),
        "app_registry_v1_version",
    )
    _step(
        out,
        String("CREATE INDEX IF NOT EXISTS app_registry_head_pending ON app_registry_head (retire_pending)"),
        "app_registry_v1_head_pending_index",
    )
    return out^


def migrate[RT: Runtime, DB: SqlDatabase](var db: DB, mut reactor: Reactor[RT.Sink]) raises -> DB:
    """Apply `registry_migrations(DB.dialect())` to `db`, recording them in
    REGISTRY_MIGRATION_LEDGER, and hand `db` back. A re-run applies
    nothing."""
    var runner = MigrationRunner[DB](db^, String(REGISTRY_MIGRATION_LEDGER))
    _ = runner.run[RT](reactor, registry_migrations(DB.dialect()))
    return runner^.into_db()

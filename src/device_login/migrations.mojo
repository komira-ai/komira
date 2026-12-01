# =============================================================================
# device_login/migrations.mojo -- the SQL migration chain.
# =============================================================================
#
# The tables of schema.mojo for a SQL backend (SQLite or Postgres), one
# statement per step (SQLite prepares only the first statement of a string),
# numbered from 1. The DDL is UUID, TEXT, BIGINT, PRIMARY KEY and UNIQUE,
# which both backends read the same way. Every step is `IF NOT EXISTS`, and
# the ledger records each step by name, so a second run applies nothing.
#
# The device code hash and the user code hash are UNIQUE, which also indexes
# the lookups by them. The user code's UNIQUE is what makes the store draw
# again when a new code is one another request holds (store.mojo).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Migration, MigrationRunner, SqlDatabase

# The ledger table of the device login migration chain.
comptime DEVICE_LOGIN_MIGRATION_LEDGER: StaticString = "_komira_device_login_migrations"


def _step(mut out: List[Migration], var sql: String, name: StaticString):
    out.append(Migration(len(out) + 1, sql^, String(name)))


def device_login_migrations() -> List[Migration]:
    """The device login schema for a SQL backend, one statement per step."""
    var out = List[Migration]()
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS device_request (device_id UUID PRIMARY KEY,"
            " device_code_hash TEXT NOT NULL UNIQUE, user_code_hash TEXT NOT NULL UNIQUE,"
            " status BIGINT NOT NULL, device_label TEXT NOT NULL,"
            " device_public_key TEXT NOT NULL, approver_public_key TEXT NOT NULL,"
            " approver_user_id UUID, created_at BIGINT NOT NULL,"
            " expires_at BIGINT NOT NULL, last_polled_at BIGINT NOT NULL,"
            " decided_at BIGINT NOT NULL, redeemed_at BIGINT NOT NULL,"
            " family_revoked_at BIGINT NOT NULL)"
        ),
        "device_login_v1_device_request",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS device_refresh_token (token_hash TEXT PRIMARY KEY,"
            " device_id UUID NOT NULL, created_at BIGINT NOT NULL, used_at BIGINT NOT NULL)"
        ),
        "device_login_v1_device_refresh_token",
    )
    return out^


def migrate[RT: Runtime, DB: SqlDatabase](var db: DB, mut reactor: Reactor[RT.Sink]) raises -> DB:
    """Apply `device_login_migrations()` to `db`, recording them in
    DEVICE_LOGIN_MIGRATION_LEDGER, and hand `db` back. A re-run applies
    nothing."""
    var runner = MigrationRunner[DB](db^, String(DEVICE_LOGIN_MIGRATION_LEDGER))
    _ = runner.run[RT](reactor, device_login_migrations())
    return runner^.into_db()

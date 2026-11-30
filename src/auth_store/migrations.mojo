# =============================================================================
# auth_store/migrations.mojo -- the SQL migration chain.
# =============================================================================
#
# The tables of schema.mojo for a SQL backend (SQLite or Postgres), one
# statement per step (SQLite prepares only the first statement of a string),
# numbered from 1. The DDL is UUID, TEXT, BIGINT, PRIMARY KEY, UNIQUE and a
# plain index, which both backends read the same way. Every step is
# `IF NOT EXISTS`, and the ledger records each step by name, so a second run
# applies nothing.
#
# A session is looked up by its token hash, which is UNIQUE (and so
# indexed), and revoked all at once by its user, which has an index of its
# own. A credential is looked up by its email, which is UNIQUE; the
# credential store also checks the email before it inserts, so a backend
# without unique constraints refuses a second credential with an email too.
# An API key is looked up by its key hash, which is UNIQUE, and listed by its
# organization, which has an index of its own.
#
# Steps are only ever added at the end, so a database migrated by an earlier
# chain takes the new steps and keeps its rows. The API key table came after
# the first three steps.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Migration, MigrationRunner, SqlDatabase

# The ledger table of the auth store migration chain.
comptime AUTH_STORE_MIGRATION_LEDGER: StaticString = "_komira_auth_store_migrations"


def _step(mut out: List[Migration], var sql: String, name: StaticString):
    out.append(Migration(len(out) + 1, sql^, String(name)))


def auth_store_migrations() -> List[Migration]:
    """The auth store schema for a SQL backend, one statement per step."""
    var out = List[Migration]()
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS user_credential (user_id UUID PRIMARY KEY,"
            " email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL,"
            " created_at BIGINT NOT NULL, updated_at BIGINT NOT NULL)"
        ),
        "auth_store_v1_user_credential",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS session (id UUID PRIMARY KEY,"
            " user_id UUID NOT NULL, token_hash TEXT NOT NULL UNIQUE,"
            " created_at BIGINT NOT NULL, expires_at BIGINT NOT NULL,"
            " last_seen_at BIGINT NOT NULL, revoked BIGINT NOT NULL,"
            " version BIGINT NOT NULL)"
        ),
        "auth_store_v1_session",
    )
    _step(
        out,
        String("CREATE INDEX IF NOT EXISTS session_user_id ON session (user_id)"),
        "auth_store_v1_session_user_id_idx",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS api_key (id UUID PRIMARY KEY,"
            " user_id UUID NOT NULL, key_hash TEXT NOT NULL UNIQUE,"
            " org UUID NOT NULL, scope UUID NOT NULL,"
            " capability_mask BIGINT NOT NULL, prefix TEXT NOT NULL,"
            " label TEXT NOT NULL, created_at BIGINT NOT NULL,"
            " expires_at BIGINT NOT NULL, revoked BIGINT NOT NULL,"
            " version BIGINT NOT NULL)"
        ),
        "auth_store_v2_api_key",
    )
    _step(
        out,
        String("CREATE INDEX IF NOT EXISTS api_key_org ON api_key (org)"),
        "auth_store_v2_api_key_by_org_index",
    )
    return out^


def migrate[RT: Runtime, DB: SqlDatabase](var db: DB, mut reactor: Reactor[RT.Sink]) raises -> DB:
    """Apply `auth_store_migrations()` to `db`, recording them in
    AUTH_STORE_MIGRATION_LEDGER, and hand `db` back. A re-run applies
    nothing."""
    var runner = MigrationRunner[DB](db^, String(AUTH_STORE_MIGRATION_LEDGER))
    _ = runner.run[RT](reactor, auth_store_migrations())
    return runner^.into_db()

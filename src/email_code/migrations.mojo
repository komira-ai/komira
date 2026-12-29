# =============================================================================
# email_code/migrations.mojo -- the SQL migration chain.
# =============================================================================
#
# The tables of schema.mojo for a SQL backend (SQLite or Postgres), one
# statement per step (SQLite prepares only the first statement of a string),
# numbered from 1. The DDL is TEXT, BIGINT and PRIMARY KEY, which both backends
# read the same way. Every step is `IF NOT EXISTS`, and the ledger records each
# step by name, so a second run applies nothing.
#
# Both tables are looked up only by their key (the code hash, the email), so
# the chain creates no other index.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Migration, MigrationRunner, SqlDatabase

# The ledger table of the email code migration chain.
comptime EMAIL_CODE_MIGRATION_LEDGER: StaticString = "_komira_email_code_migrations"


def _step(mut out: List[Migration], var sql: String, name: StaticString):
    out.append(Migration(len(out) + 1, sql^, String(name)))


def email_code_migrations() -> List[Migration]:
    """The email code schema for a SQL backend, one statement per step."""
    var out = List[Migration]()
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS email_code (code_hash TEXT PRIMARY KEY,"
            " email TEXT NOT NULL, purpose BIGINT NOT NULL,"
            " status BIGINT NOT NULL, attempts BIGINT NOT NULL,"
            " expires_at BIGINT NOT NULL,"
            " created_at BIGINT NOT NULL)"
        ),
        "email_code_v1_email_code",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS email_verified (email TEXT PRIMARY KEY,"
            " verified_at BIGINT NOT NULL)"
        ),
        "email_code_v1_email_verified",
    )
    return out^


def migrate[RT: Runtime, DB: SqlDatabase](var db: DB, mut reactor: Reactor[RT.Sink]) raises -> DB:
    """Apply `email_code_migrations()` to `db`, recording them in
    EMAIL_CODE_MIGRATION_LEDGER, and hand `db` back. A re-run applies
    nothing."""
    var runner = MigrationRunner[DB](db^, String(EMAIL_CODE_MIGRATION_LEDGER))
    _ = runner.run[RT](reactor, email_code_migrations())
    return runner^.into_db()

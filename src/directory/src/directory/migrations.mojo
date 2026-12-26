# =============================================================================
# directory/migrations.mojo -- the SQL migration chain.
# =============================================================================
#
# The tables of schema.mojo for a SQL backend (SQLite or Postgres), one
# statement per step (SQLite prepares only the first statement of a string),
# numbered from 1. The DDL is UUID, TEXT, BIGINT, PRIMARY KEY, UNIQUE and a
# plain index, which both backends read the same way. Every step that creates
# is `IF NOT EXISTS`, and the ledger records each step by name, so a second
# run applies nothing.
#
# The email and slug columns are UNIQUE. The store also checks the email
# before it inserts a user, so a backend without unique constraints refuses a
# second user with an email too.
#
# Steps are only ever added at the end, so a database migrated by an earlier
# chain takes the new steps and keeps its rows. The invite table came after
# the first four steps. Its token_hash column is UNIQUE, which also indexes
# the lookup by hash; single use does not rest on it but on the redeem's
# guarded update (store.mojo). The user's kind came after the invite table,
# as an added column whose default 0 (a person) is what every user written
# before it is.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Migration, MigrationRunner, SqlDatabase

# The ledger table of the directory migration chain.
comptime DIRECTORY_MIGRATION_LEDGER: StaticString = "_komira_directory_migrations"


def _step(mut out: List[Migration], var sql: String, name: StaticString):
    out.append(Migration(len(out) + 1, sql^, String(name)))


def directory_migrations() -> List[Migration]:
    """The directory schema for a SQL backend, one statement per step."""
    var out = List[Migration]()
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS organization (id UUID PRIMARY KEY,"
            " name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE,"
            " tier BIGINT NOT NULL, owner_user_id UUID,"
            " created_at BIGINT NOT NULL, updated_at BIGINT NOT NULL,"
            " version BIGINT NOT NULL)"
        ),
        "directory_v1_organization",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS user_account (id UUID PRIMARY KEY,"
            " email TEXT NOT NULL UNIQUE, display_name TEXT NOT NULL,"
            " created_at BIGINT NOT NULL, updated_at BIGINT NOT NULL,"
            " version BIGINT NOT NULL)"
        ),
        "directory_v1_user_account",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS org_membership (org UUID NOT NULL,"
            " user_id UUID NOT NULL, role_int BIGINT NOT NULL,"
            " created_at BIGINT NOT NULL, updated_at BIGINT NOT NULL,"
            " PRIMARY KEY (org, user_id))"
        ),
        "directory_v1_org_membership",
    )
    _step(
        out,
        String("CREATE INDEX IF NOT EXISTS org_membership_user_id ON org_membership (user_id)"),
        "directory_v1_org_membership_user_id_idx",
    )
    _step(
        out,
        String(
            "CREATE TABLE IF NOT EXISTS org_invite (id UUID PRIMARY KEY,"
            " org UUID NOT NULL, token_hash TEXT NOT NULL UNIQUE,"
            " role_int BIGINT NOT NULL, email TEXT NOT NULL,"
            " status BIGINT NOT NULL, invited_by UUID NOT NULL,"
            " expires_at BIGINT NOT NULL, created_at BIGINT NOT NULL,"
            " version BIGINT NOT NULL)"
        ),
        "directory_v1_org_invite",
    )
    _step(
        out,
        String("ALTER TABLE user_account ADD COLUMN kind BIGINT NOT NULL DEFAULT 0"),
        "directory_v2_user_account_kind",
    )
    return out^


def migrate[RT: Runtime, DB: SqlDatabase](var db: DB, mut reactor: Reactor[RT.Sink]) raises -> DB:
    """Apply `directory_migrations()` to `db`, recording them in
    DIRECTORY_MIGRATION_LEDGER, and hand `db` back. A re-run applies
    nothing."""
    var runner = MigrationRunner[DB](db^, String(DIRECTORY_MIGRATION_LEDGER))
    _ = runner.run[RT](reactor, directory_migrations())
    return runner^.into_db()

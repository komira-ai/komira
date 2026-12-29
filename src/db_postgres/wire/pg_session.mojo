# =============================================================================
# db_postgres/wire/pg_session.mojo — what a session runs once it is opened
# =============================================================================
#
# `PgSessionOptions` (pg_config.mojo) splits in two. `application_name` and
# `search_path` are StartupMessage parameters (pgwire.mojo). The rest is one
# simple query `PgConnection.open_session` sends after authentication, built
# here by `pg_session_sql`:
#
#   SET statement_timeout = <ms>; SET lock_timeout = <ms>; SHOW synchronous_commit
#
# each part only when it is asked for, in that order, and nothing at all when
# none is (no round trip). A statement that runs past `statement_timeout`
# fails with SQLSTATE 57014 (query_canceled), one that waits past
# `lock_timeout` with 55P03 (lock_not_available); the connection reads on to
# ReadyForQuery and stays usable, as after any ErrorResponse.
#
# `pg_session_check` reads the reply: with `require_synchronous_commit`, a
# session whose `synchronous_commit` is not `on` or `remote_apply` is refused
# (`DATABASE_SERVER_ERROR`), since its server may acknowledge a commit it has
# not flushed. The message names the setting's value and no server text.
# =============================================================================

from db_postgres.wire.pg_config import (
    PgSessionOptions,
    PgSite,
    DATABASE_SERVER_ERROR,
)
from db_postgres.wire.pg_types import PgRows


def pg_session_sql(options: PgSessionOptions) -> String:
    """The statements a session opened with `options` runs, as one simple
    query; empty when there are none."""
    var parts = List[String]()
    if options.statement_timeout_ms:
        parts.append(
            "SET statement_timeout = "
            + String(Int(options.statement_timeout_ms.value()))
        )
    if options.lock_timeout_ms:
        parts.append(
            "SET lock_timeout = " + String(Int(options.lock_timeout_ms.value()))
        )
    if options.require_synchronous_commit:
        parts.append(String("SHOW synchronous_commit"))
    var sql = String("")
    for i in range(len(parts)):
        if i > 0:
            sql += "; "
        sql += parts[i]
    return sql^


def pg_session_check(
    rows: PgRows, options: PgSessionOptions, site: PgSite
) raises:
    """Check the reply to `pg_session_sql(options)`: with
    `require_synchronous_commit`, its one row must say `on` or
    `remote_apply`. Without it there is nothing to check."""
    if not options.require_synchronous_commit:
        return
    var setting = Optional[String]()
    if rows.__len__() > 0 and rows.column_count() > 0:
        setting = rows.row(0).get_opt_text(0)
    var said = String("unset")
    if setting:
        said = setting.value()
        if said == "on" or said == "remote_apply":
            return
    raise Error(
        site.message(
            DATABASE_SERVER_ERROR,
            "connect",
            reason="synchronous_commit is "
            + said
            + " on this session; a commit must be flushed before the server"
            + " acknowledges it (on or remote_apply)",
        )
    )

# =============================================================================
# test_migrations.mojo -- the auth store migration chain on db_sqlite.
# =============================================================================
#
#   test_chain_applies_once
#       on an empty in-memory database every step applies, a second run
#       applies none, and the tables created are exactly auth_store_tables()
#   test_rerun_keeps_the_rows
#       a database `migrate` handed back takes a second `migrate` without
#       error, and the session, the credential and the API key written before
#       it still read back
#   test_earlier_chain_takes_the_api_key_steps
#       a database migrated by the chain before the API key table (its first
#       three steps), with a session and a credential in it, takes only the
#       new steps; the session and the credential still read back, and an API
#       key mints and resolves on it
#   test_shares_one_database_with_the_directory
#       the directory's chain and this one apply to one database, each under
#       its own ledger; a directory user and its credential written in one
#       transaction, moving the database from one store to the other, are
#       both gone after a rollback and both there after a commit
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, Migration, MigrationRunner, Uuid, from_hyphenated
from db.blocking import db_blocking_query
from db_sqlite import SqliteDatabase
from directory import DIRECTORY_MIGRATION_LEDGER, DirectoryStore, directory_tables
from directory import migrate as migrate_directory
from login_tokens import TokenEntropy

from auth_store import (
    AUTH_STORE_MIGRATION_LEDGER,
    ApiKeyStore,
    CredentialStore,
    KEY_MASK_UNCONSTRAINED,
    KeyConstraints,
    SESSION_LIFETIME_US,
    SessionStore,
    auth_store_migrations,
    auth_store_tables,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime T0: Int64 = 1790000000000000
comptime DAY_US: Int64 = 24 * 3600 * 1_000_000
# The steps of the chain before the API key table.
comptime EARLIER_STEPS: Int = 3


struct _Zeros(TokenEntropy):
    """Every byte of a draw is zero."""

    def __init__(out self):
        pass

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for _ in range(count):
            out.append(UInt8(0))
        return out^


def _wide() raises -> KeyConstraints:
    return KeyConstraints(org=_id(20), scope=Optional[Uuid](), capability_mask=KEY_MASK_UNCONSTRAINED)


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _tables(mut db: SqliteDatabase) raises -> String:
    """Every table but SQLite's own and the ledgers, one per line, by name."""
    var rows = db_blocking_query(
        db,
        String(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            " AND name NOT LIKE '_komira_%' ORDER BY name"
        ),
        List[DbValue](),
    )
    var out = String()
    for i in range(rows.__len__()):
        out += rows.row(i).get_text(0) + "\n"
    return out^


def _sort(mut names: List[String]):
    """Insertion sort by byte order, as SQLite's ORDER BY name gives."""
    for i in range(1, len(names)):
        var j = i
        while j > 0 and names[j] < names[j - 1]:
            var held = names[j].copy()
            names[j] = names[j - 1].copy()
            names[j - 1] = held^
            j -= 1


def _lines(names: List[String]) -> String:
    var out = String()
    for i in range(len(names)):
        out += names[i] + "\n"
    return out^


def test_chain_applies_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(AUTH_STORE_MIGRATION_LEDGER)
    )
    var steps = auth_store_migrations()
    assert_equal(runner.run[Rt](reactor, steps), len(steps), "every step applies on an empty database")
    assert_equal(runner.run[Rt](reactor, steps), 0, "a second run applies nothing")
    assert_equal(runner.current_version[Rt](reactor), len(steps))
    assert_equal(_tables(runner.db()), _lines(auth_store_tables()), "the chain creates exactly auth_store_tables()")


def test_rerun_keeps_the_rows() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var sessions = SessionStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    )
    var entropy = _Zeros()
    var token = sessions.mint[Rt, _Zeros](reactor, entropy, _id(1), _id(10), T0, SESSION_LIFETIME_US)
    var credentials = CredentialStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](sessions^.into_database(), reactor)
    )
    _ = credentials.create_credential[Rt](reactor, _id(10), "ann@example.com", "a long passphrase", T0)
    var keys = ApiKeyStore[SqliteDatabase](migrate[Rt, SqliteDatabase](credentials^.into_database(), reactor))
    var key = keys.mint[Rt, _Zeros](reactor, entropy, _id(2), _id(10), _wide(), "script", T0, DAY_US)
    var again = SessionStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](keys^.into_database(), reactor)
    )
    assert_true(again.resolve[Rt](reactor, token.as_str(), T0).is_valid(), "the session survives a re-run")
    var after = CredentialStore[SqliteDatabase](again^.into_database())
    assert_true(after.get[Rt](reactor, _id(10)).__bool__(), "the credential survives a re-run")
    var keys_after = ApiKeyStore[SqliteDatabase](migrate[Rt, SqliteDatabase](after^.into_database(), reactor))
    assert_true(keys_after.resolve[Rt](reactor, key.as_str(), T0).__bool__(), "the API key survives a re-run")


def test_earlier_chain_takes_the_api_key_steps() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var steps = auth_store_migrations()
    var earlier = List[Migration]()
    for i in range(EARLIER_STEPS):
        earlier.append(steps[i].copy())
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(AUTH_STORE_MIGRATION_LEDGER)
    )
    assert_equal(runner.run[Rt](reactor, earlier), EARLIER_STEPS)
    var sessions = SessionStore[SqliteDatabase](runner^.into_db())
    var entropy = _Zeros()
    var token = sessions.mint[Rt, _Zeros](reactor, entropy, _id(1), _id(10), T0, SESSION_LIFETIME_US)
    var credentials = CredentialStore[SqliteDatabase](sessions^.into_database())
    _ = credentials.create_credential[Rt](reactor, _id(10), "ann@example.com", "a long passphrase", T0)
    var upgrade = MigrationRunner[SqliteDatabase](credentials^.into_database(), String(AUTH_STORE_MIGRATION_LEDGER))
    assert_equal(upgrade.run[Rt](reactor, steps), len(steps) - EARLIER_STEPS, "only the new steps apply")
    assert_equal(_tables(upgrade.db()), _lines(auth_store_tables()), "every table is there after the upgrade")
    var keys = ApiKeyStore[SqliteDatabase](upgrade^.into_db())
    var key = keys.mint[Rt, _Zeros](reactor, entropy, _id(2), _id(10), _wide(), "script", T0, DAY_US)
    assert_true(keys.resolve[Rt](reactor, key.as_str(), T0).__bool__(), "an API key mints and resolves")
    var old_sessions = SessionStore[SqliteDatabase](keys^.into_database())
    assert_true(old_sessions.resolve[Rt](reactor, token.as_str(), T0).is_valid(), "the earlier session is kept")
    var old_credentials = CredentialStore[SqliteDatabase](old_sessions^.into_database())
    assert_true(old_credentials.get[Rt](reactor, _id(10)).__bool__(), "the earlier credential is kept")


def test_shares_one_database_with_the_directory() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var db = migrate[Rt, SqliteDatabase](
        migrate_directory[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor), reactor
    )
    var all = directory_tables()
    var ours = auth_store_tables()
    for i in range(len(ours)):
        all.append(ours[i])
    _sort(all)
    assert_equal(_tables(db), _lines(all), "both chains' tables, on one database")
    var ledgers = db_blocking_query(
        db,
        String("SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE '_komira_%' ORDER BY name"),
        List[DbValue](),
    )
    assert_equal(ledgers.__len__(), 2)
    assert_equal(ledgers.row(0).get_text(0), String(AUTH_STORE_MIGRATION_LEDGER))
    assert_equal(ledgers.row(1).get_text(0), String(DIRECTORY_MIGRATION_LEDGER))

    # A rolled-back sign-up leaves neither row.
    var people = DirectoryStore[SqliteDatabase](db^)
    people.database().begin[Rt](reactor)
    _ = people.create_user[Rt](reactor, _id(10), "ann@example.com", "Ann", T0)
    var credentials = CredentialStore[SqliteDatabase](people^.into_database())
    _ = credentials.create_credential[Rt](reactor, _id(10), "ann@example.com", "a long passphrase", T0)
    credentials.database().rollback[Rt](reactor)
    assert_false(credentials.get[Rt](reactor, _id(10)).__bool__(), "no credential after the rollback")
    people = DirectoryStore[SqliteDatabase](credentials^.into_database())
    assert_false(people.get_user[Rt](reactor, _id(10)).__bool__(), "no user after the rollback")

    # A committed one leaves both.
    people.database().begin[Rt](reactor)
    _ = people.create_user[Rt](reactor, _id(10), "ann@example.com", "Ann", T0)
    credentials = CredentialStore[SqliteDatabase](people^.into_database())
    _ = credentials.create_credential[Rt](reactor, _id(10), "ann@example.com", "a long passphrase", T0)
    credentials.database().commit[Rt](reactor)
    assert_true(credentials.get[Rt](reactor, _id(10)).__bool__(), "the credential after the commit")
    people = DirectoryStore[SqliteDatabase](credentials^.into_database())
    assert_true(people.get_user[Rt](reactor, _id(10)).__bool__(), "the user after the commit")


def main() raises:
    test_chain_applies_once()
    test_rerun_keeps_the_rows()
    test_earlier_chain_takes_the_api_key_steps()
    test_shares_one_database_with_the_directory()
    print("PASS auth_store test_migrations")

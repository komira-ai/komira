# =============================================================================
# test_db_store.mojo -- DbRegistryStore's migration chain, its backend
#   failures, and its writes when another writer comes first.
# =============================================================================
#
# One store on one SQLite connection never interleaves, so `RacingDb` plays
# the other writer: it delegates every operation to a SqliteDatabase and,
# while armed, runs the other writer's statements just before the store opens
# its write transaction, that is after the store read the app and before it
# moves the app's head.
#
#   test_migrations_apply_once
#       the chain creates exactly the head and version tables, a second run
#       applies nothing, and on Postgres the name column is COLLATE "C"
#   test_backend_failure_is_unavailable
#       on a database without the tables every method raises unavailable
#       with the backend's text after the store's own words
#   test_head_without_its_version
#       a head whose version row is missing fails reads and writes as
#       unavailable instead of answering another version
#   test_stored_record_that_does_not_parse
#       a stored record that no longer parses fails as unavailable, naming
#       why
#   test_register_after_another_register
#       another writer registers the name first: with the same record the
#       store answers that writer's version 1; with another record it raises
#       name_taken; neither adds a version
#   test_update_after_another_update
#       another writer moves the app to version 2 first: an update from
#       version 1 with another record is version_conflict naming version 2,
#       and with that writer's record it answers version 2 and adds nothing
#   test_retire_after_another_update
#       another writer moves the app to version 2 first: the Retire is
#       judged against version 2 and stores version 3 with its record
#   test_write_gives_up_after_its_attempts
#       another writer moves the app before every attempt: the Retire raises
#       unavailable after WRITE_ATTEMPTS attempts and retires nothing
#   test_into_database_keeps_every_version
#       the database handed back by into_database holds every stored
#       version; a new store over it reads them and appends after them
#   test_failed_version_insert_writes_nothing
#       the version row cannot be inserted: the head move is rolled back, so
#       neither a new app nor a new version appears
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from app_record import AppRecord, parse_record, render_record
from db import (
    Database,
    DbColVal,
    DbRow,
    DbRows,
    DbValue,
    Filter,
    MigrationRunner,
    Order,
    PodNameMinter,
    Uuid,
    from_hyphenated,
)
from db.blocking import db_blocking_execute, db_blocking_query
from db_sqlite import SqliteDatabase

from app_registry import (
    APP_NOT_FOUND,
    AppKey,
    ChangedBy,
    DbRegistryStore,
    IssuerPort,
    NAME_TAKEN,
    NotificationPort,
    REGISTRY_MIGRATION_LEDGER,
    RegistryError,
    UNAVAILABLE,
    VERSION_CONFLICT,
    WRITE_ATTEMPTS,
    migrate,
    registry_migrations,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Racing = DbRegistryStore[RacingDb]
comptime ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"
comptime PERSON = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000060000000
comptime FAILED = "the registry's store failed: "

comptime INSERT_HEAD = (
    "INSERT INTO app_registry_head (environment_id, name, app_id, version, retired, retire_pending)"
    " VALUES ('demo', 'docs', ?1, 1, 0, 0)"
)
comptime INSERT_VERSION = (
    "INSERT INTO app_registry_version (app_id, version, retired, changed_by_kind, changed_by_id,"
    " changed_at, record) VALUES (?1, ?2, 0, 'person', 'peer', 1, ?3)"
)
comptime MOVE_HEAD = "UPDATE app_registry_head SET version = ?1"
# Another writer's next version of the one app in the database, whatever its
# current version: a copy of the current version row one higher, then the
# head moved to it.
comptime COPY_CURRENT = (
    "INSERT INTO app_registry_version (app_id, version, retired, changed_by_kind, changed_by_id,"
    " changed_at, record) SELECT v.app_id, v.version + 1, 0, v.changed_by_kind, v.changed_by_id,"
    " v.changed_at, v.record FROM app_registry_version v JOIN app_registry_head h"
    " ON h.app_id = v.app_id AND h.version = v.version"
)
comptime BUMP_HEAD = "UPDATE app_registry_head SET version = version + 1"


@fieldwise_init
struct Stmt(Copyable, Movable):
    """One statement of the other writer."""

    var sql: String
    var params: List[DbValue]


struct RacingDb(Database, Deinitable, Movable):
    """SQLite, plus the other writer's statements, run just before the
    store's next `begin`s: `times` of them, or every one when `times` is
    -1. `ran` counts the runs."""

    var inner: SqliteDatabase
    var stmts: List[Stmt]
    var times: Int
    var ran: Int

    def __init__(out self, var inner: SqliteDatabase):
        self.inner = inner^
        self.stmts = List[Stmt]()
        self.times = 0
        self.ran = 0

    def arm(mut self, var stmts: List[Stmt], times: Int = 1):
        self.stmts = stmts^
        self.times = times

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        if self.times != 0:
            if self.times > 0:
                self.times -= 1
            self.ran += 1
            for i in range(len(self.stmts)):
                _ = self.inner.execute[RT](reactor, self.stmts[i].sql, self.stmts[i].params.copy())
        self.inner.begin[RT](reactor)

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.commit[RT](reactor)

    def rollback[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.rollback[RT](reactor)

    def get_by_key[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], key_col: String, key_val: DbValue
    ) raises -> Optional[DbRow]:
        return self.inner.get_by_key[RT](reactor, table, cols, key_col, key_val)

    def put[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], vals: List[DbValue]) raises -> UInt64:
        return self.inner.put[RT](reactor, table, cols, vals)

    def delete_by_key[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, key_col: String, key_val: DbValue) raises -> UInt64:
        return self.inner.delete_by_key[RT](reactor, table, key_col, key_val)

    def query_rows[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        filter: Filter,
        order: List[Order],
        limit: Optional[UInt32],
    ) raises -> DbRows:
        return self.inner.query_rows[RT](reactor, table, cols, filter, order, limit)

    def query_rows_locked[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], filter: Filter, order: List[Order]
    ) raises -> DbRows:
        return self.inner.query_rows_locked[RT](reactor, table, cols, filter, order)

    def conditional_update[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        `guard`: Filter,
        updates: List[DbColVal],
        coalesce: Bool,
        bump_version_col: Optional[String],
        now_cols: List[String],
    ) raises -> UInt64:
        return self.inner.conditional_update[RT](reactor, table, `guard`, updates, coalesce, bump_version_col, now_cols)

    def delete_where[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, filter: Filter) raises -> UInt64:
        return self.inner.delete_where[RT](reactor, table, filter)

    def create_if_absent[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        unique_col: String,
        unique_val: DbValue,
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        return self.inner.create_if_absent[RT](reactor, table, unique_col, unique_val, cols, vals)

    def create_if_absent_composite[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        conflict_cols: List[String],
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        return self.inner.create_if_absent_composite[RT](reactor, table, conflict_cols, cols, vals)

    def claim_rows[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        n: Int,
        filter: Filter,
        order: List[Order],
        phase_col: String,
        from_phase: String,
        to_phase: String,
        extra: List[DbColVal],
        per_row_mint: PodNameMinter,
        bump_version_col: Optional[String],
        now_cols: List[String],
    ) raises -> DbRows:
        return self.inner.claim_rows[RT](
            reactor,
            table,
            n,
            filter,
            order,
            phase_col,
            from_phase,
            to_phase,
            extra,
            per_row_mint,
            bump_version_col,
            now_cols,
        )


struct NoIssuer(IssuerPort):
    def __init__(out self):
        pass

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        pass


struct NoNotifier(NotificationPort):
    def __init__(out self):
        pass

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        pass


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _racing() raises -> Racing:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Racing(RacingDb(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)))


def _record(description: StaticString) raises -> AppRecord:
    return parse_record(
        String('{"name":"docs","environment_id":"demo","organization_id":"')
        + ORG
        + '","display_name":"Docs","description":"'
        + description
        + '","url":"https://docs.demo.example/","owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}'
    )


def _key() -> AppKey:
    return AppKey(environment_id=String("demo"), name=String("docs"))


def _by() -> ChangedBy:
    return ChangedBy.person(String(PERSON))


def _stmt(sql: StaticString, var params: List[DbValue]) -> Stmt:
    return Stmt(sql=String(sql), params=params^)


def _version_stmt(app: Int, version: Int64, record: AppRecord) raises -> Stmt:
    var params = List[DbValue]()
    params.append(DbValue.uuid(_id(app).bytes()))
    params.append(DbValue.int8(version))
    params.append(DbValue.text(render_record(record)))
    return _stmt(INSERT_VERSION, params^)


def _move_stmt(version: Int64) -> Stmt:
    var params = List[DbValue]()
    params.append(DbValue.int8(version))
    return _stmt(MOVE_HEAD, params^)


def _register_by_peer(app: Int, record: AppRecord) raises -> List[Stmt]:
    var head = List[DbValue]()
    head.append(DbValue.uuid(_id(app).bytes()))
    var out = List[Stmt]()
    out.append(_stmt(INSERT_HEAD, head^))
    out.append(_version_stmt(app, 1, record))
    return out^


def _update_by_peer(app: Int, version: Int64, record: AppRecord) raises -> List[Stmt]:
    var out = List[Stmt]()
    out.append(_version_stmt(app, version, record))
    out.append(_move_stmt(version))
    return out^


def _code(e: RegistryError) -> String:
    return e.code.copy()


def _starts(text: String, prefix: StaticString) -> Bool:
    return text.startswith(String(prefix))


# ---- the migration chain ----


def test_migrations_apply_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var runner = MigrationRunner[SqliteDatabase](SqliteDatabase(String(":memory:")), String(REGISTRY_MIGRATION_LEDGER))
    assert_equal(runner.run[Rt](reactor, registry_migrations(String("sqlite"))), 3)
    assert_equal(runner.run[Rt](reactor, registry_migrations(String("sqlite"))), 0)
    var db = runner^.into_db()
    var rows = db_blocking_query(
        db,
        String(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            " AND name NOT LIKE '_komira_%' ORDER BY name"
        ),
        List[DbValue](),
    )
    assert_equal(rows.__len__(), 2)
    assert_equal(rows.row(0).get_text(0), String("app_registry_head"))
    assert_equal(rows.row(1).get_text(0), String("app_registry_version"))
    # Applied again through `migrate`, the chain changes nothing.
    var again = migrate[Rt, SqliteDatabase](db^, reactor)
    _ = again^

    var pg = registry_migrations(String("pg"))
    var sqlite = registry_migrations(String("sqlite"))
    assert_equal(len(pg), 3)
    assert_true('name TEXT COLLATE "C" NOT NULL,' in pg[0].up_sql)
    assert_false("COLLATE" in sqlite[0].up_sql)
    assert_true("name TEXT NOT NULL," in sqlite[0].up_sql)
    for i in range(1, 3):
        assert_equal(pg[i].up_sql, sqlite[i].up_sql)


# ---- backend failures ----


def test_backend_failure_is_unavailable() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    # No migration: every statement names a table that does not exist.
    var store = DbRegistryStore[SqliteDatabase](SqliteDatabase(String(":memory:")))
    var issuer = NoIssuer()
    var notifier = NoNotifier()
    var codes = List[String]()
    var messages = List[String]()
    var app_id = _id(1)
    var one = _record("One.")
    try:
        _ = store.register[Rt](reactor, app_id, one, _by(), T0)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.update[Rt](reactor, 1, one, _by(), T0)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.retire[Rt](reactor, issuer, notifier, _key(), _by(), T0)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.pass_on_retired[Rt](reactor, issuer, notifier)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.get[Rt](reactor, _key(), None)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.list[Rt](reactor, String("demo"), True, None, 10)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    try:
        _ = store.versions[Rt](reactor, _key(), 0, 10)
    except e:
        codes.append(_code(e))
        messages.append(e.message.copy())
    assert_equal(len(codes), 7)
    for i in range(len(codes)):
        assert_equal(codes[i], String(UNAVAILABLE))
        assert_true(_starts(messages[i], FAILED), messages[i])
        assert_true(messages[i].byte_length() > String(FAILED).byte_length(), messages[i])


def test_head_without_its_version() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    _ = db_blocking_execute(store.database().inner, String("DELETE FROM app_registry_version"), List[DbValue]())
    var codes = List[String]()
    var message = String()
    try:
        _ = store.get[Rt](reactor, _key(), None)
    except e:
        codes.append(_code(e))
        message = e.message.copy()
    try:
        _ = store.list[Rt](reactor, String("demo"), False, None, 10)
    except e:
        codes.append(_code(e))
    var two = _record("Two.")
    try:
        _ = store.update[Rt](reactor, 1, two, _by(), T1)
    except e:
        codes.append(_code(e))
    assert_equal(len(codes), 3)
    for i in range(3):
        assert_equal(codes[i], String(UNAVAILABLE))
    assert_equal(message, String(FAILED) + "the head of an app names a version that is not stored")


def test_stored_record_that_does_not_parse() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    _ = db_blocking_execute(store.database().inner, String("UPDATE app_registry_version SET record = '{}'"), List[DbValue]())
    var message = String()
    try:
        _ = store.versions[Rt](reactor, _key(), 0, 10)
    except e:
        assert_equal(_code(e), String(UNAVAILABLE))
        message = e.message.copy()
    assert_true(_starts(message, "the registry's store failed: a stored record does not parse: missing_field"), message)


# ---- writes after another writer ----


def test_register_after_another_register() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var same = _racing()
    same.database().arm(_register_by_peer(9, _record("One.")))
    var kept = same.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    assert_false(kept.wrote)
    assert_true(kept.envelope.app_id == _id(9))
    assert_equal(kept.envelope.changed_by.id, String("peer"))
    assert_equal(same.database().ran, 1)
    assert_equal(len(same.versions[Rt](reactor, _key(), 0, 10).versions), 1)

    var other = _racing()
    other.database().arm(_register_by_peer(9, _record("The other writer's.")))
    var code = String()
    var app_id = _id(1)
    var one = _record("One.")
    try:
        _ = other.register[Rt](reactor, app_id, one, _by(), T0)
    except e:
        code = _code(e)
    assert_equal(code, String(NAME_TAKEN))
    var history = other.versions[Rt](reactor, _key(), 0, 10).versions.copy()
    assert_equal(len(history), 1)
    assert_true(history[0].app_id == _id(9))
    assert_equal(history[0].record.description, String("The other writer's."))


def test_update_after_another_update() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    store.database().arm(_update_by_peer(1, 2, _record("The other writer's.")))
    var refusal = RegistryError(StaticString("none"), String("no refusal"))
    var mine = _record("Mine.")
    try:
        _ = store.update[Rt](reactor, 1, mine, _by(), T1)
    except e:
        refusal = e^
    assert_equal(refusal.code, String(VERSION_CONFLICT))
    assert_equal(refusal.current_version.value(), 2)
    var current = store.get[Rt](reactor, _key(), None)
    assert_equal(current.version, 2)
    assert_equal(current.record.description, String("The other writer's."))

    # The other writer made the same change: the update is already done.
    store.database().arm(_update_by_peer(1, 3, _record("Three.")))
    var done = store.update[Rt](reactor, 2, _record("Three."), _by(), T1)
    assert_false(done.wrote)
    assert_equal(done.envelope.version, 3)
    assert_equal(done.envelope.changed_by.id, String("peer"))
    assert_equal(len(store.versions[Rt](reactor, _key(), 0, 10).versions), 3)


def test_retire_after_another_update() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    store.database().arm(_update_by_peer(1, 2, _record("Two.")))
    var issuer = NoIssuer()
    var notifier = NoNotifier()
    var r = store.retire[Rt](reactor, issuer, notifier, _key(), _by(), T1)
    assert_true(r.retired_now)
    assert_equal(r.envelope.version, 3)
    assert_equal(r.envelope.record.description, String("Two."))
    assert_equal(store.database().ran, 1)


def test_write_gives_up_after_its_attempts() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    var stmts = List[Stmt]()
    stmts.append(_stmt(COPY_CURRENT, List[DbValue]()))
    stmts.append(_stmt(BUMP_HEAD, List[DbValue]()))
    store.database().arm(stmts^, times=-1)
    var issuer = NoIssuer()
    var notifier = NoNotifier()
    var refusal = RegistryError(StaticString("none"), String("no refusal"))
    try:
        _ = store.retire[Rt](reactor, issuer, notifier, _key(), _by(), T1)
    except e:
        refusal = e^
    assert_equal(refusal.code, String(UNAVAILABLE))
    assert_equal(refusal.message, String("other writers kept changing the app; try again"))
    assert_equal(store.database().ran, WRITE_ATTEMPTS)
    store.database().arm(List[Stmt](), times=0)
    var current = store.get[Rt](reactor, _key(), None)
    assert_false(current.retired)
    assert_equal(current.version, Int64(1 + WRITE_ATTEMPTS))


def test_failed_version_insert_writes_nothing() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    # A new app: its version row is taken first, so the head insert is undone.
    var fresh = _racing()
    var taken = List[Stmt]()
    taken.append(_version_stmt(1, 1, _record("Stray.")))
    fresh.database().arm(taken^)
    var code = String()
    var app_id = _id(1)
    var one = _record("One.")
    try:
        _ = fresh.register[Rt](reactor, app_id, one, _by(), T0)
    except e:
        code = _code(e)
    assert_equal(code, String(UNAVAILABLE))
    code = String()
    try:
        _ = fresh.get[Rt](reactor, _key(), None)
    except e:
        code = _code(e)
    assert_equal(code, String(APP_NOT_FOUND))

    # An update: version 2's row is taken first, so the head stays at 1.
    var store = _racing()
    _ = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0)
    var stray = List[Stmt]()
    stray.append(_version_stmt(1, 2, _record("Stray.")))
    store.database().arm(stray^)
    code = String()
    var two = _record("Two.")
    try:
        _ = store.update[Rt](reactor, 1, two, _by(), T1)
    except e:
        code = _code(e)
    assert_equal(code, String(UNAVAILABLE))
    var current = store.get[Rt](reactor, _key(), None)
    assert_equal(current.version, 1)
    assert_equal(current.record.description, String("One."))


def test_into_database_keeps_every_version() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = DbRegistryStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    )
    var v1 = store.register[Rt](reactor, _id(1), _record("One."), _by(), T0).envelope.copy()
    var v2 = store.update[Rt](reactor, 1, _record("Two."), _by(), T1).envelope.copy()
    var db = store^.into_database()
    var rows = db_blocking_query(db, String("SELECT version FROM app_registry_version ORDER BY version"), List[DbValue]())
    assert_equal(rows.__len__(), 2)
    var again = DbRegistryStore[SqliteDatabase](db^)
    var history = again.versions[Rt](reactor, _key(), 0, 10).versions.copy()
    assert_equal(len(history), 2)
    assert_true(history[0] == v1)
    assert_true(history[1] == v2)
    var v3 = again.update[Rt](reactor, 2, _record("Three."), _by(), T1)
    assert_equal(v3.envelope.version, 3)
    assert_true(v3.envelope.app_id == v1.app_id)


def main() raises:
    test_migrations_apply_once()
    test_backend_failure_is_unavailable()
    test_head_without_its_version()
    test_stored_record_that_does_not_parse()
    test_register_after_another_register()
    test_update_after_another_update()
    test_retire_after_another_update()
    test_write_gives_up_after_its_attempts()
    test_into_database_keeps_every_version()
    test_failed_version_insert_writes_nothing()
    print("PASS app_registry test_db_store")

# What ends a Postgres read of several splits (docs/design/database_source.md,
# "One snapshot per scan" and "Parallel reads"), and the answers that make a
# table one split: through the real wire client against the fake server
# (loopback, port 0, TLS in `require` mode), which logs every statement each
# connection sent in the order it received them. A refused snapshot import, a
# refused split COPY, a malformed export and a refused coordinator COMMIT each
# end the read with its full message and no batches; a failed split stops its
# connection before the next split, and a split that fails to begin stops
# every later connection before its begin; the coordinator COMMITs only when
# every split did. A pages answer that is no row or not a number reads the
# table as one split, and a connection lost at the partition bounds' describe
# is a transport failure, not a partition refusal.

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    POSTGRES_SCAN_MAX_CONNECTIONS,
    PostgresScanResolver,
)
from db_source_postgres.postgres_sql import (
    PG_EXPORT_SNAPSHOT,
    pg_copy_table_split_sql,
    pg_copy_table_sql,
    pg_set_snapshot_sql,
)
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgParse,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from morsel.scan_morsel_resolver import ScanOpened, ScanRequest
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _BEGIN = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
comptime _COMMIT = "COMMIT"
comptime _SNAPSHOT = "00000003-0000001B-1"
comptime _SELECT = 'SELECT * FROM "public"."t"'
comptime _PAGES = (
    "SELECT relkind, relpages FROM pg_catalog.pg_class WHERE oid ="
    " E'\"public\".\"t\"'::pg_catalog.regclass"
)
comptime _QUERY = "SELECT id, v FROM t"
comptime _BOUNDS = 'SELECT MIN("id"), MAX("id") FROM (SELECT id, v FROM t\n) AS p'


struct _Logins(DbLoginSource):
    """One sealed credential and the login it holds."""

    var credential: String

    def __init__(out self, var credential: String):
        self.credential = credential^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.credential:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(String(_USER), SecretValue.from_string(String(_PASSWORD)))


struct _Read(FakePgClient):
    """Probes, then opens, one scan the way an engine does, on a resolver
    that may open `connections` split connections; keeps what the test
    asserts."""

    var query: Bool
    var partition_column: String
    var partition_num: Int64
    var lo: Optional[Int64]
    var hi: Optional[Int64]
    var limit: Int64
    var connections: Int
    var port: UInt16
    var error: String
    var opened: Optional[ScanOpened]

    def __init__(
        out self,
        query: Bool = False,
        partition_column: String = "",
        partition_num: Int64 = 0,
        connections: Int = POSTGRES_SCAN_MAX_CONNECTIONS,
    ):
        self.query = query
        self.partition_column = partition_column.copy()
        self.partition_num = partition_num
        self.lo = None
        self.hi = None
        self.limit = Int64(-1)
        self.connections = connections
        self.port = UInt16(0)
        self.error = String("")
        self.opened = None

    def location(self) -> String:
        return "postgres://127.0.0.1:" + String(Int(self.port)) + "/crm"

    def params(self) -> ScanParams:
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(self.port))
        p.put_str("database", "crm")
        p.put_str("tls", "require")
        if self.query:
            p.put_str("query", String(_QUERY))
            if self.partition_column != "":
                p.put_str("partition_column", self.partition_column.copy())
                p.put_i64("partition_num", self.partition_num)
            if self.lo:
                p.put_i64("partition_lo", self.lo.value())
                p.put_i64("partition_hi", self.hi.value())
        else:
            p.put_str("schema", "public")
            p.put_str("table", "t")
        return p^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var resolver = PostgresScanResolver[_Logins, BlockingRuntime[NoopSink]](
            self.query, _Logins(String(_CRED)), self.connections
        )
        try:
            var reactor = _reactor()
            var b = resolver.learn_binding(self.params(), String(_CRED), reactor)
            var req = ScanRequest(b^, None, None, self.limit)
            self.opened = resolver.open_scan(req, reactor)
        except e:
            self.error = String(e)


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _columns() -> List[FakePgColumn]:
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    cols.append(FakePgColumn("v", 25))
    return cols^


def _rows(var copy: FakePgCopy, first: Int, count: Int) -> FakePgCopy:
    """`copy` with `count` rows (id, 'v<id>') from id `first` on."""
    for i in range(first, first + count):
        var row = FakePgRow()
        row.add(FakePgValue.int8(Int64(i)))
        row.add(FakePgValue.text("v" + String(i)))
        copy.add_row(row)
    return copy^


def _one_row(
    var sql: String,
    var names: List[String],
    a: Optional[String],
    b: Optional[String],
) -> FakePgQuery:
    """A query answering one row of `a` and, when given, `b`."""
    var q = FakePgQuery(sql^, names^)
    var values = List[Optional[String]]()
    values.append(a.copy())
    if b:
        values.append(b.copy())
    q.add_row(values^)
    return q^


def _pages(relkind: String, relpages: String) -> FakePgQuery:
    var names: List[String] = ["relkind", "relpages"]
    return _one_row(
        String(_PAGES),
        names^,
        Optional(relkind.copy()),
        Optional(relpages.copy()),
    )


def _export(id: String = _SNAPSHOT) -> FakePgQuery:
    var names: List[String] = ["pg_export_snapshot"]
    return _one_row(
        String(PG_EXPORT_SNAPSHOT), names^, Optional(id.copy()), None
    )


def _import() -> FakePgQuery:
    return FakePgQuery.command(pg_set_snapshot_sql(String(_SNAPSHOT)), String("SET"))


def _table_script(
    connections: Int, commit_sqlstate: String = "", commit_connection: Int = -1
) -> FakePgScript:
    var script = FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        connections=connections,
        commit_sqlstate=commit_sqlstate.copy(),
        commit_connection=commit_connection,
    )
    script.add_parse(FakePgParse.with_columns(String(_SELECT), _columns()))
    return script^


def _names() -> List[String]:
    var names: List[String] = ["id", "v"]
    return names^


def _split_copy(first_page: Int, end_page: Int) -> String:
    return pg_copy_table_split_sql("public", "t", _names(), first_page, end_page)


def _expect(sent: List[String], var want: List[String]) raises:
    assert_equal(len(sent), len(want))
    for i in range(len(want)):
        assert_equal(sent[i], want[i])


def _split_statements(copy: String) -> List[String]:
    var want: List[String] = [
        String(_BEGIN),
        pg_set_snapshot_sql(String(_SNAPSHOT)),
        copy.copy(),
        String(_COMMIT),
    ]
    return want^


# -----------------------------------------------------------------------------
# What ends a split read
# -----------------------------------------------------------------------------


def test_a_snapshot_the_server_refuses_to_import_fails_the_read_with_no_commit() raises:
    var script = _table_script(4)
    script.add_query(_pages("r", "2000"))
    script.add_query(_export())
    script.add_query(
        FakePgQuery.error(pg_set_snapshot_sql(String(_SNAPSHOT)), String("22023"))
    )
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: snapshot "
        + read.location()
        + " sqlstate=22023 tls=require",
    )
    # The coordinator exported and ended with no COMMIT; no split ran its COPY.
    _expect(
        log.statements(1),
        [
            String(_BEGIN),
            String(_SELECT),
            String(_PAGES),
            String(PG_EXPORT_SNAPSHOT),
        ],
    )
    assert_equal(log.connection_of(_split_copy(0, 1000)), -1)
    assert_equal(log.connection_of(_split_copy(1000, -1)), -1)
    assert_true(not read.opened)


def test_a_refused_split_copy_fails_the_read_with_that_splits_refusal() raises:
    var script = _table_script(4)
    script.add_query(_pages("r", "2000"))
    script.add_query(_export())
    script.add_query(_import())
    script.add_copy(_rows(FakePgCopy(_split_copy(0, 1000), 2), 0, 1))
    script.add_copy(FakePgCopy.error(_split_copy(1000, -1), String("57014")))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: copy "
        + read.location()
        + " sqlstate=57014 tls=require",
    )
    var coordinator = log.statements(1)
    assert_equal(len(coordinator), 4)
    assert_equal(coordinator[3], String(PG_EXPORT_SNAPSHOT))


def test_a_failed_split_stops_its_connection_before_the_next_split() raises:
    # One connection reads splits 0, 1 and 2 in turn; split 0 is refused, so
    # neither later split is begun and the coordinator does not COMMIT.
    var script = _table_script(3)
    script.add_query(_pages("r", "2500"))
    script.add_query(_export())
    script.add_query(_import())
    script.add_copy(FakePgCopy.error(_split_copy(0, 1000), String("57014")))
    script.add_copy(_rows(FakePgCopy(_split_copy(1000, 2000), 2), 0, 1))
    script.add_copy(_rows(FakePgCopy(_split_copy(2000, -1), 2), 0, 1))
    var read = _Read(connections=1)
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: copy "
        + read.location()
        + " sqlstate=57014 tls=require",
    )
    assert_equal(log.connections(), 3)
    _expect(
        log.statements(2),
        [
            String(_BEGIN),
            pg_set_snapshot_sql(String(_SNAPSHOT)),
            _split_copy(0, 1000),
        ],
    )
    assert_equal(log.connection_of(_split_copy(1000, 2000)), -1)
    assert_equal(log.connection_of(_split_copy(2000, -1)), -1)
    assert_equal(len(log.statements(1)), 4)


def test_an_export_that_is_not_a_snapshot_id_is_refused_before_any_split() raises:
    var script = _table_script(2)
    script.add_query(_pages("r", "2000"))
    script.add_query(_export("1'; SELECT 1; --"))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "STORAGE_MALFORMED: snapshot "
        + read.location()
        + " tls=require: the server's answer to pg_export_snapshot() is not"
        " a snapshot id",
    )
    assert_equal(log.connections(), 2)
    assert_equal(len(log.statements(1)), 4)


def test_a_pages_statement_the_server_refuses_is_a_server_error() raises:
    var script = _table_script(2)
    script.add_query(FakePgQuery.error(String(_PAGES), String("42501")))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: split "
        + read.location()
        + " sqlstate=42501 tls=require",
    )
    assert_equal(len(log.statements(1)), 3)


def test_a_refused_coordinator_commit_fails_the_read_after_every_split() raises:
    # Connection 1 is the coordinator (the probe is 0); only its COMMIT is
    # refused, after both splits committed.
    var script = _table_script(4, commit_sqlstate="40001", commit_connection=1)
    script.add_query(_pages("r", "2000"))
    script.add_query(_export())
    script.add_query(_import())
    script.add_copy(_rows(FakePgCopy(_split_copy(0, 1000), 2), 0, 1))
    script.add_copy(_rows(FakePgCopy(_split_copy(1000, -1), 2), 1, 1))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: commit "
        + read.location()
        + " sqlstate=40001 tls=require",
    )
    _expect(
        log.statements(1),
        [
            String(_BEGIN),
            String(_SELECT),
            String(_PAGES),
            String(PG_EXPORT_SNAPSHOT),
            String(_COMMIT),
        ],
    )
    var copies: List[String] = [_split_copy(0, 1000), _split_copy(1000, -1)]
    for i in range(2):
        _expect(
            log.statements(log.connection_of(copies[i])),
            _split_statements(copies[i]),
        )
    assert_true(not read.opened)


def _one_split_read(var pages: FakePgQuery) raises:
    """A table whose pages answer is `pages` is read as one COPY on the
    coordinator, with no export."""
    var script = _table_script(2)
    script.add_query(pages^)
    var copy = pg_copy_table_sql("public", "t", _names(), -1)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 1))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 2)
    _expect(
        log.statements(1),
        [
            String(_BEGIN),
            String(_SELECT),
            String(_PAGES),
            copy^,
            String(_COMMIT),
        ],
    )


def test_pages_answered_with_no_row_or_no_number_are_one_split() raises:
    var names: List[String] = ["relkind", "relpages"]
    _one_split_read(FakePgQuery(String(_PAGES), names^))
    _one_split_read(_pages("r", ""))
    _one_split_read(_pages("r", "-"))
    _one_split_read(_pages("r", "25a0"))
    _one_split_read(_pages("r", "1.5"))
    _one_split_read(_pages("r", "+5"))
    _one_split_read(_pages("r", "9999999999999999999"))
    # -1 is what Postgres answers for a table never vacuumed or analyzed.
    _one_split_read(_pages("r", "-1"))
    # A row narrower than the two columns asked for.
    var narrow: List[String] = ["relkind"]
    _one_split_read(
        _one_row(String(_PAGES), narrow^, Optional(String("r")), None)
    )


def test_a_connection_lost_at_the_bounds_describe_is_a_transport_failure() raises:
    var script = FakePgScript(String(_USER), String(_PASSWORD), String("crm"))
    script.add_parse(FakePgParse.with_columns(String(_QUERY), _columns()))
    script.add_parse(FakePgParse.hang_up(String(_BOUNDS)))
    var read = _Read(query=True, partition_column="id", partition_num=2)
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_TRANSPORT: describe " + read.location() + " tls=require",
    )
    _expect(log.statements(0), [String(_QUERY), String(_BOUNDS)])


def test_an_export_that_answers_no_row_is_refused_before_any_split() raises:
    var script = _table_script(2)
    script.add_query(_pages("r", "2000"))
    var names: List[String] = ["pg_export_snapshot"]
    script.add_query(FakePgQuery(String(PG_EXPORT_SNAPSHOT), names^))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "STORAGE_MALFORMED: snapshot "
        + read.location()
        + " tls=require: the server's answer to pg_export_snapshot() is not"
        " a snapshot id",
    )
    assert_equal(log.connections(), 2)


def test_a_split_connection_whose_login_is_refused_fails_the_read() raises:
    # One split connection, connection 2 after the probe and the
    # coordinator; its login is refused, so no split is begun.
    var script = FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        connections=3,
        refuse_login_connection=2,
    )
    script.add_parse(FakePgParse.with_columns(String(_SELECT), _columns()))
    script.add_query(_pages("r", "2000"))
    script.add_query(_export())
    var read = _Read(connections=1)
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_AUTH_FAILED: connect "
        + read.location()
        + " sqlstate=28P01 tls=require credential="
        + _CRED,
    )
    assert_equal(len(log.statements(2)), 0)
    assert_equal(len(log.statements(1)), 4)


def test_a_split_that_fails_to_begin_stops_every_later_connection_before_its_begin() raises:
    # Two splits on two split connections (2 and 3, after the probe and the
    # coordinator), all connected before any begins. Split 0's connection
    # sends BEGIN and the refused import and fails; split 1's connection is
    # connected and logged in and sends nothing.
    var script = _table_script(4)
    script.add_query(_pages("r", "2000"))
    script.add_query(_export())
    script.add_query(
        FakePgQuery.error(pg_set_snapshot_sql(String(_SNAPSHOT)), String("22023"))
    )
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_SERVER_ERROR: snapshot "
        + read.location()
        + " sqlstate=22023 tls=require",
    )
    assert_equal(log.connections(), 4)
    _expect(
        log.statements(2),
        [String(_BEGIN), pg_set_snapshot_sql(String(_SNAPSHOT))],
    )
    assert_true(log.ready(3))
    assert_equal(len(log.statements(3)), 0)
    assert_equal(log.connection_of(_split_copy(0, 1000)), -1)
    assert_equal(log.connection_of(_split_copy(1000, -1)), -1)
    # The coordinator exported and ended with no COMMIT.
    assert_equal(len(log.statements(1)), 4)
    assert_equal(log.position(1, String(_COMMIT)), -1)
    assert_true(not read.opened)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

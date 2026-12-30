# Every refusal of a MySQL read, by its full message, against the fake server:
# a wrong password, a server without TLS, a certificate the roots cannot
# check, mysql_native_password, an unknown database, a credential with no
# sealed value, a missing, ambiguous, MyISAM or MEMORY table, a type komira
# does not read, a server error, a statement with no columns or more than one
# result, a connection that closes mid-read, a refused port, a schema that
# changed, a projection of a column that is gone, a binding whose params are
# refused before any connection, and a binding built without a credential's
# login and a reactor (`build_binding`), even from a login source that answers
# the empty name. No message holds the password, the user
# or the text of a server error: each assertion is the whole message, and
# `_clean` checks that the password and the user are absent from it.

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.tcp_stream import TcpListener
from db_source import DbLogin, DbLoginSource
from db_source_mysql import (
    MysqlScanResolver,
    my_columns_sql,
    my_tables_sql,
    mysql_query_binding,
    mysql_query_kind_id,
    mysql_table_binding,
    mysql_table_kind_id,
)
from db_source_mysql.mysql_sql import (
    MY_COMMIT,
    MY_ISOLATION,
    MY_SET_SESSION,
    MY_SNAPSHOT,
)
from komira_test_fake_mysql import (
    FAKE_MY_AUTH_NATIVE,
    FAKE_MY_TLS_ROOT_PATH,
    FAKE_MY_TYPE_VAR_STRING,
    FakeMyAnswer,
    FakeMyClient,
    FakeMyColumn,
    FakeMyRow,
    FakeMyScript,
    run_fake_mysql,
)
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "user-marker-5e8a"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _WRONG = "wrong-pw-marker-91bd"
comptime _SELECT = "SELECT `id`, `name` FROM `t`"
comptime _QUERY = "SELECT id, name FROM t"
comptime _TYPE_LONGLONG: UInt8 = 8

# What a Body does.
comptime _PROBE = 0
comptime _OPEN = 1


struct StaticMyLogins(DbLoginSource):
    """The logins of a test: one sealed credential, the user and password it
    holds."""

    var credential: String
    var user: String
    var password: String

    def __init__(
        out self, var credential: String, var user: String, var password: String
    ):
        self.credential = credential^
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.credential:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


struct _Body(FakeMyClient):
    var mode: Int
    var query: Bool
    var trusted: Bool
    var database: String
    var sealed_password: String
    var asks_credential: String
    var sql: String
    var learned: Schema
    var projection: Optional[List[String]]
    var port: UInt16
    var error: String

    def __init__(
        out self,
        mode: Int = _PROBE,
        query: Bool = False,
        trusted: Bool = True,
        database: String = "shop",
        sealed_password: String = _PASSWORD,
        asks_credential: String = _CRED,
        sql: String = _QUERY,
    ):
        self.mode = mode
        self.query = query
        self.trusted = trusted
        self.database = database
        self.sealed_password = sealed_password
        self.asks_credential = asks_credential
        self.sql = sql
        self.learned = _schema()
        self.projection = None
        self.port = UInt16(0)
        self.error = String("")

    def location(self) -> String:
        return "mysql://127.0.0.1:" + String(Int(self.port)) + "/" + self.database

    def table_location(self) -> String:
        return self.location() + " table=t"

    def params(self) -> ScanParams:
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(self.port))
        p.put_str("database", self.database)
        p.put_str("tls", "verify-full")
        if self.query:
            p.put_str("query", self.sql)
        else:
            p.put_str("table", "t")
        return p^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var pem: Optional[String] = None
        if self.trusted:
            pem = Optional(Path(FAKE_MY_TLS_ROOT_PATH).read_text())
        var resolver = MysqlScanResolver[StaticMyLogins](
            self.query,
            StaticMyLogins(
                String(_CRED), String(_USER), self.sealed_password.copy()
            ),
            pem^,
        )
        try:
            var reactor = _reactor()
            if self.mode == _PROBE:
                _ = resolver.learn_binding(
                    self.params(), self.asks_credential, reactor
                )
            else:
                var b: ScanBinding
                if self.query:
                    b = mysql_query_binding(
                        "127.0.0.1", Int64(port), self.database,
                        "verify-full", self.sql, self.asks_credential,
                        self.learned,
                    )
                else:
                    b = mysql_table_binding(
                        "127.0.0.1", Int64(port), self.database,
                        "verify-full", "t", self.asks_credential, self.learned,
                    )
                _ = resolver.open_scan(
                    ScanRequest(b^, self.projection.copy()), reactor
                )
        except e:
            self.error = String(e)


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _schema() -> Schema:
    return Schema.from_fields_2(
        Field("id", ArrowType.INT64, True), Field("name", ArrowType.STRING, True)
    )


def _names(*names: String) -> List[FakeMyColumn]:
    var cols = List[FakeMyColumn]()
    for n in names:
        cols.append(FakeMyColumn(n, FAKE_MY_TYPE_VAR_STRING))
    return cols^


def _info(
    name: String,
    data_type: String,
    column_type: String,
    precision: String = "",
    scale: String = "",
    collation: String = "",
) -> FakeMyRow:
    var r = FakeMyRow()
    r.add_text(name)
    r.add_text(data_type)
    r.add_text(column_type)
    for v in [precision.copy(), scale.copy(), collation.copy()]:
        if v.byte_length() == 0:
            r.add_null()
        else:
            r.add_text(v)
    return r^


def _columns_rows() -> List[FakeMyRow]:
    var rows = List[FakeMyRow]()
    rows.append(_info("id", "bigint", "bigint", "19", "0"))
    rows.append(_info("name", "varchar", "varchar(20)", "", "", "utf8mb4_bin"))
    return rows^


def _tables_row(table: String, engine: String) -> FakeMyRow:
    var r = FakeMyRow()
    r.add_text(table)
    r.add_text("BASE TABLE")
    r.add_text(engine)
    return r^


def _drop(mut s: FakeMyScript, sql: String):
    """Forget the answers of `sql`, so the one added next is the only one."""
    var i = 0
    while i < len(s.queries):
        if s.queries[i].sql == sql:
            _ = s.queries.pop(i)
        else:
            i += 1


def _set_tables(mut s: FakeMyScript, var rows: List[FakeMyRow]):
    _drop(s, my_tables_sql("t"))
    s.add_query(
        my_tables_sql("t"),
        FakeMyAnswer.rows(_names("TABLE_NAME", "TABLE_TYPE", "ENGINE"), rows^),
    )


def _set_columns(mut s: FakeMyScript, var rows: List[FakeMyRow]):
    _drop(s, my_columns_sql("t"))
    s.add_query(
        my_columns_sql("t"),
        FakeMyAnswer.rows(
            _names(
                "COLUMN_NAME",
                "DATA_TYPE",
                "COLUMN_TYPE",
                "NUMERIC_PRECISION",
                "NUMERIC_SCALE",
                "COLLATION_NAME",
            ),
            rows^,
        ),
    )


def _id_name_rows() -> List[FakeMyRow]:
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text("1")
    r.add_text("one")
    rows.append(r^)
    return rows^


def _script(
    auth: UInt8 = 0,
    tls: Bool = True,
    connections: Int = 1,
    engine: String = "InnoDB",
) -> FakeMyScript:
    var s = FakeMyScript(
        String(_USER),
        String(_PASSWORD),
        String("shop"),
        auth=auth,
        tls=tls,
        connections=connections,
    )
    s.add_query(String(MY_SET_SESSION), FakeMyAnswer.ok())
    s.add_query(String(MY_ISOLATION), FakeMyAnswer.ok())
    s.add_query(String(MY_SNAPSHOT), FakeMyAnswer.ok())
    s.add_query(String(MY_COMMIT), FakeMyAnswer.ok())
    var tables = List[FakeMyRow]()
    tables.append(_tables_row("t", engine))
    _set_tables(s, tables^)
    _set_columns(s, _columns_rows())
    s.add_query(
        String(_SELECT),
        FakeMyAnswer.rows(_names("id", "name"), _id_name_rows()),
    )
    return s^


def _query_columns() -> List[FakeMyColumn]:
    var cols = List[FakeMyColumn]()
    cols.append(FakeMyColumn("id", _TYPE_LONGLONG, 0, 20, 0, 63))
    cols.append(FakeMyColumn("name", FAKE_MY_TYPE_VAR_STRING, 0, 80, 0, 255))
    return cols^


def _query_script(
    answer: FakeMyAnswer, connections: Int = 1
) -> FakeMyScript:
    var s = FakeMyScript(
        String(_USER),
        String(_PASSWORD),
        String("shop"),
        connections=connections,
    )
    s.add_query(String(MY_SET_SESSION), FakeMyAnswer.ok())
    s.add_query(String(MY_ISOLATION), FakeMyAnswer.ok())
    s.add_query(String(MY_SNAPSHOT), FakeMyAnswer.ok())
    s.add_query(String(MY_COMMIT), FakeMyAnswer.ok())
    s.add_prepare(String(_QUERY), _query_columns())
    s.add_query(String(_QUERY), answer.copy())
    return s^


def _clean(message: String) raises:
    """The message holds neither the passwords nor the user."""
    assert_false(String(_PASSWORD) in message)
    assert_false(String(_WRONG) in message)
    assert_false(String(_USER) in message)


def test_a_wrong_password_is_auth_failed_naming_the_credential_only() raises:
    var body = _Body(sealed_password=_WRONG)
    var log = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_FAILED: connect "
        + body.location()
        + " at=auth error=1045 sqlstate=28000 credential="
        + _CRED,
    )
    _clean(body.error)
    assert_false(log.logged_in(0))
    assert_equal(len(log.queries(0)), 0)


def test_a_wrong_password_on_open_is_the_same_refusal() raises:
    var body = _Body(mode=_OPEN, sealed_password=_WRONG)
    var log = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_FAILED: connect "
        + body.location()
        + " at=auth error=1045 sqlstate=28000 credential="
        + _CRED,
    )
    _clean(body.error)
    assert_equal(len(log.queries(0)), 0)


def test_a_server_that_does_not_offer_tls_is_tls_required() raises:
    var body = _Body()
    var log = run_fake_mysql(_script(tls=False), body)
    assert_equal(
        body.error,
        "DATABASE_TLS_REQUIRED: connect "
        + body.location()
        + " at=greeting tls=verify-full",
    )
    _clean(body.error)
    assert_false(log.tls(0))


def test_a_certificate_the_system_roots_cannot_check_is_tls_verify_failed() raises:
    var body = _Body(trusted=False)
    _ = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_TLS_VERIFY_FAILED: connect "
        + body.location()
        + " at=tls tls=verify-full",
    )
    _clean(body.error)


def test_a_native_password_request_is_auth_method_unsupported_naming_the_credential() raises:
    var body = _Body()
    var log = run_fake_mysql(_script(auth=FAKE_MY_AUTH_NATIVE), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + body.location()
        + " at=auth method=mysql_native_password credential="
        + _CRED,
    )
    _clean(body.error)
    assert_false(log.logged_in(0))


def test_a_credential_with_no_sealed_value_is_refused_before_a_connection() raises:
    var probe = _Body(asks_credential="uri.0000000000000000")
    var log = run_fake_mysql(_script(connections=0), probe)
    assert_equal(
        probe.error,
        "CREDENTIAL_UNBOUND: credential=uri.0000000000000000 has no sealed"
        " value on this session",
    )
    assert_equal(log.connections(), 0)
    var open = _Body(mode=_OPEN, asks_credential="uri.0000000000000000")
    var open_log = run_fake_mysql(_script(connections=0), open)
    assert_equal(open.error, probe.error)
    assert_equal(open_log.connections(), 0)


def test_a_database_the_server_does_not_have_is_a_server_error() raises:
    var body = _Body(database="missing")
    _ = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: connect "
        + body.location()
        + " at=auth error=1049 sqlstate=42000 credential="
        + _CRED,
    )
    _clean(body.error)


def test_a_table_of_an_engine_without_a_snapshot_is_snapshot_unavailable() raises:
    var engines: List[String] = ["MyISAM", "MEMORY"]
    for engine in engines:
        var body = _Body()
        var log = run_fake_mysql(_script(engine=engine), body)
        assert_equal(
            body.error,
            "DATABASE_SNAPSHOT_UNAVAILABLE: describe "
            + body.table_location()
            + " engine="
            + engine
            + ": a table of this storage engine gives no consistent snapshot,"
            " which a read needs; komira reads InnoDB tables and views",
        )
        _clean(body.error)
        assert_equal(len(log.queries(0)), 2)


def test_the_open_refuses_the_same_engines_after_its_snapshot_opens() raises:
    var body = _Body(mode=_OPEN)
    var log = run_fake_mysql(_script(engine="MyISAM"), body)
    assert_equal(
        body.error,
        "DATABASE_SNAPSHOT_UNAVAILABLE: describe "
        + body.table_location()
        + " engine=MyISAM: a table of this storage engine gives no consistent"
        " snapshot, which a read needs; komira reads InnoDB tables and views",
    )
    var sent = log.queries(0)
    assert_equal(len(sent), 4)
    assert_equal(sent[3], my_tables_sql("t"))


def test_an_engine_name_that_is_not_a_plain_word_is_named_other() raises:
    var engines: List[String] = ["my engine", "", String("").join(List[String](length=65, fill="x"))]
    for engine in engines:
        var body = _Body()
        _ = run_fake_mysql(_script(engine=engine), body)
        assert_equal(
            body.error,
            "DATABASE_SNAPSHOT_UNAVAILABLE: describe "
            + body.table_location()
            + " engine=other: a table of this storage engine gives no"
            " consistent snapshot, which a read needs; komira reads InnoDB"
            " tables and views",
        )


def test_a_missing_table_is_table_not_found() raises:
    var s = _script()
    _set_tables(s, List[FakeMyRow]())
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TABLE_NOT_FOUND: describe " + body.table_location(),
    )


def test_a_table_dropped_after_the_probe_is_table_not_found_on_open() raises:
    var s = _script()
    _set_columns(s, List[FakeMyRow]())
    var body = _Body(mode=_OPEN)
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TABLE_NOT_FOUND: describe " + body.table_location(),
    )


def test_two_tables_of_one_name_are_table_ambiguous() raises:
    var s = _script()
    var rows = List[FakeMyRow]()
    rows.append(_tables_row("t", "InnoDB"))
    rows.append(_tables_row("T", "InnoDB"))
    _set_tables(s, rows^)
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TABLE_AMBIGUOUS: describe "
        + body.table_location()
        + ": the database has more than one table of this name",
    )


def test_a_type_komira_does_not_read_is_type_unsupported() raises:
    var s = _script()
    var rows = List[FakeMyRow]()
    rows.append(_info("doc", "json", "json"))
    _set_columns(s, rows^)
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TYPE_UNSUPPORTED: describe "
        + body.table_location()
        + " column=doc: MySQL type json, which komira does not read",
    )


def test_a_query_column_of_a_type_komira_does_not_read_is_type_unsupported() raises:
    var s = _query_script(FakeMyAnswer.ok())
    s.prepares.clear()
    var cols = List[FakeMyColumn]()
    cols.append(FakeMyColumn("at", 11, 0, 10, 0, 63))
    s.add_prepare(String(_QUERY), cols^)
    var body = _Body(query=True)
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TYPE_UNSUPPORTED: describe "
        + body.location()
        + " column=at: MySQL type time, which komira does not read",
    )


def test_a_decimal_without_a_readable_precision_is_malformed() raises:
    var cases: List[String] = ["", "12x", "1234567890"]
    for text in cases:
        var s = _script()
        var rows = List[FakeMyRow]()
        var r = FakeMyRow()
        r.add_text("price")
        r.add_text("decimal")
        r.add_text("decimal(10,2)")
        if text.byte_length() == 0:
            r.add_null()
        else:
            r.add_text(text)
        r.add_text("2")
        r.add_null()
        rows.append(r^)
        _set_columns(s, rows^)
        var body = _Body()
        _ = run_fake_mysql(s^, body)
        assert_equal(
            body.error,
            "STORAGE_MALFORMED: describe "
            + body.table_location()
            + " column=price: the precision of a DECIMAL is missing",
            text,
        )


def test_an_empty_precision_text_is_no_precision() raises:
    var s = _script()
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text("price")
    r.add_text("decimal")
    r.add_text("decimal(10,2)")
    r.add_text("")
    r.add_text("2")
    r.add_null()
    rows.append(r^)
    _set_columns(s, rows^)
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "STORAGE_MALFORMED: describe "
        + body.table_location()
        + " column=price: the precision of a DECIMAL is missing",
    )


def test_a_statement_the_server_refuses_to_prepare_is_a_server_error() raises:
    var s = _query_script(FakeMyAnswer.ok())
    s.prepares.clear()
    s.add_prepare_error(String(_QUERY), 1146, String("42S02"))
    var body = _Body(query=True)
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=prepare error=1146 sqlstate=42S02",
    )
    _clean(body.error)


def test_a_statement_with_no_columns_is_query_not_one_result() raises:
    var s = _query_script(FakeMyAnswer.ok())
    s.prepares.clear()
    s.add_prepare(String(_QUERY), List[FakeMyColumn]())
    var body = _Body(query=True)
    _ = run_fake_mysql(s^, body)
    assert_equal(
        body.error,
        "DATABASE_QUERY_NOT_ONE_RESULT: describe "
        + body.location()
        + ": the statement returns no columns",
    )


def test_a_query_that_answers_ok_at_the_read_is_query_not_one_result() raises:
    var body = _Body(mode=_OPEN, query=True)
    _ = run_fake_mysql(_query_script(FakeMyAnswer.ok()), body)
    assert_equal(
        body.error,
        "DATABASE_QUERY_NOT_ONE_RESULT: read "
        + body.location()
        + ": the statement returns no columns",
    )


def test_a_write_refused_by_the_read_only_transaction_is_a_server_error() raises:
    var body = _Body(mode=_OPEN, query=True)
    var log = run_fake_mysql(
        _query_script(FakeMyAnswer.error(1792, String("25006"))), body
    )
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=query error=1792 sqlstate=25006",
    )
    _clean(body.error)
    var sent = log.queries(0)
    assert_equal(len(sent), 4)
    assert_equal(sent[3], _QUERY)


def test_more_than_one_result_is_query_not_one_result() raises:
    var more = FakeMyAnswer.more_results(_query_columns(), _id_name_rows())
    var body = _Body(mode=_OPEN, query=True)
    _ = run_fake_mysql(_query_script(more^), body)
    assert_equal(
        body.error,
        "DATABASE_QUERY_NOT_ONE_RESULT: query "
        + body.location()
        + " at=row",
    )


def test_a_connection_that_closes_mid_read_is_transport() raises:
    var cut = FakeMyAnswer.rows_then_close(
        _query_columns(), _id_name_rows()
    )
    var body = _Body(mode=_OPEN, query=True)
    _ = run_fake_mysql(_query_script(cut^), body)
    assert_equal(
        body.error,
        "DATABASE_TRANSPORT: query " + body.location() + " at=row",
    )


def _closed_port() raises -> UInt16:
    """A loopback port nothing listens on: the one a listener held until it
    went out of scope."""
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    return listener.local_port()


def test_a_refused_port_is_transport() raises:
    var port = _closed_port()
    var params = ScanParams()
    params.put_str("host", "127.0.0.1")
    params.put_i64("port", Int64(port))
    params.put_str("database", "shop")
    params.put_str("tls", "verify-full")
    params.put_str("table", "t")
    var resolver = MysqlScanResolver[StaticMyLogins](
        False, StaticMyLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    var refused = String("")
    var reactor = _reactor()
    try:
        _ = resolver.learn_binding(params, String(_CRED), reactor)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "DATABASE_TRANSPORT: connect mysql://127.0.0.1:"
        + String(Int(port))
        + "/shop",
    )


def test_a_retyped_added_and_dropped_column_is_schema_changed() raises:
    var retyped = _Body(mode=_OPEN)
    retyped.learned = Schema.from_fields_2(
        Field("id", ArrowType.STRING, True), Field("name", ArrowType.STRING, True)
    )
    _ = run_fake_mysql(_script(), retyped)
    assert_equal(
        retyped.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + retyped.table_location()
        + " column=id: the reader learned string and the database now has int64",
    )
    var added = _Body(mode=_OPEN)
    added.learned = Schema.from_fields_1(Field("id", ArrowType.INT64, True))
    _ = run_fake_mysql(_script(), added)
    assert_equal(
        added.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + added.table_location()
        + " column=name: the column is new",
    )
    var dropped = _Body(mode=_OPEN)
    dropped.learned = Schema.from_fields_3(
        Field("id", ArrowType.INT64, True),
        Field("name", ArrowType.STRING, True),
        Field("extra", ArrowType.INT64, True),
    )
    _ = run_fake_mysql(_script(), dropped)
    assert_equal(
        dropped.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + dropped.table_location()
        + " column=extra: the column is no longer there",
    )


def test_a_query_whose_columns_changed_is_schema_changed() raises:
    var body = _Body(mode=_OPEN, query=True)
    body.learned = Schema.from_fields_2(
        Field("id", ArrowType.STRING, True), Field("name", ArrowType.STRING, True)
    )
    var answer = FakeMyAnswer.rows(_query_columns(), _id_name_rows())
    _ = run_fake_mysql(_query_script(answer^), body)
    assert_equal(
        body.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + body.location()
        + " column=id: the reader learned string and the database now has int64",
    )


def test_a_projected_column_the_table_no_longer_has_is_schema_changed() raises:
    var body = _Body(mode=_OPEN)
    var names = List[String]()
    names.append(String("gone"))
    body.projection = Optional(names^)
    _ = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + body.table_location()
        + " column=gone: the column is no longer there",
    )


def _hand_made(kind_name: String, params: ScanParams) raises -> ScanBinding:
    return ScanBinding(
        kind_id=scan_kind_id(kind_name),
        kind_name=kind_name.copy(),
        name=String("hand-made"),
        params=params.copy(),
        schema=Schema(),
        fingerprint=UInt64(1),
        structural_id=UInt64(1),
        gate=PushdownGate.reject_all(),
        credential=String(_CRED),
    )


def test_a_binding_with_a_refused_location_never_connects() raises:
    var params = ScanParams()
    params.put_str("host", "127.0.0.1")
    params.put_i64("port", 0)
    params.put_str("database", "shop")
    params.put_str("tls", "verify-full")
    params.put_str("table", "t")
    var resolver = MysqlScanResolver[StaticMyLogins](
        False, StaticMyLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    var binding = _hand_made(String("komira.mysql.table"), params)
    var refused = String("")
    var reactor = _reactor()
    try:
        _ = resolver.open_scan(ScanRequest(binding^), reactor)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "DATABASE_LOCATION_REFUSED: decode komira.mysql.table: the param"
        " 'port' is 0, outside 1 to 65535",
    )


def test_a_probe_with_refused_params_never_connects() raises:
    var body = _Body(database="")
    var log = run_fake_mysql(_script(connections=0), body)
    assert_equal(
        body.error,
        "DATABASE_LOCATION_REFUSED: decode komira.mysql.table: the param"
        " 'database' is empty",
    )
    assert_equal(log.connections(), 0)


struct _AnyLogins(DbLoginSource):
    """A login source that gives a login for every name, the empty one too."""

    def __init__(out self):
        pass

    def login(self, credential: String, location: String) raises -> DbLogin:
        return DbLogin(String(_USER), SecretValue.from_string(String(_PASSWORD)))


def test_build_binding_with_a_login_source_that_answers_the_empty_name_is_refused() raises:
    var params = ScanParams()
    params.put_str("host", "127.0.0.1")
    params.put_i64("port", 3306)
    params.put_str("database", "shop")
    params.put_str("tls", "verify-full")
    params.put_str("table", "t")
    var resolver = MysqlScanResolver[_AnyLogins](False, _AnyLogins())
    var refused = String("")
    try:
        _ = resolver.build_binding(params)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "CREDENTIAL_UNBOUND: build mysql://127.0.0.1:3306/shop table=t: a"
        " MySQL binding is learned with a credential's login on the caller's"
        " reactor (learn_binding)",
    )


def test_a_binding_of_the_other_kind_is_refused_by_name() raises:
    var params = ScanParams()
    params.put_str("host", "127.0.0.1")
    params.put_i64("port", 3306)
    params.put_str("database", "shop")
    params.put_str("tls", "verify-full")
    params.put_str("table", "t")
    var resolver = MysqlScanResolver[StaticMyLogins](
        True, StaticMyLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    var binding = _hand_made(String("komira.mysql.table"), params)
    var refused = String("")
    var reactor = _reactor()
    try:
        _ = resolver.open_scan(ScanRequest(binding^), reactor)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.mysql.query'"
        " (id " + String(mysql_query_kind_id()) + ") refuses to open a"
        " binding of kind 'komira.mysql.table' (id "
        + String(mysql_table_kind_id()) + ")",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

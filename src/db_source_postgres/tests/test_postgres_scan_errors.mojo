# Every refusal of a Postgres read, by its full message, against the fake
# server: a wrong password, a refused TLS, an uncheckable certificate, an MD5
# or cleartext request, a credential with no sealed value, a type komira does
# not read, a server error, a missing table, a statement with no columns, a
# schema that changed, a projection of a column that is gone, and a binding
# whose params are refused before any connection. No message holds the
# password, and none holds the text of a server error: each assertion is the
# whole message, and `_clean` checks the password marker is absent from it.
#
# `pg_remap_error` and `pg_sqlstate_of` are also called directly, for the
# inputs a live server does not give a test: a transport failure, a SCRAM
# failure and a server's own error text.

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from arrow.schema import Field, Schema
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresScanResolver,
    postgres_query_binding,
    postgres_table_binding,
)
from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_sql import pg_table_pages_sql
from komira_test_fake_postgres import (
    FAKE_PG_AUTH_CLEARTEXT,
    FAKE_PG_AUTH_MD5,
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgParse,
    FakePgQuery,
    FakePgScript,
    run_fake_postgres,
)
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _WRONG = "wrong-pw-marker-91bd"
comptime _SELECT = 'SELECT * FROM "public"."t"'
comptime _COPY = 'COPY (SELECT "id", "note" FROM "public"."t") TO STDOUT (FORMAT binary)'

# What a Body does.
comptime _PROBE = 0
comptime _OPEN = 1


struct StaticPgLogins(DbLoginSource):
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


struct _Body(FakePgClient):
    var mode: Int
    var query: Bool
    var tls: String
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
        tls: String = "require",
        database: String = "crm",
        sealed_password: String = _PASSWORD,
        asks_credential: String = _CRED,
        sql: String = "",
    ):
        self.mode = mode
        self.query = query
        self.tls = tls
        self.database = database
        self.sealed_password = sealed_password
        self.asks_credential = asks_credential
        self.sql = sql
        self.learned = _schema()
        self.projection = None
        self.port = UInt16(0)
        self.error = String("")

    def location(self) -> String:
        return "postgres://127.0.0.1:" + String(Int(self.port)) + "/" + self.database

    def table_location(self) -> String:
        return self.location() + " table=public.t"

    def tls_suffix(self) -> String:
        if self.tls == "require":
            return String(" tls=require")
        return String("")

    def params(self) -> ScanParams:
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(self.port))
        p.put_str("database", self.database)
        p.put_str("tls", self.tls)
        if self.query:
            p.put_str("query", self.sql)
        else:
            p.put_str("schema", "public")
            p.put_str("table", "t")
        return p^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var resolver = PostgresScanResolver[StaticPgLogins, BlockingRuntime[NoopSink]](
            self.query,
            StaticPgLogins(
                String(_CRED), String(_USER), self.sealed_password.copy()
            ),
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
                    b = postgres_query_binding(
                        "127.0.0.1", Int64(port), self.database, self.tls,
                        self.sql, self.asks_credential, self.learned,
                    )
                else:
                    b = postgres_table_binding(
                        "127.0.0.1", Int64(port), self.database, self.tls,
                        "public", "t", self.asks_credential, self.learned,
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
        Field("id", ArrowType.INT64, True), Field("note", ArrowType.STRING, True)
    )


def _columns() -> List[FakePgColumn]:
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    cols.append(FakePgColumn("note", 25))
    return cols^


def _script(
    auth: UInt8 = 0,
    tls: Bool = True,
    connections: Int = 1,
    begin_sqlstate: String = "",
    commit_sqlstate: String = "",
) -> FakePgScript:
    var s = FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        auth=auth,
        tls_accept=tls,
        connections=connections,
        begin_sqlstate=begin_sqlstate,
        commit_sqlstate=commit_sqlstate,
    )
    s.add_parse(FakePgParse.with_columns(String(_SELECT), _columns()))
    # The table is one ctid split: an open asks for its pages, then copies it
    # on the one connection.
    var pages = FakePgQuery(
        pg_table_pages_sql("public", "t"), ["relkind", "relpages"]
    )
    pages.add_row([Optional(String("r")), Optional(String("0"))])
    s.add_query(pages^)
    return s^


def _clean(message: String) raises:
    """The message holds neither password, nor the user."""
    assert_false(String(_PASSWORD) in message)
    assert_false(String(_WRONG) in message)
    assert_false(String("user=") in message)


def test_a_wrong_password_is_auth_failed_naming_the_credential_only() raises:
    var body = _Body(sealed_password=_WRONG)
    var log = run_fake_postgres(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_FAILED: connect "
        + body.location()
        + " sqlstate=28P01 tls=require credential="
        + _CRED,
    )
    _clean(body.error)
    assert_false(log.ready(0))
    assert_equal(len(log.statements(0)), 0)


def test_a_wrong_password_on_open_is_the_same_refusal() raises:
    var body = _Body(mode=_OPEN, sealed_password=_WRONG)
    var log = run_fake_postgres(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_FAILED: connect "
        + body.location()
        + " sqlstate=28P01 tls=require credential="
        + _CRED,
    )
    _clean(body.error)
    assert_equal(len(log.statements(0)), 0)


def test_a_server_that_does_not_speak_tls_is_tls_required() raises:
    var body = _Body()
    var log = run_fake_postgres(_script(tls=False), body)
    assert_equal(
        body.error,
        "DATABASE_TLS_REQUIRED: connect " + body.location() + " tls=require",
    )
    _clean(body.error)
    assert_false(log.tls(0))


def test_a_certificate_verify_full_cannot_check_is_tls_verify_failed() raises:
    var body = _Body(tls="verify-full")
    _ = run_fake_postgres(_script(), body)
    assert_equal(
        body.error, "DATABASE_TLS_VERIFY_FAILED: connect " + body.location()
    )
    _clean(body.error)


def test_an_md5_request_is_auth_method_unsupported_naming_the_credential() raises:
    var body = _Body()
    _ = run_fake_postgres(_script(auth=FAKE_PG_AUTH_MD5), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + body.location()
        + " method=md5 tls=require credential="
        + _CRED,
    )
    _clean(body.error)


def test_a_cleartext_request_is_auth_method_unsupported_naming_the_credential() raises:
    var body = _Body()
    _ = run_fake_postgres(_script(auth=FAKE_PG_AUTH_CLEARTEXT), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + body.location()
        + " method=cleartext tls=require credential="
        + _CRED,
    )
    _clean(body.error)


def test_a_credential_with_no_sealed_value_is_refused_before_a_connection() raises:
    var body = _Body(asks_credential="uri.0000000000000000")
    var log = run_fake_postgres(_script(connections=0), body)
    assert_equal(
        body.error,
        "CREDENTIAL_UNBOUND: credential=uri.0000000000000000 has no sealed"
        " value on this session",
    )
    assert_equal(log.connections(), 0)


def test_a_database_the_server_does_not_have_is_a_server_error() raises:
    var body = _Body(database="missing")
    _ = run_fake_postgres(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: connect "
        + body.location()
        + " sqlstate=3D000 tls=require",
    )
    _clean(body.error)


def test_a_type_komira_does_not_read_is_type_unsupported() raises:
    var script = _script()
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("location", 600))
    script.parses.clear()
    script.add_parse(FakePgParse.with_columns(String(_SELECT), cols^))
    var body = _Body()
    _ = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_TYPE_UNSUPPORTED: copy "
        + body.location()
        + " column=location tls=require: Postgres type 'point', which komira"
        " does not read",
    )


def test_a_missing_relation_or_schema_is_table_not_found() raises:
    var states: List[String] = ["42P01", "3F000"]
    for state in states:
        var script = _script()
        script.parses.clear()
        script.add_parse(FakePgParse.error(String(_SELECT), state))
        var body = _Body()
        _ = run_fake_postgres(script^, body)
        assert_equal(
            body.error,
            "DATABASE_TABLE_NOT_FOUND: describe "
            + body.location()
            + " table=public.t tls=require",
        )


def test_a_missing_relation_in_a_query_is_a_server_error_with_its_sqlstate() raises:
    var sql = String("SELECT * FROM nowhere")
    var script = _script()
    script.add_parse(FakePgParse.error(sql.copy(), String("42P01")))
    var body = _Body(query=True, sql=sql)
    _ = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: describe "
        + body.location()
        + " sqlstate=42P01 tls=require",
    )


def test_another_server_error_at_describe_is_a_server_error_without_its_text() raises:
    var script = _script()
    script.parses.clear()
    script.add_parse(FakePgParse.error(String(_SELECT), String("42501")))
    var body = _Body()
    _ = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: describe "
        + body.location()
        + " sqlstate=42501 tls=require",
    )


def test_a_statement_with_no_columns_is_query_not_one_result() raises:
    var sql = String("SET x = 1")
    var script = _script()
    script.add_parse(FakePgParse.no_data(sql.copy()))
    var body = _Body(query=True, sql=sql)
    _ = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_QUERY_NOT_ONE_RESULT: describe "
        + body.location()
        + " tls=require: the statement returns no columns",
    )


def test_a_write_refused_by_the_read_only_transaction_is_a_server_error() raises:
    var script = _script()
    script.add_copy(FakePgCopy.error(String(_COPY), String("25006")))
    var body = _Body(mode=_OPEN)
    var log = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: copy "
        + body.location()
        + " sqlstate=25006 tls=require",
    )
    var sent = log.statements(0)
    assert_equal(sent[0], "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY")
    assert_equal(sent[1], _SELECT)
    assert_equal(sent[2], pg_table_pages_sql("public", "t"))
    assert_equal(sent[3], _COPY)
    assert_equal(len(sent), 4)


def test_a_refused_begin_is_a_server_error_and_nothing_is_described() raises:
    var body = _Body(mode=_OPEN)
    var log = run_fake_postgres(_script(begin_sqlstate="57014"), body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: begin "
        + body.location()
        + " sqlstate=57014 tls=require",
    )
    var sent = log.statements(0)
    assert_equal(len(sent), 1)
    assert_equal(sent[0], "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY")


def test_a_table_dropped_after_the_probe_is_table_not_found_on_open() raises:
    var script = _script()
    script.parses.clear()
    script.add_parse(FakePgParse.error(String(_SELECT), "42P01"))
    var body = _Body(mode=_OPEN)
    var log = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_TABLE_NOT_FOUND: describe "
        + body.location()
        + " table=public.t tls=require",
    )
    var sent = log.statements(0)
    assert_equal(len(sent), 2)
    assert_equal(sent[1], _SELECT)


def test_a_refused_commit_is_a_server_error_after_the_copy() raises:
    var script = _script(commit_sqlstate="40001")
    script.add_copy(FakePgCopy(String(_COPY), 2))
    var body = _Body(mode=_OPEN)
    var log = run_fake_postgres(script^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: commit "
        + body.location()
        + " sqlstate=40001 tls=require",
    )
    var sent = log.statements(0)
    assert_equal(len(sent), 5)
    assert_equal(sent[2], pg_table_pages_sql("public", "t"))
    assert_equal(sent[3], _COPY)
    assert_equal(sent[4], "COMMIT")


def test_a_retyped_added_and_dropped_column_is_schema_changed() raises:
    var retyped = _Body(mode=_OPEN)
    retyped.learned = Schema.from_fields_2(
        Field("id", ArrowType.STRING, True), Field("note", ArrowType.STRING, True)
    )
    _ = run_fake_postgres(_script(), retyped)
    assert_equal(
        retyped.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + retyped.table_location()
        + " column=id: the reader learned string and the database now has int64",
    )
    var added = _Body(mode=_OPEN)
    added.learned = Schema.from_fields_1(Field("id", ArrowType.INT64, True))
    _ = run_fake_postgres(_script(), added)
    assert_equal(
        added.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + added.table_location()
        + " column=note: the column is new",
    )
    var dropped = _Body(mode=_OPEN)
    dropped.learned = Schema.from_fields_3(
        Field("id", ArrowType.INT64, True),
        Field("note", ArrowType.STRING, True),
        Field("extra", ArrowType.INT64, True),
    )
    _ = run_fake_postgres(_script(), dropped)
    assert_equal(
        dropped.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + dropped.table_location()
        + " column=extra: the column is no longer there",
    )


def test_a_projected_column_the_table_no_longer_has_is_schema_changed() raises:
    var body = _Body(mode=_OPEN)
    var names = List[String]()
    names.append(String("gone"))
    body.projection = Optional(names^)
    _ = run_fake_postgres(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_SCHEMA_CHANGED: read "
        + body.table_location()
        + " column=gone: the column is no longer there",
    )


def test_a_binding_with_a_refused_location_never_connects() raises:
    var params = ScanParams()
    params.put_str("host", "127.0.0.1")
    params.put_i64("port", 0)
    params.put_str("database", "crm")
    params.put_str("tls", "require")
    params.put_str("schema", "public")
    params.put_str("table", "t")
    var resolver = PostgresScanResolver[StaticPgLogins, BlockingRuntime[NoopSink]](
        False, StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    var binding = ScanBinding(
        kind_id=scan_kind_id(String("komira.postgres.table")),
        kind_name=String("komira.postgres.table"),
        name=String("hand-made"),
        params=params^,
        schema=Schema(),
        fingerprint=UInt64(1),
        structural_id=UInt64(1),
        gate=PushdownGate.reject_all(),
        credential=String(_CRED),
    )
    var refused = String("")
    var reactor = _reactor()
    try:
        _ = resolver.open_scan(ScanRequest(binding^), reactor)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "DATABASE_LOCATION_REFUSED: decode komira.postgres.table: the param"
        " 'port' is 0, outside 1 to 65535",
    )


def test_a_probe_with_refused_params_never_connects() raises:
    var body = _Body()
    body.database = ""
    var log = run_fake_postgres(_script(connections=0), body)
    assert_equal(
        body.error,
        "DATABASE_LOCATION_REFUSED: decode komira.postgres.table: the param"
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
    params.put_i64("port", 5432)
    params.put_str("database", "crm")
    params.put_str("tls", "require")
    params.put_str("schema", "public")
    params.put_str("table", "t")
    var resolver = PostgresScanResolver[_AnyLogins, BlockingRuntime[NoopSink]](
        False, _AnyLogins()
    )
    var refused = String("")
    try:
        _ = resolver.build_binding(params)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "CREDENTIAL_UNBOUND: build postgres://127.0.0.1:5432/crm"
        " table=public.t: a Postgres binding is learned with a credential's"
        " login on the caller's reactor (learn_binding)",
    )


def _site() -> PgSite:
    return PgSite.of("db.example.com", 5432, "crm", PgTlsMode.require())


def _remap(text: String) -> String:
    return String(pg_remap_error(text, _site(), "connect", _CRED))


def test_a_remapped_error_never_carries_the_servers_text() raises:
    var location = "postgres://db.example.com:5432/crm"
    assert_equal(
        _remap("PgError[FATAL 28P01]: password authentication failed for user komira"),
        "DATABASE_AUTH_FAILED: connect " + location
        + " sqlstate=28P01 tls=require credential=" + _CRED,
    )
    assert_equal(
        _remap("PgError[FATAL 28000]: no pg_hba.conf entry for host"),
        "DATABASE_AUTH_FAILED: connect " + location
        + " sqlstate=28000 tls=require credential=" + _CRED,
    )
    assert_equal(
        _remap("PgError[ERROR 25006]: cannot execute INSERT secret-text"),
        "DATABASE_SERVER_ERROR: connect " + location + " sqlstate=25006 tls=require",
    )
    assert_equal(
        _remap("SCRAM: server signature verification FAILED"),
        "DATABASE_AUTH_FAILED: connect " + location
        + " tls=require credential=" + _CRED,
    )
    assert_equal(
        _remap("PgError[transport]: connection reset"),
        "DATABASE_TRANSPORT: connect " + location + " tls=require",
    )
    assert_equal(
        _remap("something unexpected with secret-text"),
        "DATABASE_TRANSPORT: connect " + location + " tls=require",
    )


def test_a_named_message_passes_through_and_a_method_refusal_gains_the_credential() raises:
    var named = String("DATABASE_TLS_REQUIRED: connect postgres://db.example.com:1/d tls=require")
    assert_equal(_remap(named), named)
    var malformed = String("STORAGE_MALFORMED: copy postgres://db.example.com:1/d: a COPY under 3 bytes")
    assert_equal(_remap(malformed), malformed)
    assert_equal(
        _remap("DATABASE_AUTH_METHOD_UNSUPPORTED: connect postgres://db.example.com:1/d method=md5"),
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect postgres://db.example.com:1/d method=md5"
        " credential=" + _CRED,
    )


def test_the_sqlstate_of_a_text_is_read_from_either_form() raises:
    assert_equal(pg_sqlstate_of("PgError[FATAL 28P01]: x"), "28P01")
    assert_equal(pg_sqlstate_of("PgError[transport]: x"), "")
    assert_equal(pg_sqlstate_of("PgError[broken"), "")
    assert_equal(
        pg_sqlstate_of("DATABASE_SERVER_ERROR: copy postgres://db.example.com:1/d sqlstate=25006 tls=require"),
        "25006",
    )
    assert_equal(
        pg_sqlstate_of("DATABASE_SERVER_ERROR: describe postgres://db.example.com:1/d sqlstate=42P01"),
        "42P01",
    )
    assert_equal(pg_sqlstate_of("no state here"), "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

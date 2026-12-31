# The MySQL kinds read end to end through the real wire client against the
# fake server (loopback, port 0, TLS verified against the fake's throwaway
# root): the probe, the open, the text rows as Arrow values, the statements
# each connection sent, the projection, the limit and the pushed WHERE as the
# fake received them, a query read, a read of no rows, a read of more rows than
# one batch holds, and the erased resolvers an engine registers.
#
# The fake logs every COM_QUERY and COM_STMT_PREPARE text a connection sent, so
# these tests assert the statements exactly: a table probe sends the session
# statement, then the two metadata queries; a query probe sends the session
# statement and one prepare (closed, never run); an open sends the session
# statement, the transaction statements, the metadata (table), the read and
# COMMIT; each connection ends with COM_QUIT.

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from db_source import DbLogin, DbLoginSource
from db_source_mysql import (
    MYSQL_SCAN_BATCH_ROWS,
    MysqlScanResolver,
    my_columns_sql,
    my_tables_sql,
    mysql_query_kind_id,
    mysql_query_resolver,
    mysql_table_binding,
    mysql_table_kind_id,
    mysql_table_resolver,
)
from db_source_mysql.mysql_sql import (
    MY_COMMIT,
    MY_ISOLATION,
    MY_SET_SESSION,
    MY_SNAPSHOT,
)
from komira_test_fake_mysql import (
    FAKE_MY_TLS_ROOT_PATH,
    FAKE_MY_TYPE_VAR_STRING,
    FakeMyAnswer,
    FakeMyClient,
    FakeMyColumn,
    FakeMyRow,
    FakeMyScript,
    run_fake_mysql,
)
from morsel.scan_morsel_resolver import ScanOpened, ScanRequest
from plan_expr.expr import BIN_AND, BIN_EQ, Expr
from plan_expr.scalar_value import ScalarValue
from scan_source.scan_binding import SCAN_EPOCH_NONE
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _TYPE_LONGLONG: UInt8 = 8

# Days and microseconds from 1970-01-01 of 2000-01-01.
comptime _DAYS_2000: Int32 = 10957
comptime _MICROS_2000: Int64 = 946684800000000

comptime _WIDE_SELECT = (
    "SELECT `id`, `name`, `price`, `day`, `ts`, `flag` FROM `t`"
)


struct StaticMyLogins(DbLoginSource):
    """The logins of a test: one sealed credential, the user and password it
    holds. Any other name is the message a session gives for a credential it
    holds no value for."""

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


def _logins() -> StaticMyLogins:
    return StaticMyLogins(String(_CRED), String(_USER), String(_PASSWORD))


struct _Body(FakeMyClient):
    """The client side of a run: probes (and opens) one scan the way an engine
    does, keeping what the test asserts."""

    var query: Bool
    var table: String
    var sql: String
    var projection: Optional[List[String]]
    var predicate: Optional[Expr]
    var limit: Int64
    var open_after: Bool
    var pushdown: Bool
    var port: UInt16
    var error: String
    var learned: Schema
    var name: String
    var credential: String
    var opened: Optional[ScanOpened]

    def __init__(
        out self,
        query: Bool = False,
        table: String = "t",
        sql: String = "",
        open_after: Bool = True,
        pushdown: Bool = True,
    ):
        self.query = query
        self.table = table
        self.sql = sql
        self.projection = None
        self.predicate = None
        self.limit = Int64(-1)
        self.open_after = open_after
        self.pushdown = pushdown
        self.port = UInt16(0)
        self.error = String("")
        self.learned = Schema()
        self.name = String("")
        self.credential = String("")
        self.opened = None

    def params(self) -> ScanParams:
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(self.port))
        p.put_str("database", "shop")
        p.put_str("tls", "verify-full")
        if self.query:
            p.put_str("query", self.sql)
        else:
            p.put_str("table", self.table)
        return p^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var resolver = MysqlScanResolver[StaticMyLogins](
            self.query,
            _logins(),
            Optional(Path(FAKE_MY_TLS_ROOT_PATH).read_text()),
            self.pushdown,
        )
        try:
            var reactor = _reactor()
            var b = resolver.learn_binding(
                self.params(), String(_CRED), reactor
            )
            self.learned = b.schema.copy()
            self.name = b.name.copy()
            self.credential = b.credential.copy()
            if self.open_after:
                var predicate = Optional[Expr](None)
                if self.predicate:
                    predicate = Optional(self.predicate.value().copy())
                var req = ScanRequest(
                    b^,
                    self.projection.copy(),
                    predicate^,
                    self.limit,
                )
                self.opened = resolver.open_scan(req, reactor)
        except e:
            self.error = String(e)


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _ok() -> FakeMyAnswer:
    return FakeMyAnswer.ok()


def _names(*names: String) -> List[FakeMyColumn]:
    var cols = List[FakeMyColumn]()
    for n in names:
        cols.append(FakeMyColumn(n, FAKE_MY_TYPE_VAR_STRING))
    return cols^


def _info_row(
    name: String,
    data_type: String,
    column_type: String,
    precision: String = "",
    scale: String = "",
    collation: String = "",
) -> FakeMyRow:
    """A row of `information_schema.COLUMNS`; an empty text is NULL."""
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


def _wide_info() -> List[FakeMyRow]:
    var rows = List[FakeMyRow]()
    rows.append(_info_row("id", "bigint", "bigint", "19", "0"))
    rows.append(
        _info_row(
            "name", "varchar", "varchar(20)", "", "", "utf8mb4_0900_bin"
        )
    )
    rows.append(_info_row("price", "decimal", "decimal(10,2)", "10", "2"))
    rows.append(_info_row("day", "date", "date"))
    rows.append(_info_row("ts", "timestamp", "timestamp"))
    rows.append(_info_row("flag", "tinyint", "tinyint(1)", "3", "0"))
    return rows^


def _tables_row(table: String, engine: String) -> List[FakeMyRow]:
    """The answer of `information_schema.TABLES`: `table`, a BASE TABLE of
    `engine`, or a VIEW with no engine when `engine` is empty."""
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text(table)
    if engine.byte_length() == 0:
        r.add_text("VIEW")
        r.add_null()
    else:
        r.add_text("BASE TABLE")
        r.add_text(engine)
    rows.append(r^)
    return rows^


def _base(
    var info: List[FakeMyRow],
    table: String = "t",
    engine: String = "InnoDB",
    connections: Int = 2,
) -> FakeMyScript:
    """A script that serves the session, transaction and metadata statements
    of `table` (its columns `info`)."""
    var s = FakeMyScript(
        String(_USER),
        String(_PASSWORD),
        String("shop"),
        connections=connections,
    )
    s.add_query(String(MY_SET_SESSION), _ok())
    s.add_query(String(MY_ISOLATION), _ok())
    s.add_query(String(MY_SNAPSHOT), _ok())
    s.add_query(String(MY_COMMIT), _ok())
    s.add_query(
        my_tables_sql(table),
        FakeMyAnswer.rows(
            _names("TABLE_NAME", "TABLE_TYPE", "ENGINE"),
            _tables_row(table, engine),
        ),
    )
    s.add_query(
        my_columns_sql(table),
        FakeMyAnswer.rows(
            _names(
                "COLUMN_NAME",
                "DATA_TYPE",
                "COLUMN_TYPE",
                "NUMERIC_PRECISION",
                "NUMERIC_SCALE",
                "COLLATION_NAME",
            ),
            info^,
        ),
    )
    return s^


def _wide_rows() -> List[FakeMyRow]:
    var rows = List[FakeMyRow]()
    var a = FakeMyRow()
    a.add_text("1")
    a.add_text("Ada")
    a.add_text("12.50")
    a.add_text("1970-01-02")
    a.add_text("1970-01-01 00:00:01")
    a.add_text("1")
    rows.append(a^)
    var nulls = FakeMyRow()
    for _ in range(6):
        nulls.add_null()
    rows.append(nulls^)
    var b = FakeMyRow()
    b.add_text("-9223372036854775808")
    b.add_text("")
    b.add_text("-0.05")
    b.add_text("2000-01-01")
    b.add_text("2000-01-01 00:00:00.500000")
    b.add_text("0")
    rows.append(b^)
    return rows^


def _wide_columns() -> List[FakeMyColumn]:
    return _names("id", "name", "price", "day", "ts", "flag")


def _wide_script(select: String = _WIDE_SELECT, connections: Int = 2) -> FakeMyScript:
    var s = _base(_wide_info(), connections=connections)
    s.add_query(select.copy(), FakeMyAnswer.rows(_wide_columns(), _wide_rows()))
    return s^


def _location(port: UInt16) -> String:
    return "mysql://127.0.0.1:" + String(Int(port)) + "/shop"


def test_a_table_probe_then_open_reads_every_type_value_by_value() raises:
    var body = _Body()
    var log = run_fake_mysql(_wide_script(), body)
    assert_equal(body.error, "")

    # The probe: the columns the server described, every one nullable.
    assert_equal(body.credential, _CRED)
    assert_equal(body.name, _location(body.port) + " table=t")
    assert_equal(body.learned.num_columns(), 6)
    assert_equal(body.learned.field_name(0), "id")
    assert_true(body.learned.field_arrow_type(0) == ArrowType.INT64)
    assert_true(body.learned.field_arrow_type(1) == ArrowType.STRING)
    assert_true(body.learned.field_arrow_type(2) == ArrowType.DECIMAL128)
    assert_equal(body.learned.field_at_unchecked(2).decimal_precision, 10)
    assert_equal(body.learned.field_at_unchecked(2).decimal_scale, 2)
    assert_true(body.learned.field_arrow_type(3) == ArrowType.DATE32)
    assert_true(body.learned.field_arrow_type(4) == ArrowType.TIMESTAMP_US)
    assert_equal(body.learned.field_at_unchecked(4).timezone(), "")
    assert_true(body.learned.field_arrow_type(5) == ArrowType.BOOL)

    # The connections: a probe, then an open, each over verified TLS.
    assert_equal(log.connections(), 2)
    for c in range(2):
        assert_equal(log.user(c), _USER)
        assert_equal(log.database(c), "shop")
        assert_true(log.tls(c))
        assert_true(log.logged_in(c))
        assert_true(log.quit(c))
        assert_equal(len(log.prepares(c)), 0)
        assert_equal(log.closes(c), 0)
    var probe = log.queries(0)
    assert_equal(len(probe), 3)
    assert_equal(probe[0], MY_SET_SESSION)
    assert_equal(probe[1], my_tables_sql("t"))
    assert_equal(probe[2], my_columns_sql("t"))
    var open = log.queries(1)
    assert_equal(len(open), 7)
    assert_equal(open[0], MY_SET_SESSION)
    assert_equal(open[1], MY_ISOLATION)
    assert_equal(open[2], MY_SNAPSHOT)
    assert_equal(open[3], my_tables_sql("t"))
    assert_equal(open[4], my_columns_sql("t"))
    assert_equal(open[5], _WIDE_SELECT)
    assert_equal(open[6], MY_COMMIT)

    # The rows, cell by cell.
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 1)
    assert_equal(opened.num_rows(), 3)
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 6)
    assert_equal(batch.column_as_primitive[DType.int64](0).get(0), Int64(1))
    assert_equal(
        batch.column_as_primitive[DType.int64](0).get(2),
        Int64(-9223372036854775808),
    )
    assert_equal(batch.column_as_string(1).get(0), "Ada")
    assert_equal(batch.column_as_string(1).get(2), "")
    assert_equal(batch.column_as_decimal128(2).get_i128(0), Int128(1250))
    assert_equal(batch.column_as_decimal128(2).get_i128(2), Int128(-5))
    assert_equal(batch.column_as_primitive[DType.int32](3).get(0), Int32(1))
    assert_equal(
        batch.column_as_primitive[DType.int32](3).get(2), _DAYS_2000
    )
    assert_equal(
        batch.column_as_primitive[DType.int64](4).get(0), Int64(1000000)
    )
    assert_equal(
        batch.column_as_primitive[DType.int64](4).get(2),
        _MICROS_2000 + 500000,
    )
    assert_true(batch.column_as_boolean(5).get(0))
    assert_false(batch.column_as_boolean(5).get(2))
    for c in range(6):
        assert_false(batch.column_at(c).is_null_at(0), String(c))
        assert_true(batch.column_at(c).is_null_at(1), String(c))
        assert_false(batch.column_at(c).is_null_at(2), String(c))


def test_a_table_probe_sends_no_transaction_and_no_select() raises:
    var body = _Body(open_after=False)
    var log = run_fake_mysql(_wide_script(connections=1), body)
    assert_equal(body.error, "")
    assert_equal(body.learned.num_columns(), 6)
    assert_equal(log.connections(), 1)
    var sent = log.queries(0)
    assert_equal(len(sent), 3)
    assert_equal(sent[0], MY_SET_SESSION)
    assert_equal(sent[1], my_tables_sql("t"))
    assert_equal(sent[2], my_columns_sql("t"))
    assert_true(log.quit(0))


def test_a_view_and_an_innodb_table_in_any_case_are_read() raises:
    var engines: List[String] = ["", "innodb", "INNODB"]
    for engine in engines:
        var info = List[FakeMyRow]()
        info.append(_info_row("id", "bigint", "bigint", "19", "0"))
        var s = _base(info^, engine=engine, connections=1)
        var body = _Body(open_after=False)
        _ = run_fake_mysql(s^, body)
        assert_equal(body.error, "", engine)
        assert_equal(body.learned.num_columns(), 1, engine)


def test_names_are_quoted_in_the_metadata_and_the_select() raises:
    var info = List[FakeMyRow]()
    info.append(_info_row("na`me", "varchar", "varchar(5)", "", "", "utf8mb4_bin"))
    info.append(_info_row("o'k", "int", "int", "10", "0"))
    var s = _base(info^, table="o`r'd")
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text("x")
    rows.append(r^)
    s.add_query(
        "SELECT `na``me` FROM `o``r'd`",
        FakeMyAnswer.rows(_names("na`me"), rows^),
    )
    var body = _Body(table="o`r'd")
    var names = List[String]()
    names.append(String("na`me"))
    body.projection = Optional(names^)
    var log = run_fake_mysql(s^, body)
    assert_equal(body.error, "")
    assert_equal(
        body.name, _location(body.port) + " table=o`r'd"
    )
    var open = log.queries(1)
    assert_equal(open[3], my_tables_sql("o`r'd"))
    assert_equal(open[5], "SELECT `na``me` FROM `o``r'd`")
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 1)
    assert_equal(opened.batches[][0].column_as_string(0).get(0), "x")


def test_a_projection_and_a_limit_are_pushed_into_the_select() raises:
    var sql = "SELECT `name`, `id` FROM `t` LIMIT 1"
    var s = _base(_wide_info())
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text("Ada")
    r.add_text("1")
    rows.append(r^)
    s.add_query(sql, FakeMyAnswer.rows(_names("name", "id"), rows^))
    var body = _Body()
    var names: List[String] = ["name", "id"]
    body.projection = Optional(names^)
    body.limit = Int64(1)
    var log = run_fake_mysql(s^, body)
    assert_equal(body.error, "")
    assert_equal(log.queries(1)[5], sql)
    var opened = body.opened.take()
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.column_as_string(0).get(0), "Ada")
    assert_equal(batch.column_as_primitive[DType.int64](1).get(0), Int64(1))


def test_a_limit_of_0_reads_no_rows_on_the_learning_connection_only() raises:
    """The reader's probe: a table scan with a limit of 0 opens to no
    batches, and the only connection is the one that learned the columns."""
    var body = _Body()
    body.limit = Int64(0)
    var log = run_fake_mysql(_wide_script(connections=1), body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 1)
    assert_equal(body.learned.num_columns(), 6)
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 0)
    assert_equal(opened.num_rows(), 0)


def test_an_empty_projection_reads_every_column_in_order() raises:
    var body = _Body()
    body.projection = Optional(List[String]())
    var log = run_fake_mysql(_wide_script(), body)
    assert_equal(body.error, "")
    assert_equal(log.queries(1)[5], _WIDE_SELECT)
    assert_equal(body.opened.take().num_rows(), 3)


def _filter() -> Expr:
    var values: List[ScalarValue] = [
        ScalarValue.from_string("Ada"), ScalarValue.from_string("Bo")
    ]
    return Expr.binary(
        BIN_AND,
        Expr.binary(
            BIN_EQ,
            Expr.col_ref(String("id")),
            Expr.literal(ScalarValue.from_int64(Int64(5))),
        ),
        Expr.in_list_node(Expr.col_ref(String("name")), values^),
    )


comptime _FILTERED = (
    "SELECT `id`, `name`, `price`, `day`, `ts`, `flag` FROM `t` WHERE `id` = 5"
    " AND `name` IN ('Ada', 'Bo')"
)


def test_a_pushed_filter_is_the_where_of_the_select_and_hides_the_limit() raises:
    var body = _Body()
    body.predicate = Optional(_filter())
    body.limit = Int64(3)
    var log = run_fake_mysql(_wide_script(String(_FILTERED)), body)
    assert_equal(body.error, "")
    assert_equal(log.queries(1)[5], _FILTERED)
    assert_equal(body.opened.take().num_rows(), 3)


def test_rows_with_pushdown_off_equal_rows_with_it_on() raises:
    var on = _Body()
    on.predicate = Optional(_filter())
    var on_log = run_fake_mysql(_wide_script(String(_FILTERED)), on)
    assert_equal(on.error, "")
    assert_equal(on_log.queries(1)[5], _FILTERED)

    var off = _Body(pushdown=False)
    off.predicate = Optional(_filter())
    off.limit = Int64(2)
    var off_log = run_fake_mysql(_wide_script(), off)
    assert_equal(off.error, "")
    assert_equal(off_log.queries(1)[5], _WIDE_SELECT)

    var a = on.opened.take()
    var b = off.opened.take()
    assert_equal(a.num_rows(), b.num_rows())
    assert_equal(a.num_batches(), b.num_batches())
    for c in range(6):
        for row in range(a.num_rows()):
            assert_equal(
                a.batches[][0].column_at(c).is_null_at(row),
                b.batches[][0].column_at(c).is_null_at(row),
            )
    assert_equal(
        a.batches[][0].column_as_string(1).get(0),
        b.batches[][0].column_as_string(1).get(0),
    )
    assert_equal(
        a.batches[][0].column_as_decimal128(2).get_i128(2),
        b.batches[][0].column_as_decimal128(2).get_i128(2),
    )


def _query_columns() -> List[FakeMyColumn]:
    var cols = List[FakeMyColumn]()
    cols.append(FakeMyColumn("id", _TYPE_LONGLONG, 0, 20, 0, 63))
    cols.append(FakeMyColumn("name", FAKE_MY_TYPE_VAR_STRING, 0, 80, 0, 255))
    return cols^


def _query_rows() -> List[FakeMyRow]:
    var rows = List[FakeMyRow]()
    var a = FakeMyRow()
    a.add_text("1")
    a.add_text("Ada")
    rows.append(a^)
    var b = FakeMyRow()
    b.add_null()
    b.add_text("")
    rows.append(b^)
    return rows^


def _query_script(sql: String, connections: Int = 2) -> FakeMyScript:
    var s = FakeMyScript(
        String(_USER),
        String(_PASSWORD),
        String("shop"),
        connections=connections,
    )
    s.add_query(String(MY_SET_SESSION), _ok())
    s.add_query(String(MY_ISOLATION), _ok())
    s.add_query(String(MY_SNAPSHOT), _ok())
    s.add_query(String(MY_COMMIT), _ok())
    s.add_prepare(sql.copy(), _query_columns())
    s.add_query(sql.copy(), FakeMyAnswer.rows(_query_columns(), _query_rows()))
    return s^


def test_a_query_is_prepared_by_the_probe_and_run_as_written_by_the_open() raises:
    var sql = String("SELECT id, name FROM t WHERE id > 0;")
    var body = _Body(query=True, sql=sql)
    var log = run_fake_mysql(_query_script(sql), body)
    assert_equal(body.error, "")
    assert_equal(body.name, _location(body.port) + " query")
    assert_equal(body.learned.num_columns(), 2)
    assert_true(body.learned.field_arrow_type(0) == ArrowType.INT64)
    assert_true(body.learned.field_arrow_type(1) == ArrowType.STRING)

    # The probe prepares and closes the statement, and never runs it.
    var probe = log.queries(0)
    assert_equal(len(probe), 1)
    assert_equal(probe[0], MY_SET_SESSION)
    assert_equal(len(log.prepares(0)), 1)
    assert_equal(log.prepares(0)[0], sql)
    assert_equal(log.closes(0), 1)
    assert_true(log.quit(0))

    # The open runs the text as written inside the snapshot transaction.
    var open = log.queries(1)
    assert_equal(len(open), 5)
    assert_equal(open[0], MY_SET_SESSION)
    assert_equal(open[1], MY_ISOLATION)
    assert_equal(open[2], MY_SNAPSHOT)
    assert_equal(open[3], sql)
    assert_equal(open[4], MY_COMMIT)
    assert_equal(len(log.prepares(1)), 0)
    assert_true(log.quit(1))

    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 2)
    ref batch = opened.batches[][0]
    assert_equal(batch.column_as_primitive[DType.int64](0).get(0), Int64(1))
    assert_equal(batch.column_as_string(1).get(0), "Ada")
    assert_true(batch.column_at(0).is_null_at(1))
    assert_equal(batch.column_as_string(1).get(1), "")


def test_a_query_read_ignores_the_projection_the_filter_and_the_limit() raises:
    var sql = String("SELECT id, name FROM t")
    var body = _Body(query=True, sql=sql)
    var names: List[String] = ["name"]
    body.projection = Optional(names^)
    body.predicate = Optional(_filter())
    body.limit = Int64(1)
    var log = run_fake_mysql(_query_script(sql), body)
    assert_equal(body.error, "")
    assert_equal(log.queries(1)[3], sql)
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 2)
    assert_equal(opened.batches[][0].num_columns(), 2)


def test_a_query_with_a_limit_of_0_is_prepared_and_never_run() raises:
    """The reader's probe of a query: the statement is prepared and closed
    on the one connection that learns its columns, and never run."""
    var sql = String("SELECT id, name FROM t")
    var body = _Body(query=True, sql=sql)
    body.limit = Int64(0)
    var log = run_fake_mysql(_query_script(sql, connections=1), body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 1)
    var sent = log.queries(0)
    assert_equal(len(sent), 1)
    assert_equal(sent[0], MY_SET_SESSION)
    assert_equal(len(log.prepares(0)), 1)
    assert_equal(log.prepares(0)[0], sql)
    assert_true(log.quit(0))
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 0)
    assert_equal(opened.num_rows(), 0)


def test_a_read_of_no_rows_is_no_batches() raises:
    var s = _base(_wide_info())
    s.add_query(
        String(_WIDE_SELECT),
        FakeMyAnswer.rows(_wide_columns(), List[FakeMyRow]()),
    )
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 0)
    assert_equal(opened.num_rows(), 0)


def test_more_rows_than_one_batch_come_in_batches_of_the_batch_size() raises:
    var info = List[FakeMyRow]()
    info.append(_info_row("id", "bigint", "bigint", "19", "0"))
    var s = _base(info^)
    var rows = List[FakeMyRow]()
    for i in range(MYSQL_SCAN_BATCH_ROWS + 5):
        var r = FakeMyRow()
        r.add_text(String(i))
        rows.append(r^)
    s.add_query("SELECT `id` FROM `t`", FakeMyAnswer.rows(_names("id"), rows^))
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 2)
    assert_equal(opened.num_rows(), MYSQL_SCAN_BATCH_ROWS + 5)
    assert_equal(opened.batches[][0].num_rows(), MYSQL_SCAN_BATCH_ROWS)
    assert_equal(
        opened.batches[][0].column_as_primitive[DType.int64](0).get(
            MYSQL_SCAN_BATCH_ROWS - 1
        ),
        Int64(MYSQL_SCAN_BATCH_ROWS - 1),
    )
    assert_equal(
        opened.batches[][1].column_as_primitive[DType.int64](0).get(0),
        Int64(MYSQL_SCAN_BATCH_ROWS),
    )


def test_a_float_column_is_selected_as_double_and_read_as_the_float() raises:
    # The text resultset writes a FLOAT rounded to 6 significant digits, so a
    # table's FLOAT column is selected widened to DOUBLE, whose text is whole,
    # and read back as the FLOAT it was: 1.2345678 and not 1.23457.
    var info = List[FakeMyRow]()
    info.append(_info_row("id", "bigint", "bigint", "19", "0"))
    info.append(_info_row("f", "float", "float"))
    var s = _base(info^)
    var rows = List[FakeMyRow]()
    var r = FakeMyRow()
    r.add_text("1")
    r.add_text("1.2345677614212036")
    rows.append(r^)
    s.add_query(
        "SELECT `id`, CAST(`f` AS DOUBLE) FROM `t`",
        FakeMyAnswer.rows(_names("id", "CAST(`f` AS DOUBLE)"), rows^),
    )
    var body = _Body()
    _ = run_fake_mysql(s^, body)
    assert_equal(body.error, "")
    assert_true(body.learned.field_arrow_type(1) == ArrowType.FLOAT32)
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 1)
    assert_equal(
        opened.batches[][0].column_as_primitive[DType.float32](1).get(0),
        Float32(1.2345678),
    )


struct _ErasedBody(FakeMyClient):
    """Builds a binding through the erased resolver an engine registers (it
    trusts the system roots, so it cannot read the fake's certificate)."""

    var build_error: String

    def __init__(out self):
        self.build_error = String("")

    def run(mut self, port: UInt16) raises:
        var table = mysql_table_resolver(_logins())
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(port))
        p.put_str("database", "shop")
        p.put_str("tls", "verify-full")
        p.put_str("table", "t")
        try:
            _ = table.build_binding(p)
        except e:
            self.build_error = String(e)


def test_the_erased_resolver_builds_no_binding_without_a_credential() raises:
    var body = _ErasedBody()
    var log = run_fake_mysql(
        FakeMyScript(
            String(_USER), String(_PASSWORD), String("shop"), connections=0
        ),
        body,
    )
    # `build_binding` is the trait's params-only entry: it has no credential,
    # and the login source refuses the empty name before any connection.
    assert_equal(
        body.build_error,
        "CREDENTIAL_UNBOUND: credential= has no sealed value on this session",
    )
    assert_equal(log.connections(), 0)


def test_the_erased_resolvers_serve_the_facts_of_their_kinds() raises:
    var table = mysql_table_resolver(_logins())
    var query = mysql_query_resolver(_logins())
    assert_equal(table.kind_id(), mysql_table_kind_id())
    assert_equal(query.kind_id(), mysql_query_kind_id())
    assert_equal(table.kind_name(), "komira.mysql.table")
    assert_equal(query.kind_name(), "komira.mysql.query")
    assert_equal(table.epoch(), SCAN_EPOCH_NONE)
    assert_false(table.is_bound(table.kind_id(), 0))
    var binding = mysql_table_binding(
        "db.example.com", 3306, "shop", "verify-full", "t", String(_CRED), Schema()
    )
    assert_equal(table.resolve_snapshot(binding), UInt64(0))
    var concrete = MysqlScanResolver[StaticMyLogins](True, _logins())
    var refused = String("")
    try:
        _ = concrete.resolve_snapshot(binding)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.mysql.query'"
        " (id " + String(mysql_query_kind_id()) + ") refuses to resolve a"
        " binding of kind 'komira.mysql.table' (id "
        + String(mysql_table_kind_id()) + ")",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

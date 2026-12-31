# The Postgres kinds read end to end through the real wire client against the
# fake server (loopback, port 0, TLS in `require` mode): the probe, the open,
# the typed rows as Arrow values, the statements each connection sent, the
# projection and limit, a query read, a query that ends in `;`, an empty read,
# and a read of more rows than one batch holds.
#
# The fake logs every SQL text a connection sent, so these tests assert the
# statements exactly: a probe sends one Parse of the SELECT (no BEGIN, no
# COPY); an open sends BEGIN, the describe, the COPY and COMMIT, and an open
# of a table with no row limit asks `pg_class` for its pages after the
# describe (a table of no pages is one split; test_postgres_scan_split reads
# more).

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db_postgres.wire.pg_copy_types import I128
from db_source_postgres.postgres_sql import (
    pg_copy_query_sql,
    pg_table_pages_sql,
)
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    POSTGRES_SCAN_BATCH_ROWS,
    PostgresScanResolver,
    postgres_query_kind_id,
    postgres_query_resolver,
    postgres_table_binding,
    postgres_table_kind_id,
    postgres_table_resolver,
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
from scan_source.scan_binding import SCAN_EPOCH_NONE
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _BEGIN = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
comptime _COMMIT = "COMMIT"
comptime _COPY_TAIL = ") TO STDOUT (FORMAT binary)"

# Days and microseconds from 1970-01-01 of the fake's values (it counts from
# 2000-01-01, which is 10957 days or 946684800000000 microseconds later).
comptime _DAYS_2000: Int32 = 10957
comptime _MICROS_2000: Int64 = 946684800000000


struct StaticPgLogins(DbLoginSource):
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


struct _Body(FakePgClient):
    """The client side of a run: probes (and opens) one scan the way an engine
    does, keeping what the test asserts."""

    var query: Bool
    var schema: String
    var table: String
    var sql: String
    var projection: Optional[List[String]]
    var limit: Int64
    var open_after: Bool
    var port: UInt16
    var error: String
    var learned: Schema
    var name: String
    var credential: String
    var opened: Optional[ScanOpened]

    def __init__(
        out self,
        query: Bool = False,
        schema: String = "public",
        table: String = "t",
        sql: String = "",
        open_after: Bool = True,
    ):
        self.query = query
        self.schema = schema
        self.table = table
        self.sql = sql
        self.projection = None
        self.limit = Int64(-1)
        self.open_after = open_after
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
        p.put_str("database", "crm")
        p.put_str("tls", "require")
        if self.query:
            p.put_str("query", self.sql)
        else:
            p.put_str("schema", self.schema)
            p.put_str("table", self.table)
        return p^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var resolver = PostgresScanResolver[StaticPgLogins, BlockingRuntime[NoopSink]](
            self.query, StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
        )
        try:
            var reactor = _reactor()
            var b = resolver.learn_binding(self.params(), String(_CRED), reactor)
            self.learned = b.schema.copy()
            self.name = b.name.copy()
            self.credential = b.credential.copy()
            if self.open_after:
                var req = ScanRequest(
                    b^, self.projection.copy(), None, self.limit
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


def _script(
    connections: Int = 2,
) -> FakePgScript:
    return FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        connections=connections,
    )


def _one_split(schema: String, table: String) -> FakePgQuery:
    """The `pg_class` answer of a table of no pages: one ctid split, read on
    the open's one connection."""
    var pages = FakePgQuery(
        pg_table_pages_sql(schema, table), ["relkind", "relpages"]
    )
    pages.add_row([Optional(String("r")), Optional(String("0"))])
    return pages^


def _wide_columns() -> List[FakePgColumn]:
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("c_int2", 21))
    cols.append(FakePgColumn("c_int4", 23))
    cols.append(FakePgColumn("c_int8", 20))
    cols.append(FakePgColumn("c_float4", 700))
    cols.append(FakePgColumn("c_float8", 701))
    cols.append(FakePgColumn("c_bool", 16))
    cols.append(FakePgColumn("c_text", 25))
    cols.append(FakePgColumn("c_varchar", 1043, Int32(54)))
    cols.append(FakePgColumn("c_bytea", 17))
    cols.append(FakePgColumn("c_date", 1082))
    cols.append(FakePgColumn("c_time", 1083))
    cols.append(FakePgColumn("c_timestamp", 1114))
    cols.append(FakePgColumn("c_timestamptz", 1184))
    cols.append(FakePgColumn("c_numeric", 1700, Int32(((12 << 16) | 2) + 4)))
    return cols^


comptime _WIDE_NAMES = (
    '"c_int2", "c_int4", "c_int8", "c_float4", "c_float8", "c_bool", "c_text",'
    ' "c_varchar", "c_bytea", "c_date", "c_time", "c_timestamp",'
    ' "c_timestamptz", "c_numeric"'
)
comptime _WIDE_SELECT = 'SELECT * FROM "public"."wide"'
comptime _WIDE_COPY = (
    "COPY (SELECT " + _WIDE_NAMES + ' FROM "public"."wide"' + _COPY_TAIL
)


def _wide_rows() raises -> FakePgCopy:
    var copy = FakePgCopy(String(_WIDE_COPY), 14)
    var row = FakePgRow()
    row.add(FakePgValue.int2(7))
    row.add(FakePgValue.int4(-8))
    row.add(FakePgValue.int8(9000000000))
    row.add(FakePgValue.float4(1.5))
    row.add(FakePgValue.float8(-2.25))
    row.add(FakePgValue.boolean(True))
    row.add(FakePgValue.text("héllo"))
    row.add(FakePgValue.text("v"))
    var blob: List[UInt8] = [1, 2, 255]
    row.add(FakePgValue.bytea(blob))
    row.add(FakePgValue.date(1))
    row.add(FakePgValue.time(3600000000))
    row.add(FakePgValue.timestamp(1000000))
    row.add(FakePgValue.timestamptz(0))
    row.add(FakePgValue.numeric("12345.67"))
    copy.add_row(row)
    var nulls = FakePgRow()
    for _ in range(14):
        nulls.add(FakePgValue.null())
    copy.add_row(nulls)
    var edge = FakePgRow()
    edge.add(FakePgValue.int2(-32768))
    edge.add(FakePgValue.int4(2147483647))
    edge.add(FakePgValue.int8(-1))
    edge.add(FakePgValue.float4(0.0))
    edge.add(FakePgValue.float8(0.0))
    edge.add(FakePgValue.boolean(False))
    edge.add(FakePgValue.text(""))
    edge.add(FakePgValue.text("x"))
    edge.add(FakePgValue.bytea(List[UInt8]()))
    edge.add(FakePgValue.date(-1))
    edge.add(FakePgValue.time(0))
    edge.add(FakePgValue.timestamp(-1))
    edge.add(FakePgValue.timestamptz(1))
    edge.add(FakePgValue.numeric("-0.05"))
    copy.add_row(edge)
    return copy^


def test_a_table_probe_then_open_reads_every_type_value_by_value() raises:
    var script = _script()
    script.add_parse(FakePgParse.with_columns(String(_WIDE_SELECT), _wide_columns()))
    script.add_query(_one_split("public", "wide"))
    script.add_copy(_wide_rows())
    var body = _Body(table="wide")
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")

    # The probe: the columns the server described, every one nullable.
    assert_equal(body.credential, _CRED)
    assert_equal(
        body.name, "postgres://127.0.0.1:" + String(Int(body.port)) + "/crm table=public.wide"
    )
    assert_equal(body.learned.num_columns(), 14)
    assert_equal(body.learned.field_name(0), "c_int2")
    assert_true(body.learned.field_arrow_type(0) == ArrowType.INT16)
    assert_true(body.learned.field_arrow_type(1) == ArrowType.INT32)
    assert_true(body.learned.field_arrow_type(2) == ArrowType.INT64)
    assert_true(body.learned.field_arrow_type(3) == ArrowType.FLOAT32)
    assert_true(body.learned.field_arrow_type(4) == ArrowType.FLOAT64)
    assert_true(body.learned.field_arrow_type(5) == ArrowType.BOOL)
    assert_true(body.learned.field_arrow_type(6) == ArrowType.STRING)
    assert_true(body.learned.field_arrow_type(7) == ArrowType.STRING)
    assert_true(body.learned.field_arrow_type(8) == ArrowType.BINARY)
    assert_true(body.learned.field_arrow_type(9) == ArrowType.DATE32)
    assert_true(body.learned.field_arrow_type(10) == ArrowType.TIME64_US)
    assert_true(body.learned.field_arrow_type(11) == ArrowType.TIMESTAMP_US)
    assert_true(body.learned.field_arrow_type(12) == ArrowType.TIMESTAMP_US)
    assert_equal(body.learned.field_at_unchecked(12).timezone(), "UTC")
    assert_true(body.learned.field_arrow_type(13) == ArrowType.DECIMAL128)
    assert_equal(body.learned.field_at_unchecked(13).decimal_precision, 12)
    assert_equal(body.learned.field_at_unchecked(13).decimal_scale, 2)

    # The connections: a probe, then an open.
    assert_equal(log.connections(), 2)
    for c in range(2):
        assert_equal(log.user(c), _USER)
        assert_equal(log.database(c), "crm")
        assert_true(log.tls(c))
        assert_true(log.ready(c))
    var probe = log.statements(0)
    assert_equal(len(probe), 1)
    assert_equal(probe[0], _WIDE_SELECT)
    var open = log.statements(1)
    assert_equal(len(open), 5)
    assert_equal(open[0], _BEGIN)
    assert_equal(open[1], _WIDE_SELECT)
    assert_equal(open[2], pg_table_pages_sql("public", "wide"))
    assert_equal(open[3], _WIDE_COPY)
    assert_equal(open[4], _COMMIT)

    # The rows, cell by cell.
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 1)
    assert_equal(opened.num_rows(), 3)
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 14)
    assert_equal(batch.column_as_primitive[DType.int16](0).get(0), Int16(7))
    assert_equal(batch.column_as_primitive[DType.int16](0).get(2), Int16(-32768))
    assert_equal(batch.column_as_primitive[DType.int32](1).get(0), Int32(-8))
    assert_equal(batch.column_as_primitive[DType.int32](1).get(2), Int32(2147483647))
    assert_equal(batch.column_as_primitive[DType.int64](2).get(0), Int64(9000000000))
    assert_equal(batch.column_as_primitive[DType.int64](2).get(2), Int64(-1))
    assert_equal(batch.column_as_primitive[DType.float32](3).get(0), Float32(1.5))
    assert_equal(batch.column_as_primitive[DType.float64](4).get(0), Float64(-2.25))
    assert_true(batch.column_as_boolean(5).get(0))
    assert_false(batch.column_as_boolean(5).get(2))
    assert_equal(batch.column_as_string(6).get(0), "héllo")
    assert_equal(batch.column_as_string(6).get(2), "")
    assert_equal(batch.column_as_string(7).get(0), "v")
    assert_equal(batch.column_as_string(7).get(2), "x")
    var blob = batch.column_as_binary(8).get(0)
    assert_equal(len(blob), 3)
    assert_equal(blob[0], UInt8(1))
    assert_equal(blob[1], UInt8(2))
    assert_equal(blob[2], UInt8(255))
    assert_equal(len(batch.column_as_binary(8).get(2)), 0)
    assert_equal(batch.column_as_primitive[DType.int32](9).get(0), _DAYS_2000 + 1)
    assert_equal(batch.column_as_primitive[DType.int32](9).get(2), _DAYS_2000 - 1)
    assert_equal(batch.column_as_primitive[DType.int64](10).get(0), Int64(3600000000))
    assert_equal(batch.column_as_primitive[DType.int64](10).get(2), Int64(0))
    assert_equal(
        batch.column_as_primitive[DType.int64](11).get(0), _MICROS_2000 + 1000000
    )
    assert_equal(
        batch.column_as_primitive[DType.int64](11).get(2), _MICROS_2000 - 1
    )
    assert_equal(batch.column_as_primitive[DType.int64](12).get(0), _MICROS_2000)
    assert_equal(
        batch.column_as_primitive[DType.int64](12).get(2), _MICROS_2000 + 1
    )
    assert_equal(batch.column_as_decimal128(13).get_i128(0), I128(1234567))
    assert_equal(batch.column_as_decimal128(13).get_i128(2), I128(-5))
    for c in range(14):
        assert_false(batch.column_at(c).is_null_at(0), String(c))
        assert_true(batch.column_at(c).is_null_at(1), String(c))
        assert_false(batch.column_at(c).is_null_at(2), String(c))


def test_the_probe_sends_no_begin_and_no_copy() raises:
    var script = _script(connections=1)
    script.add_parse(FakePgParse.with_columns(String(_WIDE_SELECT), _wide_columns()))
    var body = _Body(table="wide", open_after=False)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(body.learned.num_columns(), 14)
    assert_equal(log.connections(), 1)
    assert_true(log.ready(0))
    var sent = log.statements(0)
    assert_equal(len(sent), 1)
    assert_equal(sent[0], _WIDE_SELECT)


def _t_columns() -> List[FakePgColumn]:
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("Id", 20))
    cols.append(FakePgColumn('no"te', 25))
    return cols^


def test_the_table_copy_quotes_identifiers_and_pushes_projection_and_limit() raises:
    var select = String('SELECT * FROM "My ""Schema"""."Order Items"')
    var copy_sql = String(
        'COPY (SELECT "no""te" FROM "My ""Schema"""."Order Items" LIMIT 1'
        + _COPY_TAIL
    )
    var script = _script()
    script.add_parse(FakePgParse.with_columns(select^, _t_columns()))
    var copy = FakePgCopy(copy_sql^, 1)
    var row = FakePgRow()
    row.add(FakePgValue.text("first"))
    copy.add_row(row)
    script.add_copy(copy^)
    var body = _Body(schema='My "Schema"', table="Order Items")
    var names = List[String]()
    names.append(String('no"te'))
    body.projection = Optional(names^)
    body.limit = Int64(1)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(
        body.name,
        "postgres://127.0.0.1:"
        + String(Int(body.port))
        + '/crm table=My "Schema".Order Items',
    )
    var open = log.statements(1)
    assert_equal(len(open), 4)
    assert_equal(
        open[2],
        'COPY (SELECT "no""te" FROM "My ""Schema"""."Order Items" LIMIT 1'
        + _COPY_TAIL,
    )
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 1)
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.column_as_string(0).get(0), "first")


def test_a_table_read_without_a_projection_names_every_column_in_order() raises:
    var script = _script()
    script.add_parse(
        FakePgParse.with_columns(String('SELECT * FROM "public"."t"'), _t_columns())
    )
    var copy = FakePgCopy(
        String('COPY (SELECT "Id", "no""te" FROM "public"."t"' + _COPY_TAIL), 2
    )
    var row = FakePgRow()
    row.add(FakePgValue.int8(5))
    row.add(FakePgValue.text("five"))
    copy.add_row(row)
    script.add_copy(copy^)
    script.add_query(_one_split("public", "t"))
    var body = _Body()
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.column_as_primitive[DType.int64](0).get(0), Int64(5))
    assert_equal(batch.column_as_string(1).get(0), "five")
    assert_equal(len(log.statements(1)), 5)


def test_an_empty_projection_reads_every_column_in_order() raises:
    var script = _script()
    script.add_parse(
        FakePgParse.with_columns(String('SELECT * FROM "public"."t"'), _t_columns())
    )
    var copy = FakePgCopy(
        String('COPY (SELECT "Id", "no""te" FROM "public"."t"' + _COPY_TAIL), 2
    )
    var row = FakePgRow()
    row.add(FakePgValue.int8(6))
    row.add(FakePgValue.text("six"))
    copy.add_row(row)
    script.add_copy(copy^)
    script.add_query(_one_split("public", "t"))
    var body = _Body()
    body.projection = Optional(List[String]())
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    ref batch = opened.batches[][0]
    assert_equal(batch.num_columns(), 2)
    assert_equal(batch.column_as_primitive[DType.int64](0).get(0), Int64(6))
    assert_equal(batch.column_as_string(1).get(0), "six")
    var sent = log.statements(1)
    assert_equal(len(sent), 5)
    assert_equal(sent[2], pg_table_pages_sql("public", "t"))
    assert_equal(
        sent[3], 'COPY (SELECT "Id", "no""te" FROM "public"."t"' + _COPY_TAIL
    )


def test_a_query_is_described_and_copied_as_written_and_ignores_the_limit() raises:
    var sql = String("SELECT id, note FROM t WHERE id > 1 -- keep")
    var script = _script()
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    cols.append(FakePgColumn("note", 25))
    script.add_parse(FakePgParse.with_columns(sql.copy(), cols^))
    var copy_sql = String("COPY (") + sql + String("\n") + _COPY_TAIL
    var copy = FakePgCopy(copy_sql.copy(), 2)
    for i in range(3):
        var row = FakePgRow()
        row.add(FakePgValue.int8(Int64(i)))
        row.add(FakePgValue.text("n" + String(i)))
        copy.add_row(row)
    script.add_copy(copy^)
    var body = _Body(query=True, sql=sql)
    body.limit = Int64(1)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(
        body.name, "postgres://127.0.0.1:" + String(Int(body.port)) + "/crm query"
    )
    var probe = log.statements(0)
    assert_equal(len(probe), 1)
    assert_equal(probe[0], sql)
    var open = log.statements(1)
    assert_equal(len(open), 4)
    assert_equal(open[0], _BEGIN)
    assert_equal(open[1], sql)
    assert_equal(open[2], copy_sql)
    assert_equal(open[3], _COMMIT)
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 3)
    ref batch = opened.batches[][0]
    assert_equal(batch.column_as_primitive[DType.int64](0).get(2), Int64(2))
    assert_equal(batch.column_as_string(1).get(1), "n1")


def test_a_query_ending_in_a_semicolon_is_copied_without_it() raises:
    var sql = String("SELECT id, note FROM t; \n")
    var script = _script()
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    cols.append(FakePgColumn("note", 25))
    script.add_parse(FakePgParse.with_columns(sql.copy(), cols^))
    var copy_sql = String("COPY (SELECT id, note FROM t\n") + _COPY_TAIL
    var copy = FakePgCopy(copy_sql.copy(), 2)
    var row = FakePgRow()
    row.add(FakePgValue.int8(Int64(7)))
    row.add(FakePgValue.text("seven"))
    copy.add_row(row)
    script.add_copy(copy^)
    var body = _Body(query=True, sql=sql)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var probe = log.statements(0)
    assert_equal(len(probe), 1)
    assert_equal(probe[0], sql)
    var open = log.statements(1)
    assert_equal(len(open), 4)
    assert_equal(open[1], sql)
    assert_equal(open[2], copy_sql)
    var opened = body.opened.take()
    assert_equal(opened.num_rows(), 1)
    ref batch = opened.batches[][0]
    assert_equal(batch.column_as_string(1).get(0), "seven")


def test_only_one_final_semicolon_leaves_the_copy_of_a_query() raises:
    assert_equal(pg_copy_query_sql("SELECT 1;"), "COPY (SELECT 1\n" + _COPY_TAIL)
    assert_equal(
        pg_copy_query_sql("SELECT 1 ;\t\r\n "), "COPY (SELECT 1 \n" + _COPY_TAIL
    )
    assert_equal(pg_copy_query_sql("SELECT 1;;"), "COPY (SELECT 1;\n" + _COPY_TAIL)
    assert_equal(
        pg_copy_query_sql("SELECT ';'"), "COPY (SELECT ';'\n" + _COPY_TAIL
    )
    assert_equal(
        pg_copy_query_sql("SELECT 1 -- a;b"), "COPY (SELECT 1 -- a;b\n" + _COPY_TAIL
    )
    assert_equal(pg_copy_query_sql(";"), "COPY (\n" + _COPY_TAIL)
    assert_equal(pg_copy_query_sql(" \n"), "COPY ( \n\n" + _COPY_TAIL)
    assert_equal(pg_copy_query_sql(""), "COPY (\n" + _COPY_TAIL)


def test_a_read_of_no_rows_is_no_batches() raises:
    var script = _script()
    script.add_parse(
        FakePgParse.with_columns(String('SELECT * FROM "public"."t"'), _t_columns())
    )
    script.add_copy(
        FakePgCopy(
            String('COPY (SELECT "Id", "no""te" FROM "public"."t"' + _COPY_TAIL), 2
        )
    )
    script.add_query(_one_split("public", "t"))
    var body = _Body()
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 0)
    assert_equal(len(log.statements(1)), 5)


def test_more_rows_than_one_batch_come_in_batches_of_the_batch_size() raises:
    var script = _script()
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("n", 20))
    script.add_parse(
        FakePgParse.with_columns(String('SELECT * FROM "public"."big"'), cols^)
    )
    var copy = FakePgCopy(
        String('COPY (SELECT "n" FROM "public"."big"' + _COPY_TAIL), 1
    )
    var total = POSTGRES_SCAN_BATCH_ROWS + 1
    for i in range(total):
        var row = FakePgRow()
        row.add(FakePgValue.int8(Int64(i)))
        copy.add_row(row)
    script.add_copy(copy^)
    script.add_query(_one_split("public", "big"))
    var body = _Body(table="big")
    _ = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var opened = body.opened.take()
    assert_equal(opened.num_batches(), 2)
    assert_equal(opened.batches[][0].num_rows(), POSTGRES_SCAN_BATCH_ROWS)
    assert_equal(opened.batches[][1].num_rows(), 1)
    assert_equal(
        opened.batches[][0].column_as_primitive[DType.int64](0).get(
            POSTGRES_SCAN_BATCH_ROWS - 1
        ),
        Int64(POSTGRES_SCAN_BATCH_ROWS - 1),
    )
    assert_equal(
        opened.batches[][1].column_as_primitive[DType.int64](0).get(0),
        Int64(POSTGRES_SCAN_BATCH_ROWS),
    )


struct _ErasedBody(FakePgClient):
    """Reads through the erased resolver an engine registers: the binding is
    built by hand (the learned columns), then opened."""

    var port: UInt16
    var error: String
    var rows: Int
    var build_error: String

    def __init__(out self):
        self.port = UInt16(0)
        self.error = String("")
        self.rows = -1
        self.build_error = String("")

    def run(mut self, port: UInt16) raises:
        self.port = port
        var table = postgres_table_resolver[StaticPgLogins, BlockingRuntime[NoopSink]](
            StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
        )
        try:
            var reactor = _reactor()
            var learned = postgres_table_binding(
                "127.0.0.1",
                Int64(port),
                "crm",
                "require",
                "public",
                "t",
                String(_CRED),
                Schema.from_fields_2(
                    Field("Id", ArrowType.INT64, True),
                    Field('no"te', ArrowType.STRING, True),
                ),
            )
            var opened = table.open_scan(ScanRequest(learned^), reactor)
            self.rows = opened.num_rows()
        except e:
            self.error = String(e)
        var p = ScanParams()
        p.put_str("host", "127.0.0.1")
        p.put_i64("port", Int64(port))
        p.put_str("database", "crm")
        p.put_str("tls", "require")
        p.put_str("schema", "public")
        p.put_str("table", "t")
        try:
            _ = table.build_binding(p)
        except e:
            self.build_error = String(e)


def test_the_erased_resolver_opens_a_binding_and_builds_none_without_a_credential() raises:
    var script = _script(connections=1)
    script.add_parse(
        FakePgParse.with_columns(String('SELECT * FROM "public"."t"'), _t_columns())
    )
    var copy = FakePgCopy(
        String('COPY (SELECT "Id", "no""te" FROM "public"."t"' + _COPY_TAIL), 2
    )
    var row = FakePgRow()
    row.add(FakePgValue.int8(1))
    row.add(FakePgValue.text("one"))
    copy.add_row(row)
    script.add_copy(copy^)
    script.add_query(_one_split("public", "t"))
    var body = _ErasedBody()
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(body.rows, 1)
    assert_equal(log.connections(), 1)
    # `build_binding` is the trait's params-only entry: it has no credential
    # and no reactor, and the login source refuses the empty name before any
    # connection.
    assert_equal(
        body.build_error,
        "CREDENTIAL_UNBOUND: credential= has no sealed value on this session",
    )


def test_the_erased_resolvers_serve_the_facts_of_their_kinds() raises:
    var table = postgres_table_resolver[
        StaticPgLogins, BlockingRuntime[NoopSink]
    ](
        StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    var query = postgres_query_resolver[
        StaticPgLogins, BlockingRuntime[NoopSink]
    ](
        StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
    )
    assert_equal(table.kind_id(), postgres_table_kind_id())
    assert_equal(query.kind_id(), postgres_query_kind_id())
    assert_equal(table.kind_name(), "komira.postgres.table")
    assert_equal(query.kind_name(), "komira.postgres.query")
    assert_equal(table.epoch(), SCAN_EPOCH_NONE)
    assert_false(table.is_bound(table.kind_id(), 0))
    var binding = postgres_table_binding(
        "db.example.com", 5432, "crm", "verify-full", "public", "t",
        String(_CRED), Schema(),
    )
    assert_equal(table.resolve_snapshot(binding), UInt64(0))
    var concrete = PostgresScanResolver[StaticPgLogins, BlockingRuntime[NoopSink]](
        True,
        StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD)),
    )
    var refused = String("")
    try:
        _ = concrete.resolve_snapshot(binding)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "SCAN_RESOLVER_FOREIGN_KIND: the resolver for 'komira.postgres.query'"
        " (id 2501594659) refuses to resolve a binding of kind"
        " 'komira.postgres.table' (id 2748951071)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

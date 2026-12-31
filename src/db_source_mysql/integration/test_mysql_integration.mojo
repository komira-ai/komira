# =============================================================================
# db_source_mysql/integration/test_mysql_integration.mojo — komira's MySQL
# scan kinds against a real server, held to DuckDB's answers. Run on the
# build farm by //src/db_source_mysql:db_source_mysql_integration, never in
# the pull request's check.
#
# The pinned MySQL 9.7 server runs in the test's scratch directory with TLS
# required on a loopback port (my_server.mojo). setup.sql makes its tables.
# The pinned DuckDB 1.5.6 reads the same tables through its mysql extension
# (duckdb_answers.sql) and writes its answers. komira reads them through
# `komira.mysql.table` and `komira.mysql.query` (TLS verified against the
# test root, the run's login) and every answer is compared:
#
#   1. DuckDB reads each column of `types` as the type the design's MySQL
#      table names for it (docs/design/database_source.md, "Column types").
#   2. komira reads each column as the type DuckDB reads it as.
#   3. komira reads each value of `types` as DuckDB reads it, row by row and
#      column by column, NULLs included.
#   4. A query read gives the types and rows DuckDB's mysql_query gives, and
#      a view is read as DuckDB reads it.
#   5. Each filter komira pushes into a table's SELECT keeps the rows the
#      same filter keeps in DuckDB.
#   6. Each value komira refuses (a zero date, a TINYINT(1) of 2, a zero
#      month or day) is refused by name with its full message, and what
#      DuckDB reads instead is held: NULL, true, or its own refusal.
#   7. Each type the design refuses is refused by name at the probe, and what
#      DuckDB reads each as (a parity gap of komira's) is held.
#   8. A MyISAM and a MEMORY table are refused by name for their engine.
#   9. A wrong password is DATABASE_AUTH_FAILED with the server's error; a
#      missing table is DATABASE_TABLE_NOT_FOUND; a write in a query read is
#      refused by the read-only transaction and changes nothing; no message
#      holds the password.
#  10. Verified TLS against the platform's store refuses the test
#      certificate; with the test root the read runs over TLS 1.3.
#
# One server serves every test of a run: the tests only read from it.
# =============================================================================

from std.math import isinf, isnan
from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, Reactor
from db_source import DbLogin, DbLoginSource
from db_source_mysql import MysqlScanResolver, mysql_query_binding
from morsel.scan_morsel_resolver import ScanOpened, ScanRequest
from plan_expr.expr import BIN_EQ, BIN_GE, BIN_GT, BIN_LE, BIN_LT, BIN_NE, Expr
from plan_expr.scalar_value import ScalarValue
from runtime_paths import data_path
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

from my_server import MY_DATABASE, MY_USER, MyServer, TLS_FIXTURES

comptime _CRED = "uri.0123456789abcdef"
comptime _I128 = Scalar[DType.int128]

# The type DuckDB 1.5.6's mysql extension reads each column of `types` as,
# which is the design's MySQL table row by row.
comptime _TYPES = (
    "id\tINTEGER\n"
    "c_bool\tBOOLEAN\n"
    "c_bit1\tBOOLEAN\n"
    "c_int8\tTINYINT\n"
    "c_int16\tSMALLINT\n"
    "c_int24\tINTEGER\n"
    "c_int32\tINTEGER\n"
    "c_int64\tBIGINT\n"
    "c_uint8\tUTINYINT\n"
    "c_uint16\tUSMALLINT\n"
    "c_uint24\tUINTEGER\n"
    "c_uint32\tUINTEGER\n"
    "c_uint64\tUBIGINT\n"
    "c_float\tFLOAT\n"
    "c_double\tDOUBLE\n"
    "c_dec_10_2\tDECIMAL(10,2)\n"
    "c_dec_38_5\tDECIMAL(38,5)\n"
    "c_char\tVARCHAR\n"
    "c_varchar\tVARCHAR\n"
    "c_tinytext\tVARCHAR\n"
    "c_text\tVARCHAR\n"
    "c_mediumtext\tVARCHAR\n"
    "c_longtext\tVARCHAR\n"
    "c_binary\tBLOB\n"
    "c_varbinary\tBLOB\n"
    "c_tinyblob\tBLOB\n"
    "c_blob\tBLOB\n"
    "c_mediumblob\tBLOB\n"
    "c_longblob\tBLOB\n"
    "c_date\tDATE\n"
    "c_datetime\tTIMESTAMP\n"
    "c_timestamp\tTIMESTAMP\n"
    "c_year\tINTEGER\n"
)

comptime _QUERY = (
    "SELECT id, c_int32 * 2 AS doubled, CONCAT(c_varchar, '!') AS shout,"
    " c_dec_10_2 + 1 AS plus_one, c_double / 2 AS half, c_date AS day,"
    " c_datetime AS stamp FROM types WHERE id <> 3 ORDER BY id"
)


struct RunLogins(DbLoginSource):
    """The one login of the run: `komira` and this run's password."""

    var password: String

    def __init__(out self, var password: String):
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != String(_CRED):
            raise Error("CREDENTIAL_UNBOUND: credential=" + credential)
        return DbLogin(String(MY_USER), SecretValue.from_string(self.password))


# =============================================================================
# Reading through the scan kinds
# =============================================================================
def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _root() raises -> Optional[String]:
    return Optional(Path(data_path(TLS_FIXTURES + "root_ca.pem")).read_text())


def _resolver(
    server: MyServer, query: Bool, password: String = "", trusted: Bool = True
) raises -> MysqlScanResolver[RunLogins]:
    var pw = password if len(password.as_bytes()) > 0 else server.password
    var root = _root() if trusted else Optional[String](None)
    return MysqlScanResolver[RunLogins](query, RunLogins(pw^), root^)


def _params(server: MyServer) -> ScanParams:
    var p = ScanParams()
    p.put_str("host", "127.0.0.1")
    p.put_i64("port", Int64(server.port))
    p.put_str("database", MY_DATABASE)
    p.put_str("tls", "verify-full")
    return p^


def _table_params(server: MyServer, table: String) -> ScanParams:
    var p = _params(server)
    p.put_str("table", table)
    return p^


def _query_params(server: MyServer, sql: String) -> ScanParams:
    var p = _params(server)
    p.put_str("query", sql)
    return p^


def _read(
    server: MyServer,
    query: Bool,
    params: ScanParams,
    password: String = "",
    trusted: Bool = True,
    var predicate: Optional[Expr] = None,
) raises -> ScanOpened:
    var resolver = _resolver(server, query, password, trusted)
    var reactor = _reactor()
    var b = resolver.learn_binding(params, String(_CRED), reactor)
    var req = ScanRequest(b^, None, predicate^, Int64(-1))
    return resolver.open_scan(req, reactor)


def _learn(server: MyServer, query: Bool, params: ScanParams) raises -> Schema:
    var resolver = _resolver(server, query)
    var reactor = _reactor()
    return resolver.learn_binding(params, String(_CRED), reactor).schema.copy()


def _refusal(
    server: MyServer,
    query: Bool,
    params: ScanParams,
    password: String = "",
    trusted: Bool = True,
) raises -> String:
    """The message of a read that must fail; a read that succeeds fails the
    test. No message may hold the run's password."""
    var message = String("")
    try:
        _ = _read(server, query, params, password, trusted)
    except e:
        message = String(e)
    assert_true(len(message.as_bytes()) > 0, "the read was refused")
    assert_false(server.password in message, "no message holds the password")
    return message^


def _location(server: MyServer) -> String:
    return "mysql://127.0.0.1:" + String(Int(server.port)) + "/" + MY_DATABASE


def _table_location(server: MyServer, table: String) -> String:
    return _location(server) + " table=" + table


# =============================================================================
# komira's values in DuckDB's forms (duckdb_answers.sql)
# =============================================================================
def _duckdb_type(schema: Schema, i: Int) raises -> String:
    """The DuckDB name of the type komira reads column `i` as."""
    var t = schema.field_arrow_type(i)
    if t == ArrowType.BOOL:
        return "BOOLEAN"
    if t == ArrowType.INT8:
        return "TINYINT"
    if t == ArrowType.INT16:
        return "SMALLINT"
    if t == ArrowType.INT32:
        return "INTEGER"
    if t == ArrowType.INT64:
        return "BIGINT"
    if t == ArrowType.UINT8:
        return "UTINYINT"
    if t == ArrowType.UINT16:
        return "USMALLINT"
    if t == ArrowType.UINT32:
        return "UINTEGER"
    if t == ArrowType.UINT64:
        return "UBIGINT"
    if t == ArrowType.FLOAT32:
        return "FLOAT"
    if t == ArrowType.FLOAT64:
        return "DOUBLE"
    if t == ArrowType.DECIMAL128:
        ref f = schema.field_at_unchecked(i)
        return (
            "DECIMAL("
            + String(f.decimal_precision)
            + ","
            + String(f.decimal_scale)
            + ")"
        )
    if t == ArrowType.STRING:
        return "VARCHAR"
    if t == ArrowType.BINARY:
        return "BLOB"
    if t == ArrowType.DATE32:
        return "DATE"
    if t == ArrowType.TIMESTAMP_US and schema.field_at_unchecked(i).timezone() == "":
        return "TIMESTAMP"
    raise Error("test: column " + schema.field_name(i) + " has no DuckDB name")


def _schema_lines(schema: Schema) raises -> String:
    var out = String("")
    for i in range(schema.num_columns()):
        out += schema.field_name(i) + "\t" + _duckdb_type(schema, i) + "\n"
    return out^


def _hex(bytes: Span[UInt8, _]) -> String:
    comptime DIGITS = "0123456789ABCDEF"
    var out = String("")
    for b in bytes:
        out += DIGITS[byte = Int(b >> 4)]
        out += DIGITS[byte = Int(b & 0x0F)]
    return out^


def _decimal_text(unscaled: _I128, scale: Int) -> String:
    """DuckDB's text of a DECIMAL: the digits with `scale` of them after the
    point, a leading 0 before it, a `-` for a negative value."""
    var negative = unscaled < 0
    var digits = String(-unscaled if negative else unscaled)
    while len(digits.as_bytes()) <= scale:
        var padded = "0" + digits
        digits = padded^
    var n = len(digits.as_bytes())
    var text = String("-") if negative else String("")
    if scale == 0:
        return text + digits
    return text + String(digits[byte = : n - scale]) + "." + String(digits[byte = n - scale :])


def _float_cell(got: Float64, want: String, where: String) raises:
    """A float against DuckDB's text of it: `nan`, `inf`, `-inf`, or the
    shortest text that reads back as the same value."""
    if want == "nan":
        assert_true(isnan(got), where + ": NaN")
    elif want == "inf" or want == "-inf":
        assert_true(isinf(got), where + ": an infinity")
        assert_equal(got > 0, want == "inf", where + ": its sign")
    else:
        assert_equal(got, atof(want), where)


def _cell(
    batch: RecordBatch, schema: Schema, c: Int, r: Int, want: String, where: String
) raises:
    """Column `c` of row `r` of `batch` against DuckDB's answer for it."""
    if batch.column_at(c).is_null_at(r):
        assert_equal(String("NULL"), want, where)
        return
    var t = schema.field_arrow_type(c)
    if t == ArrowType.BOOL:
        assert_equal(
            String("true") if batch.column_as_boolean(c).get(r) else String("false"),
            want,
            where,
        )
    elif t == ArrowType.INT8:
        assert_equal(String(batch.column_as_primitive[DType.int8](c).get(r)), want, where)
    elif t == ArrowType.INT16:
        assert_equal(String(batch.column_as_primitive[DType.int16](c).get(r)), want, where)
    elif t == ArrowType.INT32 or t == ArrowType.DATE32:
        assert_equal(String(batch.column_as_primitive[DType.int32](c).get(r)), want, where)
    elif t == ArrowType.INT64 or t == ArrowType.TIMESTAMP_US:
        assert_equal(String(batch.column_as_primitive[DType.int64](c).get(r)), want, where)
    elif t == ArrowType.UINT8:
        assert_equal(String(batch.column_as_primitive[DType.uint8](c).get(r)), want, where)
    elif t == ArrowType.UINT16:
        assert_equal(String(batch.column_as_primitive[DType.uint16](c).get(r)), want, where)
    elif t == ArrowType.UINT32:
        assert_equal(String(batch.column_as_primitive[DType.uint32](c).get(r)), want, where)
    elif t == ArrowType.UINT64:
        assert_equal(String(batch.column_as_primitive[DType.uint64](c).get(r)), want, where)
    elif t == ArrowType.FLOAT32:
        if want == "nan" or want == "inf" or want == "-inf":
            _float_cell(Float64(batch.column_as_primitive[DType.float32](c).get(r)), want, where)
        else:
            assert_equal(
                batch.column_as_primitive[DType.float32](c).get(r),
                Float32(atof(want)),
                where,
            )
    elif t == ArrowType.FLOAT64:
        _float_cell(batch.column_as_primitive[DType.float64](c).get(r), want, where)
    elif t == ArrowType.DECIMAL128:
        assert_equal(
            _decimal_text(
                batch.column_as_decimal128(c).get_i128(r),
                schema.field_at_unchecked(c).decimal_scale,
            ),
            want,
            where,
        )
    elif t == ArrowType.STRING:
        var s = String(batch.column_as_string(c).get(r))
        assert_equal(_hex(s.as_bytes()), want, where)
    elif t == ArrowType.BINARY:
        var b = batch.column_as_binary(c).get(r)
        assert_equal(_hex(Span(b)), want, where)
    else:
        raise Error("test: " + where + " has a type the test does not compare")


def _rows(path: String) raises -> List[List[String]]:
    """The tab-separated lines of one of DuckDB's answers. A line of an empty
    text or blob has an empty cell."""
    var out = List[List[String]]()
    for line in Path(path).read_text().split("\n"):
        if len(line.as_bytes()) == 0:
            continue
        var cells = List[String]()
        for cell in line.split("\t"):
            cells.append(String(cell))
        out.append(cells^)
    return out^


def _compare_rows(opened: ScanOpened, schema: Schema, answer: String) raises:
    """Every row komira read against DuckDB's answer, matched by the first
    column (an id both readers read), every cell compared."""
    var want = _rows(answer)
    assert_equal(opened.num_rows(), len(want), "the row count")
    var seen = 0
    for bi in range(opened.num_batches()):
        ref batch = opened.batches[][bi]
        for r in range(batch.num_rows()):
            var id = String(batch.column_as_primitive[DType.int32](0).get(r))
            var found = False
            for ref line in want:
                if line[0] != id:
                    continue
                found = True
                assert_equal(len(line), schema.num_columns(), "the cells of id " + id)
                for c in range(1, schema.num_columns()):
                    _cell(
                        batch, schema, c, r, line[c],
                        "id " + id + " column " + schema.field_name(c),
                    )
            assert_true(found, "DuckDB has a row with id " + id)
            seen += 1
    assert_equal(seen, len(want), "every row of DuckDB's answer was read")


def _ids(opened: ScanOpened) raises -> String:
    """The ids of the rows read, in order, joined by `,`."""
    var ids = List[Int32]()
    for bi in range(opened.num_batches()):
        ref batch = opened.batches[][bi]
        for r in range(batch.num_rows()):
            var id = batch.column_as_primitive[DType.int32](0).get(r)
            var at = len(ids)
            while at > 0 and ids[at - 1] > id:
                at -= 1
            ids.insert(at, id)
    var out = String("")
    for i in range(len(ids)):
        if i > 0:
            out += ","
        out += String(ids[i])
    return out^


# =============================================================================
# 1-3. The type table, the types, the values
# =============================================================================
def test_duckdb_reads_every_column_as_the_design_table_says(answers: String) raises:
    assert_equal(Path(answers + "/types.tsv").read_text(), String(_TYPES))


def test_komira_reads_every_column_as_duckdb_reads_it(
    server: MyServer, answers: String
) raises:
    var schema = _learn(server, False, _table_params(server, "types"))
    assert_equal(_schema_lines(schema), Path(answers + "/types.tsv").read_text())


def test_komira_reads_every_value_as_duckdb_reads_it(
    server: MyServer, answers: String
) raises:
    var opened = _read(server, False, _table_params(server, "types"))
    var schema = _learn(server, False, _table_params(server, "types"))
    _compare_rows(opened, schema, answers + "/values.tsv")


# =============================================================================
# 4. A query read, a view
# =============================================================================
def test_a_query_read_equals_duckdb_mysql_query(
    server: MyServer, answers: String
) raises:
    var params = _query_params(server, _QUERY)
    var schema = _learn(server, True, params)
    assert_equal(_schema_lines(schema), Path(answers + "/query_types.tsv").read_text())
    _compare_rows(_read(server, True, params), schema, answers + "/query_values.tsv")


def test_a_view_is_read_as_duckdb_reads_it(server: MyServer, answers: String) raises:
    var params = _table_params(server, "types_view")
    var schema = _learn(server, False, params)
    assert_equal(_schema_lines(schema), Path(answers + "/view_types.tsv").read_text())
    _compare_rows(_read(server, False, params), schema, answers + "/view_values.tsv")


# =============================================================================
# 5. Pushed filters
# =============================================================================
def _cmp(op: UInt8, column: String, var value: ScalarValue) -> Expr:
    return Expr.binary(op, Expr.col_ref(column), Expr.literal(value^))


def test_each_pushed_filter_keeps_the_rows_duckdb_keeps(
    server: MyServer, answers: String
) raises:
    """Every filter below keeps fewer rows than the table has and never the
    row of NULLs, so a filter the read did not push, or pushed wrong, fails
    by its ids."""
    var names: List[String] = [
        "int32_ge", "uint32_eq", "decimal_lt", "bool_eq", "date_gt",
        "datetime_le", "text_in", "varchar_eq_quote", "year_ne",
    ]
    var texts: List[ScalarValue] = [
        ScalarValue.from_string("text"),
        ScalarValue.from_string("y"),
        ScalarValue.from_string("\\"),
    ]
    var filters: List[Expr] = [
        _cmp(BIN_GE, "c_int32", ScalarValue.from_int(4)),
        _cmp(BIN_EQ, "c_uint32", ScalarValue.from_uint32(UInt32(4294967295))),
        _cmp(BIN_LT, "c_dec_10_2", ScalarValue.decimal128_i128(_I128(0), 10, 2)),
        _cmp(BIN_EQ, "c_bool", ScalarValue.from_bool(True)),
        _cmp(BIN_GT, "c_date", ScalarValue.date32(Int32(0))),
        _cmp(BIN_LE, "c_datetime", ScalarValue.timestamp_micros(Int64(-1))),
        Expr.in_list_node(Expr.col_ref("c_text"), texts^),
        _cmp(BIN_EQ, "c_varchar", ScalarValue.from_string("ab\"c'")),
        _cmp(BIN_NE, "c_year", ScalarValue.from_int(2020)),
    ]
    var want = _rows(answers + "/pushed.tsv")
    assert_equal(len(want), len(names), "one answer per filter")
    for i in range(len(names)):
        assert_equal(want[i][0], names[i], "the answers are in the test's order")
        var opened = _read(
            server,
            False,
            _table_params(server, "types"),
            predicate=Optional(filters[i].copy()),
        )
        assert_equal(_ids(opened), want[i][1], names[i])


# =============================================================================
# 6. The values komira refuses, and what DuckDB reads instead
# =============================================================================
def test_each_value_komira_refuses_is_refused_by_name(
    server: MyServer, answers: String
) raises:
    var tables: List[String] = [
        "zero_date", "zero_datetime", "zero_timestamp", "zero_month",
        "zero_day", "bool_two",
    ]
    comptime ZERO = "a zero or incomplete date, which komira has no value for"
    var reasons: List[String] = [
        ZERO, ZERO, ZERO, ZERO, ZERO,
        "a TINYINT(1) value other than 0 or 1, which a BOOLEAN does not hold",
    ]
    for i in range(len(tables)):
        assert_equal(
            _refusal(server, False, _table_params(server, tables[i])),
            "DATABASE_VALUE_UNREPRESENTABLE: read "
            + _table_location(server, tables[i])
            + " column=c row=1: "
            + reasons[i],
        )
    # DuckDB reads a zero date as NULL and a TINYINT(1) of 2 as true.
    assert_equal(
        Path(answers + "/departures.tsv").read_text(),
        String(
            "bool_two\ttrue\n"
            "zero_date\tNULL\n"
            "zero_datetime\tNULL\n"
            "zero_timestamp\tNULL\n"
        ),
    )


def test_an_incomplete_date_is_refused_by_duckdb_too(
    server: MyServer, answers: String
) raises:
    var tables: List[String] = ["zero_month", "zero_day"]
    var texts: List[String] = ["2020-0-1", "2020-1-0"]
    for i in range(len(tables)):
        var out = server.duckdb_refusal(
            answers, "SELECT c FROM my." + MY_DATABASE + "." + tables[i]
        )
        assert_equal(
            out, "Conversion Error: Date out of range: " + texts[i] + "\n", tables[i]
        )


# =============================================================================
# 7. The types the design refuses
# =============================================================================
def test_each_type_the_design_refuses_is_refused_by_name(
    server: MyServer, answers: String
) raises:
    var tables: List[String] = [
        "json", "time", "enum", "set", "bit8", "decimal_65", "geometry", "point",
    ]
    var names: List[String] = [
        "json", "time", "enum", "set", "bit(8)", "decimal(65,30)", "geometry",
        "point",
    ]
    for i in range(len(tables)):
        var message = String("")
        try:
            _ = _learn(server, False, _table_params(server, "refused_" + tables[i]))
        except e:
            message = String(e)
        assert_equal(
            message,
            "DATABASE_TYPE_UNSUPPORTED: describe "
            + _table_location(server, "refused_" + tables[i])
            + " column=c: MySQL type "
            + names[i]
            + ", which komira does not read",
        )
    # What DuckDB reads each of them as: the parity gaps.
    assert_equal(
        Path(answers + "/refused_types.tsv").read_text(),
        String(
            "bit8\tBLOB\n"
            "decimal_65\tDOUBLE\n"
            "enum\tVARCHAR\n"
            "geometry\tBLOB\n"
            "json\tVARCHAR\n"
            "point\tBLOB\n"
            "set\tVARCHAR\n"
            "time\tVARCHAR\n"
        ),
    )


# =============================================================================
# 8. Engines that give no consistent snapshot
# =============================================================================
def test_a_table_of_an_engine_without_a_snapshot_is_refused_by_name(
    server: MyServer, answers: String
) raises:
    var tables: List[String] = ["engine_memory", "engine_myisam"]
    var engines: List[String] = ["MEMORY", "MyISAM"]
    for i in range(len(tables)):
        assert_equal(
            _refusal(server, False, _table_params(server, tables[i])),
            "DATABASE_SNAPSHOT_UNAVAILABLE: describe "
            + _table_location(server, tables[i])
            + " engine="
            + engines[i]
            + ": a table of this storage engine gives no consistent snapshot,"
            " which a read needs; komira reads InnoDB tables and views",
        )
    # DuckDB reads the MyISAM table's row.
    assert_equal(Path(answers + "/myisam.tsv").read_text(), String("1\n"))


# =============================================================================
# 9. A wrong password, a missing table, a write
# =============================================================================
def test_a_wrong_password_is_auth_failed_naming_the_credential(
    server: MyServer,
) raises:
    assert_equal(
        _refusal(server, False, _table_params(server, "types"), "not-the-password"),
        "DATABASE_AUTH_FAILED: connect "
        + _location(server)
        + " at=auth error=1045 sqlstate=28000 credential="
        + _CRED,
    )


def test_a_missing_table_is_table_not_found(server: MyServer) raises:
    assert_equal(
        _refusal(server, False, _table_params(server, "nowhere")),
        "DATABASE_TABLE_NOT_FOUND: describe " + _table_location(server, "nowhere"),
    )


def test_a_write_in_a_query_read_is_refused_and_changes_nothing(
    server: MyServer, answers: String
) raises:
    # The probe of a statement with no result columns refuses it.
    var update = String("UPDATE types SET c_int32 = 0")
    assert_equal(
        _refusal(server, True, _query_params(server, update)),
        "DATABASE_QUERY_NOT_ONE_RESULT: describe "
        + _location(server)
        + ": the statement returns no columns",
    )
    # A binding that carries the statement anyway reaches the server, inside
    # the read-only transaction, which refuses the write.
    var learned = _learn(server, True, _query_params(server, "SELECT c_int32 FROM types"))
    var binding = mysql_query_binding(
        "127.0.0.1", Int64(server.port), MY_DATABASE, "verify-full", update,
        _CRED, learned,
    )
    var resolver = _resolver(server, True)
    var reactor = _reactor()
    var message = String("")
    try:
        _ = resolver.open_scan(ScanRequest(binding^, None, None, Int64(-1)), reactor)
    except e:
        message = String(e)
    assert_equal(
        message,
        "DATABASE_SERVER_ERROR: query "
        + _location(server)
        + " at=query error=1792 sqlstate=25006",
    )
    var schema = _learn(server, False, _table_params(server, "types"))
    _compare_rows(
        _read(server, False, _table_params(server, "types")),
        schema,
        answers + "/values.tsv",
    )


# =============================================================================
# 10. Verified TLS
# =============================================================================
def test_verify_full_against_the_platform_store_refuses_the_test_certificate(
    server: MyServer,
) raises:
    assert_equal(
        _refusal(server, False, _table_params(server, "types"), trusted=False),
        "DATABASE_TLS_VERIFY_FAILED: connect "
        + _location(server)
        + " at=tls tls=verify-full",
    )


def test_a_read_runs_over_tls_1_3(server: MyServer) raises:
    var opened = _read(
        server,
        True,
        _query_params(
            server,
            "SELECT VARIABLE_VALUE AS v FROM performance_schema.session_status"
            " WHERE VARIABLE_NAME = 'Ssl_version'",
        ),
    )
    assert_equal(opened.num_rows(), 1)
    assert_equal(
        String(opened.batches[][0].column_as_string(0).get(0)), String("TLSv1.3")
    )


# =============================================================================
# The run: one server, DuckDB's answers, then every test. The flags the
# runner would reject are BUCK's, so main calls each test itself.
# =============================================================================
def main() raises:
    var server = MyServer.start()
    var failure = String("")
    try:
        var answers = server.dir + "/duckdb"
        server.duckdb(answers)
        test_duckdb_reads_every_column_as_the_design_table_says(answers)
        print("PASS test_duckdb_reads_every_column_as_the_design_table_says")
        test_komira_reads_every_column_as_duckdb_reads_it(server, answers)
        print("PASS test_komira_reads_every_column_as_duckdb_reads_it")
        test_komira_reads_every_value_as_duckdb_reads_it(server, answers)
        print("PASS test_komira_reads_every_value_as_duckdb_reads_it")
        test_a_query_read_equals_duckdb_mysql_query(server, answers)
        print("PASS test_a_query_read_equals_duckdb_mysql_query")
        test_a_view_is_read_as_duckdb_reads_it(server, answers)
        print("PASS test_a_view_is_read_as_duckdb_reads_it")
        test_each_pushed_filter_keeps_the_rows_duckdb_keeps(server, answers)
        print("PASS test_each_pushed_filter_keeps_the_rows_duckdb_keeps")
        test_each_value_komira_refuses_is_refused_by_name(server, answers)
        print("PASS test_each_value_komira_refuses_is_refused_by_name")
        test_an_incomplete_date_is_refused_by_duckdb_too(server, answers)
        print("PASS test_an_incomplete_date_is_refused_by_duckdb_too")
        test_each_type_the_design_refuses_is_refused_by_name(server, answers)
        print("PASS test_each_type_the_design_refuses_is_refused_by_name")
        test_a_table_of_an_engine_without_a_snapshot_is_refused_by_name(server, answers)
        print("PASS test_a_table_of_an_engine_without_a_snapshot_is_refused_by_name")
        test_a_wrong_password_is_auth_failed_naming_the_credential(server)
        print("PASS test_a_wrong_password_is_auth_failed_naming_the_credential")
        test_a_missing_table_is_table_not_found(server)
        print("PASS test_a_missing_table_is_table_not_found")
        test_a_write_in_a_query_read_is_refused_and_changes_nothing(server, answers)
        print("PASS test_a_write_in_a_query_read_is_refused_and_changes_nothing")
        test_verify_full_against_the_platform_store_refuses_the_test_certificate(server)
        print("PASS test_verify_full_against_the_platform_store_refuses_the_test_certificate")
        test_a_read_runs_over_tls_1_3(server)
        print("PASS test_a_read_runs_over_tls_1_3")
    except e:
        failure = String(e)
    server.stop()
    if len(failure.as_bytes()) > 0:
        raise Error(failure + "\n-- server log --\n" + server.log)

# =============================================================================
# db_source_postgres/integration/test_postgres_integration.mojo — komira's
# Postgres scan kinds against a real server, held to DuckDB's answers. Run on
# the build farm by //src/db_source_postgres:db_source_postgres_integration,
# never in the pull request's check.
#
# The pinned PostgreSQL 17 server runs in the test's scratch directory with
# TLS on a loopback port (pg_server.mojo). setup.sql makes its tables. The
# pinned DuckDB 1.5.6 reads the same tables through its postgres extension
# (duckdb_answers.sql) and writes its answers. komira reads them through
# `komira.postgres.table` and `komira.postgres.query` (TLS `require`, the
# superuser's login) and every answer is compared:
#
#   1. DuckDB reads each column of `types` as the type the design's Postgres
#      table names for it (docs/design/database_source.md, "Column types").
#   2. komira reads each column as the type DuckDB reads it as.
#   3. komira reads each value of `types` as DuckDB reads it, row by row and
#      column by column, NULLs included.
#   4. A query read gives the types and rows DuckDB's postgres_query gives.
#   5. A table of more than 1000 pages, read in ctid splits under one
#      exported snapshot, gives every row once: DuckDB's count and sums.
#   6. A query read cut into partition_on ranges gives the same rows.
#   7. Each value komira refuses (a date or timestamp infinity, a NaN in a
#      numeric read as DECIMAL, a timestamp past DuckDB's range) is refused
#      by name with its full message, and what DuckDB reads instead is held.
#   8. Each type the design refuses is refused by name at the probe, and
#      what DuckDB reads each as (a parity gap of komira's) is held.
#   9. A wrong password is DATABASE_AUTH_FAILED with the server's SQLSTATE; a
#      missing table is DATABASE_TABLE_NOT_FOUND; no message holds the
#      password.
#  10. `verify-full` against the platform's store refuses the test
#      certificate; the wire client with the test root and `localhost`
#      verifies it and the server reports TLS 1.3.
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
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db_postgres.wire.connection import PgConfig, PgConnection
from db_postgres.wire.pg_config import PgTlsMode
from db_postgres.wire.pg_copy_types import I128
from db_source import DbLogin, DbLoginSource
from db_source_postgres import PostgresScanResolver
from morsel.scan_morsel_resolver import ScanOpened, ScanRequest
from runtime_paths import data_path
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

from pg_server import PG_DATABASE, PG_SUPERUSER, PgServer, TLS_FIXTURES

comptime BRT = BlockingRuntime[NoopSink]
comptime _CRED = "uri.0123456789abcdef"

# The type DuckDB 1.5.6's postgres extension reads each column of `types`
# as, which is the design's Postgres table row by row.
comptime _TYPES = (
    "id\tINTEGER\n"
    "c_bool\tBOOLEAN\n"
    "c_int2\tSMALLINT\n"
    "c_int4\tINTEGER\n"
    "c_int8\tBIGINT\n"
    "c_float4\tFLOAT\n"
    "c_float8\tDOUBLE\n"
    "c_num_10_2\tDECIMAL(10,2)\n"
    "c_num_38_5\tDECIMAL(38,5)\n"
    "c_num_40_5\tDOUBLE\n"
    "c_num\tDOUBLE\n"
    "c_text\tVARCHAR\n"
    "c_varchar\tVARCHAR\n"
    "c_bpchar\tVARCHAR\n"
    "c_name\tVARCHAR\n"
    "c_bytea\tBLOB\n"
    "c_date\tDATE\n"
    "c_time\tTIME\n"
    "c_ts\tTIMESTAMP\n"
    "c_tstz\tTIMESTAMP WITH TIME ZONE\n"
)

comptime _QUERY = (
    "SELECT id, c_int4::bigint * 2 AS doubled, c_text || '!' AS shout,"
    " c_num_10_2 + 1 AS plus_one, length(c_bpchar) AS bpchar_length"
    " FROM public.types WHERE id <> 3 ORDER BY id"
)


struct RunLogins(DbLoginSource):
    """The one login of the run: the superuser and this run's password."""

    var password: String

    def __init__(out self, var password: String):
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != String(_CRED):
            raise Error("CREDENTIAL_UNBOUND: credential=" + credential)
        return DbLogin(String(PG_SUPERUSER), SecretValue.from_string(self.password))


# =============================================================================
# Reading through the scan kinds
# =============================================================================
def _params(server: PgServer, tls: String = "require") -> ScanParams:
    var p = ScanParams()
    p.put_str("host", "127.0.0.1")
    p.put_i64("port", Int64(server.port))
    p.put_str("database", PG_DATABASE)
    p.put_str("tls", tls)
    return p^


def _table_params(server: PgServer, table: String) -> ScanParams:
    var p = _params(server)
    p.put_str("schema", "public")
    p.put_str("table", table)
    return p^


def _read(
    server: PgServer, query: Bool, params: ScanParams, password: String = ""
) raises -> ScanOpened:
    var pw = password if len(password.as_bytes()) > 0 else server.password
    var resolver = PostgresScanResolver[RunLogins, BRT](query, RunLogins(pw^))
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var b = resolver.learn_binding(params, String(_CRED), reactor)
    var req = ScanRequest(b^, None, None, Int64(-1))
    return resolver.open_scan(req, reactor)


def _learn(server: PgServer, query: Bool, params: ScanParams) raises -> Schema:
    var resolver = PostgresScanResolver[RunLogins, BRT](
        query, RunLogins(server.password.copy())
    )
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return resolver.learn_binding(params, String(_CRED), reactor).schema.copy()


def _refusal(
    server: PgServer, query: Bool, params: ScanParams, password: String = ""
) raises -> String:
    """The message of a read that must fail; a read that succeeds fails the
    test. No message may hold the run's password."""
    var message = String("")
    try:
        _ = _read(server, query, params, password)
    except e:
        message = String(e)
    assert_true(len(message.as_bytes()) > 0, "the read was refused")
    assert_false(server.password in message, "no message holds the password")
    return message^


def _query_params(server: PgServer, sql: String) -> ScanParams:
    var p = _params(server)
    p.put_str("query", sql)
    return p^


def _location(server: PgServer) -> String:
    return "postgres://127.0.0.1:" + String(Int(server.port)) + "/" + PG_DATABASE


# =============================================================================
# komira's values in DuckDB's forms (duckdb_answers.sql)
# =============================================================================
def _duckdb_type(schema: Schema, i: Int) raises -> String:
    """The DuckDB name of the type komira reads column `i` as."""
    var t = schema.field_arrow_type(i)
    if t == ArrowType.BOOL:
        return "BOOLEAN"
    if t == ArrowType.INT16:
        return "SMALLINT"
    if t == ArrowType.INT32:
        return "INTEGER"
    if t == ArrowType.INT64:
        return "BIGINT"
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
    if t == ArrowType.TIME64_US:
        return "TIME"
    if t == ArrowType.TIMESTAMP_US:
        if schema.field_at_unchecked(i).timezone() == "UTC":
            return "TIMESTAMP WITH TIME ZONE"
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


def _decimal_text(unscaled: I128, scale: Int) -> String:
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
    elif t == ArrowType.INT16:
        assert_equal(String(batch.column_as_primitive[DType.int16](c).get(r)), want, where)
    elif t == ArrowType.INT32 or t == ArrowType.DATE32:
        assert_equal(String(batch.column_as_primitive[DType.int32](c).get(r)), want, where)
    elif t == ArrowType.INT64 or t == ArrowType.TIME64_US or t == ArrowType.TIMESTAMP_US:
        assert_equal(String(batch.column_as_primitive[DType.int64](c).get(r)), want, where)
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
    """The tab-separated lines of one of DuckDB's answers."""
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


# =============================================================================
# 1-3. The type table, the types, the values
# =============================================================================
def test_duckdb_reads_every_column_as_the_design_table_says(answers: String) raises:
    assert_equal(Path(answers + "/types.tsv").read_text(), String(_TYPES))


def test_komira_reads_every_column_as_duckdb_reads_it(
    server: PgServer, answers: String
) raises:
    var schema = _learn(server, False, _table_params(server, "types"))
    assert_equal(_schema_lines(schema), Path(answers + "/types.tsv").read_text())


def test_komira_reads_every_value_as_duckdb_reads_it(
    server: PgServer, answers: String
) raises:
    var opened = _read(server, False, _table_params(server, "types"))
    var schema = _learn(server, False, _table_params(server, "types"))
    _compare_rows(opened, schema, answers + "/values.tsv")


# =============================================================================
# 4. A query read
# =============================================================================
def test_a_query_read_equals_duckdb_postgres_query(
    server: PgServer, answers: String
) raises:
    var params = _query_params(server, _QUERY)
    var schema = _learn(server, True, params)
    assert_equal(_schema_lines(schema), Path(answers + "/query_types.tsv").read_text())
    _compare_rows(_read(server, True, params), schema, answers + "/query_values.tsv")


# =============================================================================
# 5-6. Splits under one snapshot
# =============================================================================
def _big_sums(opened: ScanOpened, id_col: Int, pad_col: Int) raises -> String:
    """`<rows>\t<sum of id>\t<sum of the length of pad>\n`, as big.tsv."""
    var ids = Int64(0)
    var pads = Int64(0)
    for bi in range(opened.num_batches()):
        ref batch = opened.batches[][bi]
        for r in range(batch.num_rows()):
            ids += batch.column_as_primitive[DType.int64](id_col).get(r)
            if pad_col >= 0:
                pads += Int64(len(String(batch.column_as_string(pad_col).get(r)).as_bytes()))
    return (
        String(opened.num_rows()) + "\t" + String(ids) + "\t" + String(pads) + "\n"
    )


def test_a_table_read_in_ctid_splits_reads_every_row_once(
    server: PgServer, answers: String
) raises:
    var pages = _read(
        server,
        True,
        _query_params(
            server,
            "SELECT relpages::bigint AS pages FROM pg_class"
            " WHERE oid = 'public.big'::regclass",
        ),
    )
    var n = pages.batches[][0].column_as_primitive[DType.int64](0).get(0)
    assert_true(n > 1000, "big has more pages than one split: " + String(n))
    var opened = _read(server, False, _table_params(server, "big"))
    assert_equal(
        _big_sums(opened, 0, 1), Path(answers + "/big.tsv").read_text()
    )


def test_a_query_read_in_partition_ranges_reads_every_row_once(
    server: PgServer, answers: String
) raises:
    var p = _query_params(server, "SELECT id, pad FROM public.big")
    p.put_str("partition_column", "id")
    p.put_i64("partition_num", 4)
    var opened = _read(server, True, p)
    assert_equal(
        _big_sums(opened, 0, 1), Path(answers + "/big.tsv").read_text()
    )


# =============================================================================
# 7. The values komira refuses, and what DuckDB reads instead
# =============================================================================
def test_each_value_komira_refuses_is_refused_by_name(
    server: PgServer, answers: String
) raises:
    var tables: List[String] = [
        "date_infinity", "date_minus_infinity", "ts_infinity",
        "tstz_minus_infinity", "decimal_nan", "ts_past_duckdb",
    ]
    var reasons: List[String] = [
        "infinity in a date column",
        "-infinity in a date column",
        "infinity in a timestamp column",
        "-infinity in a timestamptz column",
        "NaN in a numeric column read as DECIMAL(10, 2)",
        "a timestamp outside DuckDB's TIMESTAMP range",
    ]
    for i in range(len(tables)):
        assert_equal(
            _refusal(server, False, _table_params(server, tables[i])),
            "DATABASE_VALUE_UNREPRESENTABLE: copy "
            + _location(server)
            + " column=c tls=require: "
            + reasons[i],
        )
    # DuckDB reads the infinities as its own infinite values, a NaN in a
    # DECIMAL as NULL, and a timestamp past its range as another instant.
    assert_equal(
        Path(answers + "/departures.tsv").read_text(),
        String(
            "date_infinity\tinfinity\n"
            "date_minus_infinity\t-infinity\n"
            "decimal_nan\tNULL\n"
            "ts_infinity\tinfinity\n"
            "ts_past_duckdb\t290286-12-14 (BC) 15:58:10.448384\n"
            "tstz_minus_infinity\t-infinity\n"
        ),
    )


# =============================================================================
# 8. The types the design refuses
# =============================================================================
def _type_oid(server: PgServer, name: String) raises -> String:
    var opened = _read(
        server,
        True,
        _query_params(
            server,
            "SELECT oid::bigint AS oid FROM pg_type WHERE typname = '" + name + "'",
        ),
    )
    assert_equal(opened.num_rows(), 1, "one type is named " + name)
    return String(opened.batches[][0].column_as_primitive[DType.int64](0).get(0))


def test_each_type_the_design_refuses_is_refused_by_name(
    server: PgServer, answers: String
) raises:
    var tables: List[String] = [
        "uuid", "json", "jsonb", "interval", "timetz", "money", "int4_array",
        "text_array", "int4range", "inet", "cidr", "macaddr", "bit", "varbit",
        "xml", "tsvector", "tsquery", "oid", "enum", "composite",
    ]
    var names: List[String] = [
        "'uuid'", "'json'", "'jsonb'", "'interval'", "'timetz'", "'money'",
        "'integer[]'", "'text[]'", "'int4range'", "'inet'", "'cidr'",
        "'macaddr'", "'bit'", "'varbit'", "'xml'", "'tsvector'", "'tsquery'",
        "'oid'", "oid " + _type_oid(server, "mood"),
        "oid " + _type_oid(server, "pair"),
    ]
    for i in range(len(tables)):
        var message = String("")
        try:
            _ = _learn(server, False, _table_params(server, "refused_" + tables[i]))
        except e:
            message = String(e)
        assert_equal(
            message,
            "DATABASE_TYPE_UNSUPPORTED: copy "
            + _location(server)
            + " column=c tls=require: Postgres type "
            + names[i]
            + ", which komira does not read",
        )
    # What DuckDB reads each of them as: the parity gaps.
    assert_equal(
        Path(answers + "/refused_types.tsv").read_text(),
        String(
            "bit\tVARCHAR\n"
            "cidr\tVARCHAR\n"
            "composite\tSTRUCT(a INTEGER, b INTEGER)\n"
            "enum\tENUM('sad', 'happy')\n"
            "inet\tVARCHAR\n"
            "int4_array\tINTEGER[]\n"
            "int4range\tVARCHAR\n"
            "interval\tINTERVAL\n"
            "json\tVARCHAR\n"
            "jsonb\tVARCHAR\n"
            "macaddr\tVARCHAR\n"
            "money\tVARCHAR\n"
            "oid\tUINTEGER\n"
            "text_array\tVARCHAR[]\n"
            "timetz\tTIME WITH TIME ZONE\n"
            "tsquery\tVARCHAR\n"
            "tsvector\tVARCHAR\n"
            "uuid\tUUID\n"
            "varbit\tVARCHAR\n"
            "xml\tVARCHAR\n"
        ),
    )


# =============================================================================
# 9. A wrong password, a missing table
# =============================================================================
def test_a_wrong_password_is_auth_failed_naming_the_credential(
    server: PgServer,
) raises:
    assert_equal(
        _refusal(server, False, _table_params(server, "types"), "not-the-password"),
        "DATABASE_AUTH_FAILED: connect "
        + _location(server)
        + " sqlstate=28P01 tls=require credential="
        + _CRED,
    )


def test_a_missing_table_is_table_not_found(server: PgServer) raises:
    assert_equal(
        _refusal(server, False, _table_params(server, "nowhere")),
        "DATABASE_TABLE_NOT_FOUND: describe "
        + _location(server)
        + " table=public.nowhere tls=require",
    )


# =============================================================================
# 10. Verified TLS
# =============================================================================
def test_verify_full_against_the_platform_store_refuses_the_test_certificate(
    server: PgServer,
) raises:
    var p = _params(server, "verify-full")
    p.put_str("schema", "public")
    p.put_str("table", "types")
    assert_equal(
        _refusal(server, False, p),
        "DATABASE_TLS_VERIFY_FAILED: connect " + _location(server),
    )


def test_verify_full_with_the_test_root_connects_over_tls_1_3(
    server: PgServer,
) raises:
    var cfg = PgConfig(
        String("localhost"),
        server.port,
        String(PG_SUPERUSER),
        server.password.copy(),
        String(PG_DATABASE),
    )
    cfg.tls = PgTlsMode.verify_full(data_path(TLS_FIXTURES + "root_ca.pem"))
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var conn = PgConnection.connect[BRT](reactor, cfg^)
    var rows = conn.query[BRT](
        reactor,
        String(
            "SELECT ssl::text, version FROM pg_stat_ssl WHERE pid = pg_backend_pid()"
        ),
    )
    assert_equal(rows.__len__(), 1)
    assert_equal(rows.row(0).get_opt_text(0).value(), "true")
    assert_equal(rows.row(0).get_opt_text(1).value(), "TLSv1.3")
    conn.close()


# =============================================================================
# The run: one server, DuckDB's answers, then every test. The flags the
# runner would reject are BUCK's, so main calls each test itself.
# =============================================================================
def main() raises:
    var server = PgServer.start()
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
        test_a_query_read_equals_duckdb_postgres_query(server, answers)
        print("PASS test_a_query_read_equals_duckdb_postgres_query")
        test_a_table_read_in_ctid_splits_reads_every_row_once(server, answers)
        print("PASS test_a_table_read_in_ctid_splits_reads_every_row_once")
        test_a_query_read_in_partition_ranges_reads_every_row_once(server, answers)
        print("PASS test_a_query_read_in_partition_ranges_reads_every_row_once")
        test_each_value_komira_refuses_is_refused_by_name(server, answers)
        print("PASS test_each_value_komira_refuses_is_refused_by_name")
        test_each_type_the_design_refuses_is_refused_by_name(server, answers)
        print("PASS test_each_type_the_design_refuses_is_refused_by_name")
        test_a_wrong_password_is_auth_failed_naming_the_credential(server)
        print("PASS test_a_wrong_password_is_auth_failed_naming_the_credential")
        test_a_missing_table_is_table_not_found(server)
        print("PASS test_a_missing_table_is_table_not_found")
        test_verify_full_against_the_platform_store_refuses_the_test_certificate(server)
        print("PASS test_verify_full_against_the_platform_store_refuses_the_test_certificate")
        test_verify_full_with_the_test_root_connects_over_tls_1_3(server)
        print("PASS test_verify_full_with_the_test_root_connects_over_tls_1_3")
    except e:
        failure = String(e)
    server.stop()
    if len(failure.as_bytes()) > 0:
        raise Error(failure + "\n-- server log --\n" + server.log)

# =============================================================================
# pg_write_integration -- the held run of the Postgres table write against a
# real server
# =============================================================================
#
# A program the owner runs by hand against a Postgres server; no pull request's
# check runs it, because the check has no server (the writer's tests run
# against the fake server of //src/tests/helpers/komira_test_fake_postgres).
#
#   pg_write_integration --host <host> --port <port> --database <name>
#       --user <user> --password-file <file> --tls <verify-full|require>
#       [--schema <schema>]
#
# `--password-file` names a file that holds the password and nothing else (a
# final line feed is dropped); the password is never a flag. `--schema` is
# `public` when it is left out.
#
# The program writes a frame that holds a column of every type a new table
# gets (three rows: ordinary values, NULLs, limits) through
# `PostgresTableWriter` in each of the four modes, reads each table back with
# the Postgres query scan kind, every column cast to text on the server, and
# compares the text of every value with the one Postgres spells for it. It then
# checks the refusals that leave a table as it was: a create over a table that
# exists, a frame column the table lacks, and a `NOT NULL` violation on the
# second row of a write, which must roll the whole write back (the table keeps
# the rows it had). Every table it makes is named `komira_write_it_<case>`; it
# drops them before it starts and when it ends.
#
# It prints `PASS <case>` or `FAIL <case>: <why>` for each case and exits with
# status 1 when any failed. A value is never printed except in a `FAIL` line of
# a comparison, and the password never is.
# =============================================================================

from std.io import FileHandle
from std.sys import argv, exit
from std.sys.info import CompilationTarget

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.dictionary_array import StringDictionaryArray
from arrow.large_binary_array import LargeBinaryArray
from arrow.large_string_array import LargeStringArray
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from arrow.string_builder import ArrowStringBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from byte_buffer.heap_region import HeapRegion
from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_tls import pg_reactor_connect
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresScanResolver,
    PostgresTableWriter,
    PostgresWriteTarget,
)
from morsel.scan_morsel_resolver import ScanRequest
from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
)
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


# The name the login source answers to. The plan of a real write carries only
# this name; the user and password are held by the program.
comptime _CREDENTIAL = "pg_write_it"

comptime _NULL = "<null>"

# The tables of the cases, each dropped before the run and after it.
comptime _T_CREATE = "komira_write_it_create"
comptime _T_NEW = "komira_write_it_append_new"
comptime _T_MISMATCH = "komira_write_it_mismatch"
comptime _T_NOT_NULL = "komira_write_it_not_null"


# -----------------------------------------------------------------------------
# Flags and the login
# -----------------------------------------------------------------------------


def _flag(name: String) raises -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    raise Error("pg_write_integration: missing " + name + " <value>")


def _flag_or(name: String, fallback: String) -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    return fallback.copy()


struct _Logins(DbLoginSource):
    """The login source of the run: one credential name, the user and the
    password the flags gave."""

    var user: String
    var password: String

    def __init__(out self, var user: String, var password: String):
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != String(_CREDENTIAL):
            raise Error(
                "pg_write_integration: no login for credential=" + credential
            )
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


struct _Config(Copyable, Movable):
    """What the flags say: the server, the login, the TLS mode and the
    schema."""

    var host: String
    var port: UInt16
    var database: String
    var user: String
    var password: String
    var require: Bool
    var schema: String

    def __init__(out self) raises:
        self.host = _flag("--host")
        self.port = UInt16(Int(_flag("--port")))
        self.database = _flag("--database")
        self.user = _flag("--user")
        var file = FileHandle(_flag("--password-file"), "r")
        self.password = String(String(file.read()).strip())
        var tls = _flag("--tls")
        if tls != "verify-full" and tls != "require":
            raise Error("pg_write_integration: --tls is verify-full or require")
        self.require = tls == "require"
        self.schema = _flag_or("--schema", "public")

    def logins(self) -> _Logins:
        return _Logins(self.user.copy(), self.password.copy())

    def tls(self) -> PgTlsMode:
        if self.require:
            return PgTlsMode.require()
        return PgTlsMode.verify_full()

    def target(self, table: String) -> PostgresWriteTarget:
        return PostgresWriteTarget(
            self.host,
            self.port,
            self.database,
            self.tls(),
            self.schema,
            table,
            String(_CREDENTIAL),
        )

    def qualified(self, table: String) -> String:
        return '"' + self.schema + '"."' + table + '"'


# -----------------------------------------------------------------------------
# The server, by hand: statements outside the writer, and the read back
# -----------------------------------------------------------------------------


def _exec(cfg: _Config, sql: String) raises:
    """Run one statement on a connection of its own."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var site = PgSite.of(cfg.host, cfg.port, cfg.database, cfg.tls())
    var stream = pg_reactor_connect[_RT](reactor, cfg.host, cfg.port, site)
    var conn = PgConnection(stream^, site.copy())
    try:
        conn.startup_and_auth[_RT](reactor, cfg.user, cfg.password, cfg.database)
        _ = conn.execute[_RT](reactor, sql)
    except e:
        conn.close()
        raise e^
    conn.close()


def _read(cfg: _Config, sql: String) raises -> List[List[String]]:
    """The rows of `sql`, every column read as text, through the Postgres
    query scan kind."""
    var params = ScanParams()
    params.put_str("host", cfg.host.copy())
    params.put_i64("port", Int64(cfg.port))
    params.put_str("database", cfg.database.copy())
    params.put_str("tls", "require" if cfg.require else "verify-full")
    params.put_str("query", sql.copy())
    var resolver = PostgresScanResolver[_Logins, _RT](True, cfg.logins())
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var binding = resolver.learn_binding(
        params, String(_CREDENTIAL), reactor
    )
    var opened = resolver.open_scan(ScanRequest(binding^), reactor)
    var rows = List[List[String]]()
    for b in range(opened.num_batches()):
        ref batch = opened.batches[][b]
        var base = len(rows)
        for _ in range(batch.num_rows()):
            rows.append(List[String]())
        for c in range(batch.num_columns()):
            var col = batch.column_as_string(c)
            for r in range(batch.num_rows()):
                rows[base + r].append(col.get(r))
    return rows^


def _write(
    cfg: _Config, table: String, mode: Int, batch: RecordBatch
) raises -> Int:
    """Write `batch` to `table` in `mode`: the rows the commit reports."""
    var writer = PostgresTableWriter[_Logins, _RT].begin(
        cfg.logins(),
        cfg.target(table),
        mode,
        batch.schema.copy(),
        _reactor(),
    )
    writer.append(batch)
    return writer.commit()


def _drop_all(cfg: _Config) raises:
    var tables: List[String] = [
        String(_T_CREATE),
        String(_T_NEW),
        String(_T_MISMATCH),
        String(_T_NOT_NULL),
    ]
    for i in range(len(tables)):
        _exec(cfg, "DROP TABLE IF EXISTS " + cfg.qualified(tables[i]))


# -----------------------------------------------------------------------------
# The frame: a column of every type a new table gets, three rows
# -----------------------------------------------------------------------------


struct _Col(Copyable, Movable):
    """One column of the frame as the server reads it back: the expression
    that turns it to text, and the text of each of its three rows."""

    var name: String
    var expr: String
    var expected: List[String]

    def __init__(out self, name: String, expected: List[String], zoned: Bool = False):
        self.name = name.copy()
        if zoned:
            self.expr = '("' + name + "\" AT TIME ZONE 'UTC')::text"
        else:
            self.expr = '"' + name + '"::text'
        self.expected = expected.copy()


struct _Frame(Movable):
    """The columns added so far, as the batch builder and the schema, and the
    text the server must give for each."""

    var columns: RecordBatchBuilder
    var schema: SchemaBuilder
    var specs: List[_Col]

    def __init__(out self):
        self.columns = RecordBatchBuilder()
        self.schema = SchemaBuilder()
        self.specs = List[_Col]()

    def ints[
        dtype: DType
    ](
        mut self,
        name: String,
        at: ArrowType,
        values: List[Int],
        valid: List[Bool],
        expected: List[String],
        timestamp: Bool = False,
        zone: String = "",
    ) raises:
        var b = ColumnBuilder[dtype].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(Scalar[dtype](values[r]))
            else:
                b.append_null()
        var col = b^.materialize()
        col.arrow_type = at
        self.columns.add_column(col^)
        if timestamp:
            self.schema.add_field(Field.timestamp(name, at, zone, True))
        else:
            self.schema.add_field(Field(name, at, True))
        self.specs.append(_Col(name, expected, zone != ""))

    def u64(
        mut self,
        name: String,
        values: List[UInt64],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var b = ColumnBuilder[DType.uint64].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(values[r])
            else:
                b.append_null()
        var col = b^.materialize()
        col.arrow_type = ArrowType.UINT64
        self.columns.add_column(col^)
        self.schema.add_field(Field(name, ArrowType.UINT64, True))
        self.specs.append(_Col(name, expected))

    def floats[
        dtype: DType
    ](
        mut self,
        name: String,
        values: List[Float64],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var b = ColumnBuilder[dtype].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(Scalar[dtype](values[r]))
            else:
                b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.from_dtype(dtype), True))
        self.specs.append(_Col(name, expected))

    def bools(
        mut self,
        name: String,
        values: List[Bool],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var b = ColumnBuilder[DType.bool].with_capacity(len(values))
        for r in range(len(values)):
            if valid[r]:
                b.append(values[r])
            else:
                b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.BOOL, True))
        self.specs.append(_Col(name, expected))

    def strings(
        mut self,
        name: String,
        values: List[String],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var b = ArrowStringBuilder()
        for r in range(len(values)):
            if valid[r]:
                b.push_bytes(Span(values[r].as_bytes()))
            else:
                b.push_null()
        self.columns.add_column(b^.build())
        self.schema.add_field(Field(name, ArrowType.STRING, True))
        self.specs.append(_Col(name, expected))

    def large_strings(
        mut self,
        name: String,
        values: List[String],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var arr = LargeStringArray.from_strings_with_validity(values, valid)
        self.columns.add_column(Column.from_large_string(arr^))
        self.schema.add_field(Field(name, ArrowType.LARGE_STRING, True))
        self.specs.append(_Col(name, expected))

    def dictionary(
        mut self, name: String, value: String, expected: List[String]
    ) raises:
        """Rows: `value`, NULL, "zero"."""
        var indices = PrimitiveArray[DType.int32].allocate_nullable(3)
        indices.set(0, Int32(1))
        indices._set_null(1)
        indices.set(2, Int32(0))
        var dict = StringArray.from_strings([String("zero"), value.copy()])
        var arr = StringDictionaryArray.from_parts(indices^, dict^)
        self.columns.add_column(Column.from_dictionary(arr^))
        self.schema.add_field(Field(name, ArrowType.DICTIONARY, True))
        self.specs.append(_Col(name, expected))

    def blobs(
        mut self,
        name: String,
        values: List[List[UInt8]],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var b = ArrowStringBuilder()
        for r in range(len(values)):
            if valid[r]:
                b.push_bytes(Span(values[r]))
            else:
                b.push_null()
        self.columns.add_column(b^.build_binary())
        self.schema.add_field(Field(name, ArrowType.BINARY, True))
        self.specs.append(_Col(name, expected))

    def large_blobs(
        mut self,
        name: String,
        values: List[List[UInt8]],
        expected: List[String],
    ) raises:
        """Rows: the values, with row 2 NULL."""
        var arr = LargeBinaryArray.from_bytes_list(values)
        var bm = Bitmap.create(len(values))
        for r in range(len(values)):
            bm.set(r)
        bm.clear(1)
        arr.validity = Optional[Bitmap[HeapRegion]](bm^)
        arr.null_count = 1
        self.columns.add_column(Column.from_large_binary(arr^))
        self.schema.add_field(Field(name, ArrowType.LARGE_BINARY, True))
        self.specs.append(_Col(name, expected))

    def decimal(
        mut self,
        name: String,
        precision: Int,
        scale: Int,
        values: List[Int128],
        valid: List[Bool],
        expected: List[String],
    ) raises:
        var arr = Decimal128Array.allocate_nullable(
            len(values), precision, scale
        )
        for r in range(len(values)):
            if valid[r]:
                arr.set_i128(r, values[r])
            else:
                arr.set_null(r)
        self.columns.add_column(Column.from_decimal128(arr^))
        self.schema.add_field(Field.decimal128(name, precision, scale, True))
        self.specs.append(_Col(name, expected))


def _t(a: String, b: String, c: String) -> List[String]:
    """The expected text of the three rows."""
    return [a.copy(), b.copy(), c.copy()]


def _build(base: Int) raises -> _Frame:
    """The frame of every type. Its `id` column holds `base + 1` to
    `base + 3`, so two writes of it to one table have distinct ids."""
    var f = _Frame()
    var all3: List[Bool] = [True, True, True]
    var v: List[Bool] = [True, False, True]
    f.ints[DType.int64](
        "id",
        ArrowType.INT64,
        [base + 1, base + 2, base + 3],
        all3,
        _t(String(base + 1), String(base + 2), String(base + 3)),
    )
    f.bools("c_bool", [True, False, False], v, _t("true", _NULL, "false"))
    f.ints[DType.int8]("c_i8", ArrowType.INT8, [1, 0, -128], v, _t("1", _NULL, "-128"))
    f.ints[DType.int16](
        "c_i16", ArrowType.INT16, [2, 0, -32768], v, _t("2", _NULL, "-32768")
    )
    f.ints[DType.int32](
        "c_i32",
        ArrowType.INT32,
        [3, 0, -2147483648],
        v,
        _t("3", _NULL, "-2147483648"),
    )
    f.ints[DType.int64](
        "c_i64",
        ArrowType.INT64,
        [4, 0, -9223372036854775807 - 1],
        v,
        _t("4", _NULL, "-9223372036854775808"),
    )
    f.ints[DType.uint8]("c_u8", ArrowType.UINT8, [5, 0, 255], v, _t("5", _NULL, "255"))
    f.ints[DType.uint16](
        "c_u16", ArrowType.UINT16, [6, 0, 65535], v, _t("6", _NULL, "65535")
    )
    f.ints[DType.uint32](
        "c_u32",
        ArrowType.UINT32,
        [7, 0, 4294967295],
        v,
        _t("7", _NULL, "4294967295"),
    )
    f.u64(
        "c_u64",
        [UInt64(8), UInt64(0), UInt64(18446744073709551615)],
        v,
        _t("8", _NULL, "18446744073709551615"),
    )
    f.floats[DType.float32]("c_f32", [0.5, 0.0, 1.25], v, _t("0.5", _NULL, "1.25"))
    f.floats[DType.float64]("c_f64", [2.5, 0.0, -0.5], v, _t("2.5", _NULL, "-0.5"))
    f.decimal(
        "c_dec",
        9,
        2,
        [Int128(-150), Int128(0), Int128(999999999)],
        v,
        _t("-1.50", _NULL, "9999999.99"),
    )
    f.strings(
        "c_str",
        ["x", "", 'a\n"b\' é'],
        v,
        _t("x", _NULL, 'a\n"b\' é'),
    )
    f.large_strings("c_large", ["L", "", ""], v, _t("L", _NULL, ""))
    f.dictionary("c_dict", "d", _t("d", _NULL, "zero"))
    var ab: List[UInt8] = [97, 98]
    var none = List[UInt8]()
    var edges: List[UInt8] = [0, 255]
    f.blobs(
        "c_blob",
        [ab.copy(), none.copy(), edges.copy()],
        v,
        _t("\\x6162", _NULL, "\\x00ff"),
    )
    f.large_blobs(
        "c_lblob",
        [ab^, none^, edges^],
        _t("\\x6162", _NULL, "\\x00ff"),
    )
    f.ints[DType.int32](
        "c_date",
        ArrowType.DATE32,
        [20698, 0, -719162],
        v,
        _t("2026-09-02", _NULL, "0001-01-01"),
    )
    f.ints[DType.int32](
        "c_time_s", ArrowType.TIME32_S, [3661, 0, 0], v, _t("01:01:01", _NULL, "00:00:00")
    )
    f.ints[DType.int32](
        "c_time_ms",
        ArrowType.TIME32_MS,
        [3661500, 0, 86399999],
        v,
        _t("01:01:01.5", _NULL, "23:59:59.999"),
    )
    f.ints[DType.int64](
        "c_time_us",
        ArrowType.TIME64_US,
        [45296500000, 0, 86399999999],
        v,
        _t("12:34:56.5", _NULL, "23:59:59.999999"),
    )
    f.ints[DType.int64](
        "c_ts_s",
        ArrowType.TIMESTAMP_S,
        [1788310923, 0, -1],
        v,
        _t("2026-09-02 01:02:03", _NULL, "1969-12-31 23:59:59"),
        timestamp=True,
    )
    f.ints[DType.int64](
        "c_ts_ms",
        ArrowType.TIMESTAMP_MS,
        [1788310923123, 0, -1],
        v,
        _t("2026-09-02 01:02:03.123", _NULL, "1969-12-31 23:59:59.999"),
        timestamp=True,
    )
    f.ints[DType.int64](
        "c_ts_us",
        ArrowType.TIMESTAMP_US,
        [1788310923250000, 0, -1],
        v,
        _t("2026-09-02 01:02:03.25", _NULL, "1969-12-31 23:59:59.999999"),
        timestamp=True,
    )
    f.ints[DType.int64](
        "c_tstz_us",
        ArrowType.TIMESTAMP_US,
        [1788310923500000, 0, 0],
        v,
        _t("2026-09-02 01:02:03.5", _NULL, "1970-01-01 00:00:00"),
        timestamp=True,
        zone="UTC",
    )
    return f^


def _batch(var f: _Frame) raises -> RecordBatch:
    return f.columns.build(f.schema.build())


def _select(cfg: _Config, table: String, specs: List[_Col]) -> String:
    """The query that reads every column of the frame's table as text, a NULL
    as `<null>`, in id order."""
    var sql = String("SELECT ")
    for i in range(len(specs)):
        if i > 0:
            sql += ", "
        sql += "COALESCE(" + specs[i].expr + ", '" + String(_NULL) + "')"
    return sql + " FROM " + cfg.qualified(table) + " ORDER BY 1"


def _compare(
    cfg: _Config, table: String, specs: List[_Col], ids: Int
) raises -> String:
    """Read `table` back and compare it with the frame's expected text: the
    first `ids` rows are the frame written `ids / 3` times, so the row `i` is
    the expected row `i % 3`. The reason it differs, or an empty string."""
    var rows = _read(cfg, _select(cfg, table, specs))
    if len(rows) != ids:
        return String("the table holds ") + String(len(rows)) + " rows, not " + String(ids)
    for i in range(len(rows)):
        for c in range(len(specs)):
            var want = specs[c].expected[i % 3].copy()
            if c == 0:
                want = String(i + 1)
            if rows[i][c] != want:
                return (
                    "row "
                    + String(i + 1)
                    + " column "
                    + specs[c].name
                    + " is "
                    + rows[i][c]
                    + ", not "
                    + want
                )
    return String("")


def _count(cfg: _Config, table: String) raises -> Int:
    var rows = _read(cfg, "SELECT count(*)::text FROM " + cfg.qualified(table))
    return Int(rows[0][0])


# -----------------------------------------------------------------------------
# The cases
# -----------------------------------------------------------------------------


struct _Report(Movable):
    var failed: Int

    def __init__(out self):
        self.failed = 0

    def record(mut self, name: String, why: String):
        if why == "":
            print("PASS " + name)
        else:
            self.failed += 1
            print("FAIL " + name + ": " + why)


def _case_write(
    cfg: _Config,
    table: String,
    mode: Int,
    base: Int,
    rows_after: Int,
) raises -> String:
    """Write the frame (ids from `base + 1`) in `mode`, then compare the table
    with `rows_after` rows."""
    var f = _build(base)
    var specs = f.specs.copy()
    var written = _write(cfg, table, mode, _batch(f^))
    if written != 3:
        return String("the write reported ") + String(written) + " rows, not 3"
    return _compare(cfg, table, specs, rows_after)


def _case_refused(
    cfg: _Config, table: String, mode: Int, prefix: String, rows_after: Int
) raises -> String:
    """A write of the frame that must be refused with a message that starts
    with `prefix`, leaving `rows_after` rows in the table."""
    var f = _build(0)
    var message = String("")
    try:
        _ = _write(cfg, table, mode, _batch(f^))
    except e:
        message = String(e)
    if not message.startswith(prefix):
        return String("the write ended with: ") + message
    if _count(cfg, table) != rows_after:
        return String("the table did not keep its ") + String(rows_after) + " rows"
    return String("")


def _case_mismatch(cfg: _Config) raises -> String:
    """A frame with a column the table lacks is refused, and nothing is
    written."""
    _exec(cfg, "CREATE TABLE " + cfg.qualified(String(_T_MISMATCH)) + " (id bigint)")
    var b = ColumnBuilder[DType.int64].with_capacity(1)
    b.append(Int64(1))
    var extra = ColumnBuilder[DType.int64].with_capacity(1)
    extra.append(Int64(2))
    var cols = RecordBatchBuilder()
    cols.add_column(b^.materialize())
    cols.add_column(extra^.materialize())
    var schema = SchemaBuilder()
    schema.add_field(Field("id", ArrowType.INT64, True))
    schema.add_field(Field("zz", ArrowType.INT64, True))
    var batch = cols.build(schema.build())
    var message = String("")
    try:
        _ = _write(cfg, String(_T_MISMATCH), DATABASE_WRITE_APPEND_OR_CREATE, batch)
    except e:
        message = String(e)
    if not message.startswith("DATABASE_COLUMN_MISMATCH"):
        return String("the write ended with: ") + message
    if _count(cfg, String(_T_MISMATCH)) != 0:
        return String("a row was written")
    return String("")


def _case_not_null(cfg: _Config) raises -> String:
    """A NOT NULL violation on the second row of an append rolls the write
    back: the table keeps its one row."""
    _exec(
        cfg,
        "CREATE TABLE "
        + cfg.qualified(String(_T_NOT_NULL))
        + " (id bigint NOT NULL, v text)",
    )
    _exec(
        cfg,
        "INSERT INTO "
        + cfg.qualified(String(_T_NOT_NULL))
        + " VALUES (1, 'kept')",
    )
    var ids = ColumnBuilder[DType.int64].with_capacity(2)
    ids.append(Int64(10))
    ids.append_null()
    var text = ArrowStringBuilder()
    var a = String("a")
    var b = String("b")
    text.push_bytes(Span(a.as_bytes()))
    text.push_bytes(Span(b.as_bytes()))
    var cols = RecordBatchBuilder()
    cols.add_column(ids^.materialize())
    cols.add_column(text^.build())
    var schema = SchemaBuilder()
    schema.add_field(Field("id", ArrowType.INT64, True))
    schema.add_field(Field("v", ArrowType.STRING, True))
    var batch = cols.build(schema.build())
    var message = String("")
    try:
        _ = _write(
            cfg, String(_T_NOT_NULL), DATABASE_WRITE_APPEND_OR_CREATE, batch
        )
    except e:
        message = String(e)
    if not message.startswith("DATABASE_CONSTRAINT_VIOLATED"):
        return String("the write ended with: ") + message
    var rows = _read(
        cfg, "SELECT id::text, v FROM " + cfg.qualified(String(_T_NOT_NULL))
    )
    if len(rows) != 1 or rows[0][0] != "1" or rows[0][1] != "kept":
        return String("the table is not as it was: ") + String(len(rows)) + " rows"
    return String("")


def main() raises:
    var cfg = _Config()
    var report = _Report()
    _drop_all(cfg)
    var table = String(_T_CREATE)
    var cases = List[String]()
    cases.append("create")
    cases.append("create_over_existing_refused")
    cases.append("append_to_existing")
    cases.append("append_creates_missing")
    cases.append("delete_rows")
    cases.append("replace")
    cases.append("column_mismatch_refused")
    cases.append("not_null_violation_rolls_back")
    for i in range(len(cases)):
        var why = String("")
        try:
            if i == 0:
                why = _case_write(cfg, table, DATABASE_WRITE_CREATE, 0, 3)
            elif i == 1:
                why = _case_refused(
                    cfg, table, DATABASE_WRITE_CREATE, "DATABASE_TABLE_EXISTS", 3
                )
            elif i == 2:
                why = _case_write(
                    cfg, table, DATABASE_WRITE_APPEND_OR_CREATE, 3, 6
                )
            elif i == 3:
                why = _case_write(
                    cfg, String(_T_NEW), DATABASE_WRITE_APPEND_OR_CREATE, 0, 3
                )
            elif i == 4:
                why = _case_write(
                    cfg, table, DATABASE_WRITE_DELETE_ROWS_OR_CREATE, 0, 3
                )
            elif i == 5:
                why = _case_write(cfg, table, DATABASE_WRITE_REPLACE, 0, 3)
            elif i == 6:
                why = _case_mismatch(cfg)
            else:
                why = _case_not_null(cfg)
        except e:
            why = String("raised: ") + String(e)
        report.record(cases[i], why)
    try:
        _drop_all(cfg)
    except e:
        report.record("drop_tables", String(e))
    if report.failed > 0:
        exit(1)

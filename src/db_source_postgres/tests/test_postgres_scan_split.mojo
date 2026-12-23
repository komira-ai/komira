# The splits of a Postgres read (docs/design/database_source.md, "One snapshot
# per scan" and "Parallel reads").
#
# The texts and the arithmetic first: the split count of a table from its kind
# and pages, the ctid COPY of each split, the ranges of a partition column
# (the SQLite kind's cuts), the pages statement's escaping, the snapshot id's
# form, the connection cap, and the partition params of the query kind.
#
# Then the protocol, through the real wire client against the fake server
# (loopback, port 0, TLS in `require` mode), which serves every connection at
# once and logs every statement each one sent in the order it received them.
# The tests assert each connection's statements exactly and their order across
# connections: the coordinator's BEGIN, describe and export; every split's
# BEGIN and SET TRANSACTION SNAPSHOT of the exported id before its COPY; the
# coordinator's COMMIT after the last split's COPY; and that a refused import,
# a refused split and a malformed export end the read without a COMMIT.
# A run's split connections are numbered by the order the fake accepted them,
# which the threads decide, so a test finds a split's connection by its COPY.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.schema import Schema
from db_source_postgres import (
    POSTGRES_SCAN_MAX_CONNECTIONS,
    PgLogin,
    PgLoginSource,
    PgPartition,
    PostgresScanResolver,
    postgres_binding_from_params,
    postgres_query_binding,
    postgres_query_kind_id,
    postgres_table_kind_id,
)
from db_source_postgres.postgres_split import (
    PG_PAGES_PER_SPLIT,
    pg_partition_count,
    pg_partition_cut,
    pg_split_worker_count,
    pg_table_split_count,
)
from db_source_postgres.postgres_sql import (
    PG_EXPORT_SNAPSHOT,
    pg_copy_partition_sql,
    pg_copy_query_sql,
    pg_copy_table_split_sql,
    pg_copy_table_sql,
    pg_is_snapshot_id,
    pg_partition_bounds_sql,
    pg_set_snapshot_sql,
    pg_table_pages_sql,
)
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgLog,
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


struct _Logins(PgLoginSource):
    """One sealed credential and the login it holds."""

    var credential: String

    def __init__(out self, var credential: String):
        self.credential = credential^

    def login(self, credential: String, location: String) raises -> PgLogin:
        if credential != self.credential:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return PgLogin(String(_USER), SecretValue.from_string(String(_PASSWORD)))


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
        var resolver = PostgresScanResolver[_Logins](
            self.query, _Logins(String(_CRED)), self.connections
        )
        try:
            var b = resolver.learn_binding(self.params(), String(_CRED))
            var req = ScanRequest(b^, None, None, self.limit)
            self.opened = resolver.open_scan(req)
        except e:
            self.error = String(e)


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


def _table_script(connections: Int) -> FakePgScript:
    var script = FakePgScript(
        String(_USER), String(_PASSWORD), String("crm"), connections=connections
    )
    script.add_parse(FakePgParse.with_columns(String(_SELECT), _columns()))
    return script^


def _query_script(connections: Int) -> FakePgScript:
    var script = FakePgScript(
        String(_USER), String(_PASSWORD), String("crm"), connections=connections
    )
    script.add_parse(FakePgParse.with_columns(String(_QUERY), _columns()))
    var bounds: List[FakePgColumn] = [
        FakePgColumn("min", 20),
        FakePgColumn("max", 20),
    ]
    script.add_parse(FakePgParse.with_columns(String(_BOUNDS), bounds^))
    return script^


def _names() -> List[String]:
    var names: List[String] = ["id", "v"]
    return names^


def _split_copy(first_page: Int, end_page: Int) -> String:
    return pg_copy_table_split_sql("public", "t", _names(), first_page, end_page)


def _ids(mut read: _Read) raises -> List[Int64]:
    """The ids the read returned, batch by batch, in order."""
    var opened = read.opened.take()
    var out = List[Int64]()
    for b in range(opened.num_batches()):
        ref batch = opened.batches[][b]
        var ids = batch.column_as_primitive[DType.int64](0)
        for r in range(batch.num_rows()):
            out.append(ids.get(r))
    return out^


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
# The texts and the arithmetic
# -----------------------------------------------------------------------------


def test_a_table_is_cut_every_thousand_pages_when_it_has_a_ctid_range() raises:
    assert_equal(PG_PAGES_PER_SPLIT, 1000)
    assert_equal(pg_table_split_count("r", Int64(-1)), 1)
    assert_equal(pg_table_split_count("r", Int64(0)), 1)
    assert_equal(pg_table_split_count("r", Int64(1000)), 1)
    assert_equal(pg_table_split_count("r", Int64(1001)), 2)
    assert_equal(pg_table_split_count("r", Int64(2500)), 3)
    assert_equal(pg_table_split_count("m", Int64(3000)), 3)
    # A view, a partitioned parent and a foreign table have no ctid range.
    assert_equal(pg_table_split_count("v", Int64(5000)), 1)
    assert_equal(pg_table_split_count("p", Int64(5000)), 1)
    assert_equal(pg_table_split_count("f", Int64(5000)), 1)


def test_the_ctid_splits_are_open_at_both_ends() raises:
    assert_equal(
        _split_copy(0, 1000),
        'COPY (SELECT "id", "v" FROM "public"."t" WHERE ctid < \'(1000,0)\')'
        " TO STDOUT (FORMAT binary)",
    )
    assert_equal(
        _split_copy(1000, 2000),
        'COPY (SELECT "id", "v" FROM "public"."t" WHERE ctid >= \'(1000,0)\''
        " AND ctid < '(2000,0)') TO STDOUT (FORMAT binary)",
    )
    assert_equal(
        _split_copy(2000, -1),
        'COPY (SELECT "id", "v" FROM "public"."t" WHERE ctid >= \'(2000,0)\')'
        " TO STDOUT (FORMAT binary)",
    )
    assert_equal(
        _split_copy(0, -1), pg_copy_table_sql("public", "t", _names(), -1)
    )


def test_the_pages_statement_escapes_the_relation_name() raises:
    assert_equal(pg_table_pages_sql("public", "t"), _PAGES)
    assert_equal(
        pg_table_pages_sql("s", "o'b\\x\"y"),
        "SELECT relkind, relpages FROM pg_catalog.pg_class WHERE oid ="
        " E'\"s\".\"o''b\\\\x\"\"y\"'::pg_catalog.regclass",
    )


def test_the_partition_ranges_are_the_sqlite_kinds_cuts() raises:
    assert_equal(pg_partition_count(Int64(1), Int64(9), 3), 3)
    assert_equal(pg_partition_count(Int64(5), Int64(6), 4), 2)
    assert_equal(pg_partition_cut(Int64(1), Int64(9), 3, 1), Int64(4))
    assert_equal(pg_partition_cut(Int64(1), Int64(9), 3, 2), Int64(7))
    # The whole int64 range is cut without overflow.
    assert_equal(pg_partition_count(Int64.MIN, Int64.MAX, 2), 2)
    assert_equal(pg_partition_cut(Int64.MIN, Int64.MAX, 2, 1), Int64(0))
    var q = String("SELECT id, v FROM t;")
    assert_equal(
        pg_copy_partition_sql(q, "id", Int64(1), Int64(9), 3, 0),
        'COPY (SELECT * FROM (SELECT id, v FROM t\n) AS p WHERE "id" < 4 OR'
        ' "id" IS NULL) TO STDOUT (FORMAT binary)',
    )
    assert_equal(
        pg_copy_partition_sql(q, "id", Int64(1), Int64(9), 3, 1),
        'COPY (SELECT * FROM (SELECT id, v FROM t\n) AS p WHERE "id" >= 4 AND'
        ' "id" < 7) TO STDOUT (FORMAT binary)',
    )
    assert_equal(
        pg_copy_partition_sql(q, "id", Int64(1), Int64(9), 3, 2),
        'COPY (SELECT * FROM (SELECT id, v FROM t\n) AS p WHERE "id" >= 7)'
        " TO STDOUT (FORMAT binary)",
    )
    assert_equal(
        pg_copy_partition_sql(q, "id", Int64(1), Int64(1), 1, 0),
        pg_copy_query_sql(q),
    )
    assert_equal(pg_partition_bounds_sql(q, "id"), _BOUNDS)


def test_a_snapshot_id_is_written_only_in_the_servers_form() raises:
    assert_true(pg_is_snapshot_id(_SNAPSHOT))
    assert_true(pg_is_snapshot_id("abcdef-09"))
    assert_false(pg_is_snapshot_id(""))
    assert_false(pg_is_snapshot_id("1'; SELECT 1; --"))
    assert_false(pg_is_snapshot_id("00000003 0000001B"))
    var longest = String("")
    for _ in range(64):
        longest += "0"
    assert_true(pg_is_snapshot_id(longest))
    assert_false(pg_is_snapshot_id(longest + "0"))
    assert_equal(
        pg_set_snapshot_sql(_SNAPSHOT),
        "SET TRANSACTION SNAPSHOT '00000003-0000001B-1'",
    )


def test_a_scan_opens_at_most_eight_split_connections_and_at_least_one() raises:
    assert_equal(POSTGRES_SCAN_MAX_CONNECTIONS, 8)
    assert_equal(pg_split_worker_count(20, 8), 8)
    assert_equal(pg_split_worker_count(20, 100), 8)
    assert_equal(pg_split_worker_count(3, 8), 3)
    assert_equal(pg_split_worker_count(20, 2), 2)
    assert_equal(pg_split_worker_count(5, 0), 1)


# -----------------------------------------------------------------------------
# The partition params of the query kind
# -----------------------------------------------------------------------------


def _query_params() -> ScanParams:
    var p = ScanParams()
    p.put_str("host", "db.example.com")
    p.put_i64("port", 5432)
    p.put_str("database", "crm")
    p.put_str("tls", "verify-full")
    p.put_str("query", "SELECT id FROM t")
    return p^


def _refusal(kind_id: UInt32, params: ScanParams) -> String:
    try:
        _ = postgres_binding_from_params(kind_id, params, Schema())
    except e:
        return String(e)
    return String("")


def test_the_query_kind_carries_its_partition_params_canonically() raises:
    var p = _query_params()
    p.put_i64("partition_hi", 99)
    p.put_i64("partition_num", 4)
    p.put_i64("partition_lo", 0)
    p.put_str("partition_column", "id")
    var b = postgres_binding_from_params(postgres_query_kind_id(), p, Schema())
    var built = postgres_query_binding(
        "db.example.com",
        5432,
        "crm",
        "verify-full",
        "SELECT id FROM t",
        "",
        Schema(),
        Optional(PgPartition("id", 4, lo=Int64(0), hi=Int64(99))),
    )
    assert_equal(b.fingerprint, built.fingerprint)
    assert_equal(b.params.get_str("partition_column"), "id")
    assert_equal(b.params.get_i64("partition_num"), Int64(4))
    assert_equal(b.params.get_i64("partition_lo"), Int64(0))
    assert_equal(b.params.get_i64("partition_hi"), Int64(99))
    var plain = postgres_binding_from_params(
        postgres_query_kind_id(), _query_params(), Schema()
    )
    assert_true(plain.fingerprint != b.fingerprint)
    assert_false(plain.params.has("partition_num"))


def test_each_bad_partition_param_is_refused_by_name() raises:
    var head = String("DATABASE_LOCATION_REFUSED: decode komira.postgres.query: ")
    var p = _query_params()
    p.put_i64("partition_num", 4)
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_num' needs the param 'partition_column'",
    )
    p = _query_params()
    p.put_str("partition_column", "id")
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_column' needs the param 'partition_num'",
    )
    p.put_i64("partition_num", 0)
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_num' must be at least 1, not 0",
    )
    p.put_i64("partition_num", 2)
    p.put_i64("partition_lo", 0)
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_lo' needs the param 'partition_hi'",
    )
    p.put_i64("partition_hi", -1)
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head
        + "the param 'partition_lo' (0) is above the param 'partition_hi' (-1)",
    )
    p = _query_params()
    p.put_str("partition_column", "")
    p.put_i64("partition_num", 2)
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_column' is empty",
    )
    p = _query_params()
    p.put_str("partition_column", "id")
    p.put_str("partition_num", "2")
    assert_equal(
        _refusal(postgres_query_kind_id(), p),
        head + "the param 'partition_num' must be an int64, not a string",
    )
    var t = ScanParams()
    t.put_str("host", "db.example.com")
    t.put_i64("port", 5432)
    t.put_str("database", "crm")
    t.put_str("tls", "verify-full")
    t.put_str("schema", "public")
    t.put_str("table", "t")
    t.put_str("partition_column", "id")
    assert_equal(
        _refusal(postgres_table_kind_id(), t),
        "DATABASE_LOCATION_REFUSED: decode komira.postgres.table: the param"
        " 'partition_column' is not defined by this kind",
    )


# -----------------------------------------------------------------------------
# A table in ctid splits
# -----------------------------------------------------------------------------


def test_a_table_of_three_splits_is_read_under_one_exported_snapshot() raises:
    # The probe, the coordinator and one connection per split.
    var script = _table_script(5)
    script.add_query(_pages("r", "2500"))
    script.add_query(_export())
    script.add_query(_import())
    var copies: List[String] = [
        _split_copy(0, 1000),
        _split_copy(1000, 2000),
        _split_copy(2000, -1),
    ]
    for i in range(3):
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i * 10, 2))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 5)

    # The probe describes; the coordinator describes, asks for the pages,
    # exports, and COMMITs last.
    _expect(log.statements(0), [String(_SELECT)])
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
    var export_at = log.position(1, String(PG_EXPORT_SNAPSHOT))
    var commit_at = log.position(1, String(_COMMIT))
    var seen = List[Int]()
    for i in range(3):
        var c = log.connection_of(copies[i])
        assert_true(c >= 2)
        for j in range(len(seen)):
            assert_true(seen[j] != c)
        seen.append(c)
        _expect(log.statements(c), _split_statements(copies[i]))
        assert_equal(log.user(c), _USER)
        assert_true(log.tls(c))
        # The import comes after the export and before the COPY; the
        # coordinator's COMMIT after the COPY.
        var import_at = log.position(c, pg_set_snapshot_sql(String(_SNAPSHOT)))
        assert_true(export_at < import_at)
        assert_true(import_at < log.position(c, copies[i]))
        assert_true(log.position(c, copies[i]) < commit_at)
        assert_true(log.position(c, String(_COMMIT)) < commit_at)

    # The rows, in split order.
    var ids = _ids(read)
    var want: List[Int64] = [0, 1, 10, 11, 20, 21]
    assert_equal(len(ids), len(want))
    for i in range(len(want)):
        assert_equal(ids[i], want[i])


def test_more_splits_than_connections_are_read_in_turn_on_each() raises:
    var script = _table_script(4)
    script.add_query(_pages("r", "4500"))
    script.add_query(_export())
    script.add_query(_import())
    var copies = List[String]()
    for i in range(5):
        var end = (i + 1) * 1000
        if i == 4:
            end = -1
        copies.append(_split_copy(i * 1000, end))
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i * 10, 1))
    var read = _Read(connections=2)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 4)
    # Connection w reads splits w, w + 2, ...: one transaction each.
    var first = log.connection_of(copies[0])
    var second = log.connection_of(copies[1])
    assert_true(first >= 2 and second >= 2 and first != second)
    var want_first = _split_statements(copies[0])
    want_first.extend(_split_statements(copies[2]))
    want_first.extend(_split_statements(copies[4]))
    _expect(log.statements(first), want_first^)
    var want_second = _split_statements(copies[1])
    want_second.extend(_split_statements(copies[3]))
    _expect(log.statements(second), want_second^)
    var commit_at = log.position(1, String(_COMMIT))
    for i in range(5):
        assert_true(log.position(log.connection_of(copies[i]), copies[i]) < commit_at)
    var ids = _ids(read)
    var want: List[Int64] = [0, 10, 20, 30, 40]
    assert_equal(len(ids), len(want))
    for i in range(len(want)):
        assert_equal(ids[i], want[i])


def test_a_resolver_opens_no_more_than_eight_split_connections() raises:
    # Ten splits: the probe, the coordinator and eight connections.
    var script = _table_script(10)
    script.add_query(_pages("r", "9500"))
    script.add_query(_export())
    script.add_query(_import())
    var copies = List[String]()
    for i in range(10):
        var end = (i + 1) * 1000
        if i == 9:
            end = -1
        copies.append(_split_copy(i * 1000, end))
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i, 1))
    var read = _Read(connections=100)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 10)
    # Splits 8 and 9 are read on the connections of splits 0 and 1.
    assert_equal(log.connection_of(copies[8]), log.connection_of(copies[0]))
    assert_equal(log.connection_of(copies[9]), log.connection_of(copies[1]))
    assert_equal(len(_ids(read)), 10)


def test_a_resolver_of_no_connections_reads_every_split_on_one() raises:
    var script = _table_script(3)
    script.add_query(_pages("r", "2001"))
    script.add_query(_export())
    script.add_query(_import())
    var copies: List[String] = [
        _split_copy(0, 1000),
        _split_copy(1000, 2000),
        _split_copy(2000, -1),
    ]
    for i in range(3):
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i, 1))
    var read = _Read(connections=0)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 3)
    var want = _split_statements(copies[0])
    want.extend(_split_statements(copies[1]))
    want.extend(_split_statements(copies[2]))
    _expect(log.statements(2), want^)


def test_a_table_of_one_split_is_read_on_the_coordinator_with_no_export() raises:
    var script = _table_script(2)
    script.add_query(_pages("r", "1000"))
    var copy = pg_copy_table_sql("public", "t", _names(), -1)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 3))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 2)
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_SELECT), String(_PAGES), copy.copy(), String(_COMMIT)],
    )
    assert_equal(len(_ids(read)), 3)


def test_a_view_of_many_pages_is_one_split() raises:
    var script = _table_script(2)
    script.add_query(_pages("v", "9000"))
    var copy = pg_copy_table_sql("public", "t", _names(), -1)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 1))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_SELECT), String(_PAGES), copy.copy(), String(_COMMIT)],
    )


def test_pages_the_server_does_not_give_as_a_number_are_one_split() raises:
    var script = _table_script(2)
    script.add_query(_pages("r", "9999999999999999999"))
    var copy = pg_copy_table_sql("public", "t", _names(), -1)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 1))
    var read = _Read()
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(len(log.statements(1)), 5)


def test_a_table_read_with_a_row_limit_is_one_split_and_asks_for_no_pages() raises:
    var script = _table_script(2)
    var copy = pg_copy_table_sql("public", "t", _names(), 5)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 5))
    var read = _Read()
    read.limit = Int64(5)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_SELECT), copy.copy(), String(_COMMIT)],
    )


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


# -----------------------------------------------------------------------------
# A query split on an integer column (partition_on)
# -----------------------------------------------------------------------------


def _bounds(lo: Optional[String], hi: Optional[String]) -> FakePgQuery:
    var names: List[String] = ["min", "max"]
    var q = FakePgQuery(String(_BOUNDS), names^)
    var values = List[Optional[String]]()
    values.append(lo.copy())
    values.append(hi.copy())
    q.add_row(values^)
    return q^


def test_a_query_split_on_a_column_reads_its_ranges_under_one_snapshot() raises:
    var script = _query_script(5)
    script.add_query(_bounds(Optional(String("1")), Optional(String("9"))))
    script.add_query(_export())
    script.add_query(_import())
    var copies = List[String]()
    for i in range(3):
        copies.append(
            pg_copy_partition_sql(String(_QUERY), "id", Int64(1), Int64(9), 3, i)
        )
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), 1 + i * 3, 3))
    var read = _Read(query=True, partition_column="id", partition_num=3)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    # The probe describes the query and the bounds statement.
    _expect(log.statements(0), [String(_QUERY), String(_BOUNDS)])
    _expect(
        log.statements(1),
        [
            String(_BEGIN),
            String(_QUERY),
            String(_BOUNDS),
            String(PG_EXPORT_SNAPSHOT),
            String(_COMMIT),
        ],
    )
    var commit_at = log.position(1, String(_COMMIT))
    for i in range(3):
        var c = log.connection_of(copies[i])
        assert_true(c >= 2)
        _expect(log.statements(c), _split_statements(copies[i]))
        assert_true(log.position(c, copies[i]) < commit_at)
    var ids = _ids(read)
    assert_equal(len(ids), 9)
    for i in range(9):
        assert_equal(ids[i], Int64(i + 1))


def test_a_partition_range_places_the_cuts_and_reads_no_bounds() raises:
    var script = _query_script(4)
    script.add_query(_export())
    script.add_query(_import())
    var copies = List[String]()
    for i in range(2):
        copies.append(
            pg_copy_partition_sql(String(_QUERY), "id", Int64(0), Int64(99), 2, i)
        )
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i * 50, 1))
    var read = _Read(query=True, partition_column="id", partition_num=2)
    read.lo = Int64(0)
    read.hi = Int64(99)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_true(copies[1].find('"id" >= 50') >= 0)
    _expect(
        log.statements(1),
        [
            String(_BEGIN),
            String(_QUERY),
            String(PG_EXPORT_SNAPSHOT),
            String(_COMMIT),
        ],
    )
    for i in range(2):
        _expect(
            log.statements(log.connection_of(copies[i])),
            _split_statements(copies[i]),
        )


def test_a_partition_whose_bounds_are_null_is_one_range_on_the_coordinator() raises:
    var script = _query_script(2)
    script.add_query(_bounds(None, None))
    var copy = pg_copy_query_sql(String(_QUERY))
    script.add_copy(FakePgCopy(copy.copy(), 2))
    var read = _Read(query=True, partition_column="id", partition_num=4)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    assert_equal(log.connections(), 2)
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_QUERY), String(_BOUNDS), copy.copy(), String(_COMMIT)],
    )
    assert_equal(len(_ids(read)), 0)


def test_a_partition_of_one_value_is_one_range_on_the_coordinator() raises:
    var script = _query_script(2)
    script.add_query(_bounds(Optional(String("7")), Optional(String("7"))))
    var copy = pg_copy_query_sql(String(_QUERY))
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 7, 1))
    var read = _Read(query=True, partition_column="id", partition_num=4)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_QUERY), String(_BOUNDS), copy.copy(), String(_COMMIT)],
    )


def test_a_query_read_with_a_row_limit_is_one_range() raises:
    var script = _query_script(2)
    var copy = pg_copy_query_sql(String(_QUERY))
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 0, 2))
    var read = _Read(query=True, partition_column="id", partition_num=4)
    read.limit = Int64(1)
    var log = run_fake_postgres(script^, read)
    assert_equal(read.error, "")
    _expect(
        log.statements(1),
        [String(_BEGIN), String(_QUERY), copy.copy(), String(_COMMIT)],
    )


def test_a_partition_column_the_result_does_not_have_is_refused_at_the_probe() raises:
    var script = _query_script(1)
    var read = _Read(query=True, partition_column="nope", partition_num=2)
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_PARTITION_UNSUPPORTED: describe "
        + read.location()
        + " column=nope tls=require: partition_on names no column of the"
        " query's result",
    )
    _expect(log.statements(0), [String(_QUERY)])


def test_a_partition_column_that_is_not_an_integer_is_refused_at_the_probe() raises:
    var script = _query_script(1)
    var read = _Read(query=True, partition_column="v", partition_num=2)
    _ = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_PARTITION_UNSUPPORTED: describe "
        + read.location()
        + " column=v tls=require: partition_on needs an integer column"
        " (smallint, integer or bigint), and the column's type oid is 25",
    )


def test_a_query_that_cannot_be_a_subquery_is_refused_at_the_probe() raises:
    var script = FakePgScript(String(_USER), String(_PASSWORD), String("crm"))
    script.add_parse(FakePgParse.with_columns(String(_QUERY), _columns()))
    script.add_parse(FakePgParse.error(String(_BOUNDS), String("42601")))
    var read = _Read(query=True, partition_column="id", partition_num=2)
    var log = run_fake_postgres(script^, read)
    assert_equal(
        read.error,
        "DATABASE_PARTITION_UNSUPPORTED: describe "
        + read.location()
        + " column=id sqlstate=42601 tls=require: partition_on reads the query"
        " as SELECT * FROM (<query>) AS p, and Postgres cannot prepare it so:"
        " write the query as one SELECT",
    )
    _expect(log.statements(0), [String(_QUERY), String(_BOUNDS)])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

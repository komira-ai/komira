# The Postgres kinds and the table sink called from a task on
# `WorkStealingRuntime` (docs/design/work_stealing_runtime.md, "A library never
# picks or starts a runtime", and step 15 of "Order of work"). A worker of that
# runtime marks its thread as one that drives a runtime, so a library that
# starts a runtime of its own inside the call fails there with
# `NestedRuntimeError`; the kinds and the sink start none, and read and write
# on a reactor the task makes for its own thread. Each test runs the real wire
# client against the fake server (loopback, port 0, TLS in `require` mode): the
# fake's client thread starts a runtime of two workers, spawns one task and
# joins it. The task checks that its thread is marked, then reads or writes.
#
# What each test proves:
#   * test_a_table_read_from_a_worker_task_ends_without_nested_runtime_error:
#     the probe and an open of a table of one split, called from a task, end
#     with the table's rows, and the open's connection sent BEGIN, the
#     describe, the pages statement, the COPY and COMMIT.
#   * test_a_table_of_three_splits_read_from_a_worker_task_ends_in_split_order:
#     an open that reads three splits on two connections, called from a task,
#     ends with the rows of every split in split order, under the snapshot
#     the coordinator exported, with the coordinator's COMMIT after the last
#     split's COPY.
#   * test_a_table_write_from_a_worker_task_ends_with_its_rows_committed: a
#     `PostgresTableSink` driven through `init_sink`, two batches and `finish`
#     from a task ends with four rows sent in one transaction that COMMITs.

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from db_postgres.wire.pg_config import PgTlsMode
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresScanResolver,
    PostgresTableSink,
    PostgresWriteTarget,
)
from db_source_postgres.postgres_sql import (
    PG_EXPORT_SNAPSHOT,
    pg_copy_table_split_sql,
    pg_set_snapshot_sql,
    pg_table_pages_sql,
)
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgCopyIn,
    FakePgParse,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from morsel.scan_morsel_resolver import ScanRequest
from plan_wire import DATABASE_WRITE_CREATE
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _BEGIN_READ = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
comptime _BEGIN = "BEGIN"
comptime _COMMIT = "COMMIT"
comptime _SNAPSHOT = "00000003-0000001B-1"
comptime _SELECT = 'SELECT * FROM "public"."t"'
comptime _CREATE = 'CREATE TABLE "public"."t" ("id" bigint, "v" text)'
comptime _COPY_IN = 'COPY "public"."t" ("id", "v") FROM STDIN (FORMAT binary)'

# What the task does.
comptime _READ_ONE_SPLIT: Int = 0
comptime _READ_THREE_SPLITS: Int = 1
comptime _WRITE: Int = 2


struct _Logins(DbLoginSource):
    """One sealed credential and the login it holds."""

    def __init__(out self):
        pass

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != String(_CRED):
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(String(_USER), SecretValue.from_string(String(_PASSWORD)))


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _params(port: UInt16) -> ScanParams:
    var p = ScanParams()
    p.put_str("host", "127.0.0.1")
    p.put_i64("port", Int64(port))
    p.put_str("database", "crm")
    p.put_str("tls", "require")
    p.put_str("schema", "public")
    p.put_str("table", "t")
    return p^


def _read(port: UInt16) raises -> List[Int64]:
    """Probe and open `public.t` with a resolver of two split connections;
    the ids it read, in order."""
    var resolver = PostgresScanResolver[_Logins, BlockingRuntime[NoopSink]](
        False, _Logins(), 2
    )
    var reactor = _reactor()
    var b = resolver.learn_binding(_params(port), String(_CRED), reactor)
    var opened = resolver.open_scan(
        ScanRequest(b^, None, None, Int64(-1)), reactor
    )
    var ids = List[Int64]()
    for i in range(opened.num_batches()):
        ref batch = opened.batches[][i]
        var column = batch.column_as_primitive[DType.int64](0)
        for r in range(batch.num_rows()):
            ids.append(column.get(r))
    return ids^


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("id"), ArrowType.INT64, True))
    sb.add_field(Field(String("v"), ArrowType.STRING, True))
    return sb.build()


def _batch(first: Int, count: Int) raises -> RecordBatch:
    """`count` rows: `id` from `first`, and `v` `v<id>`."""
    var ib = ColumnBuilder[DType.int64].with_capacity(count)
    var sb = ArrowStringBuilder()
    for r in range(count):
        ib.append(Int64(first + r))
        var v = String("v") + String(first + r)
        sb.push_bytes(Span(v.as_bytes()))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    rbb.add_column(sb^.build())
    return rbb.build(_schema())


def _write(port: UInt16) raises -> List[Int64]:
    """Create `public.t` with four rows through a sink; the rows it counts
    after `finish`."""
    var target = PostgresWriteTarget(
        String("127.0.0.1"),
        port,
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    var sink = PostgresTableSink[_Logins, BlockingRuntime[NoopSink]](
        _Logins(), target, DATABASE_WRITE_CREATE, _reactor()
    )
    sink.init_sink(_schema())
    sink.accept_batch(_batch(1, 2))
    sink.accept_batch(_batch(3, 2))
    sink.finish()
    var rows: List[Int64] = [Int64(sink.rows())]
    return rows^


struct _Task(StealableTask):
    """One step: check the thread is a worker's, then do `kind`."""

    comptime Output = List[Int64]

    var kind: Int
    var port: UInt16

    def __init__(out self, kind: Int, port: UInt16):
        self.kind = kind
        self.port = port

    def step(mut self, mut io: StepIo) -> TaskStep[List[Int64]]:
        if not thread_drives_runtime():
            return TaskStep[List[Int64]].error(
                String("the task ran on a thread that drives no runtime")
            )
        try:
            if self.kind == _WRITE:
                return TaskStep[List[Int64]].done(_write(self.port))
            return TaskStep[List[Int64]].done(_read(self.port))
        except e:
            return TaskStep[List[Int64]].error(String(e))


struct _OnWorker(FakePgClient):
    """The fake's client: a runtime of two workers runs one `_Task`; keeps how
    it ended."""

    var kind: Int
    var outcome: UInt8
    var message: String
    var values: List[Int64]

    def __init__(out self, kind: Int):
        self.kind = kind
        self.outcome = UInt8(255)
        self.message = String("")
        self.values = List[Int64]()

    def run(mut self, port: UInt16) raises:
        var rt = WorkStealingRuntime[_Task](
            WorkStealingConfig(
                blocking_queue=1,
                blocking_threads=1,
                max_registrations=4,
                max_tasks=4,
                worker_threads=Optional[Int](2),
            )
        )
        var ended = rt.spawn(_Task(self.kind, port))^.join()
        self.outcome = ended.kind()
        self.message = ended.message()
        if self.outcome == OUTCOME_DONE:
            self.values = ended.take_value()
        _ = rt^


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


def _pages(relpages: String) -> FakePgQuery:
    var q = FakePgQuery(pg_table_pages_sql("public", "t"), ["relkind", "relpages"])
    q.add_row([Optional(String("r")), Optional(relpages.copy())])
    return q^


def _names() -> List[String]:
    var names: List[String] = ["id", "v"]
    return names^


def _script(connections: Int) -> FakePgScript:
    var script = FakePgScript(
        String(_USER), String(_PASSWORD), String("crm"), connections=connections
    )
    script.add_parse(FakePgParse.with_columns(String(_SELECT), _columns()))
    return script^


def _expect(sent: List[String], var want: List[String]) raises:
    assert_equal(len(sent), len(want))
    for i in range(len(want)):
        assert_equal(sent[i], want[i])


def _expect_ids(got: List[Int64], var want: List[Int64]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def test_a_table_read_from_a_worker_task_ends_without_nested_runtime_error() raises:
    var script = _script(2)
    script.add_query(_pages("0"))
    var copy = pg_copy_table_split_sql("public", "t", _names(), 0, -1)
    script.add_copy(_rows(FakePgCopy(copy.copy(), 2), 1, 3))
    var client = _OnWorker(_READ_ONE_SPLIT)
    var log = run_fake_postgres(script^, client)
    assert_equal(client.message, "")
    assert_equal(client.outcome, OUTCOME_DONE)
    _expect_ids(client.values, [1, 2, 3])
    assert_equal(log.connections(), 2)
    _expect(log.statements(0), [String(_SELECT)])
    _expect(
        log.statements(1),
        [
            String(_BEGIN_READ),
            String(_SELECT),
            pg_table_pages_sql("public", "t"),
            copy^,
            String(_COMMIT),
        ],
    )


def test_a_table_of_three_splits_read_from_a_worker_task_ends_in_split_order() raises:
    # The probe, the coordinator and two split connections.
    var script = _script(4)
    script.add_query(_pages("2500"))
    var export = FakePgQuery(String(PG_EXPORT_SNAPSHOT), ["pg_export_snapshot"])
    export.add_row([Optional(String(_SNAPSHOT))])
    script.add_query(export^)
    script.add_query(
        FakePgQuery.command(pg_set_snapshot_sql(String(_SNAPSHOT)), String("SET"))
    )
    var copies: List[String] = [
        pg_copy_table_split_sql("public", "t", _names(), 0, 1000),
        pg_copy_table_split_sql("public", "t", _names(), 1000, 2000),
        pg_copy_table_split_sql("public", "t", _names(), 2000, -1),
    ]
    for i in range(3):
        script.add_copy(_rows(FakePgCopy(copies[i].copy(), 2), i * 10, 2))
    var client = _OnWorker(_READ_THREE_SPLITS)
    var log = run_fake_postgres(script^, client)
    assert_equal(client.message, "")
    assert_equal(client.outcome, OUTCOME_DONE)
    _expect_ids(client.values, [0, 1, 10, 11, 20, 21])
    assert_equal(log.connections(), 4)
    _expect(
        log.statements(1),
        [
            String(_BEGIN_READ),
            String(_SELECT),
            pg_table_pages_sql("public", "t"),
            String(PG_EXPORT_SNAPSHOT),
            String(_COMMIT),
        ],
    )
    var commit_at = log.position(1, String(_COMMIT))
    for i in range(3):
        var c = log.connection_of(copies[i])
        assert_true(c >= 2)
        var import_at = log.position(c, pg_set_snapshot_sql(String(_SNAPSHOT)))
        assert_true(import_at < log.position(c, copies[i]))
        assert_true(log.position(c, copies[i]) < commit_at)


def test_a_table_write_from_a_worker_task_ends_with_its_rows_committed() raises:
    var script = FakePgScript(
        String(_USER), String(_PASSWORD), String("crm"), connections=1
    )
    script.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    script.add_copy_in(FakePgCopyIn(String(_COPY_IN), 2))
    var client = _OnWorker(_WRITE)
    var log = run_fake_postgres(script^, client)
    assert_equal(client.message, "")
    assert_equal(client.outcome, OUTCOME_DONE)
    _expect_ids(client.values, [4])
    _expect(
        log.statements(0),
        [String(_BEGIN), String(_CREATE), String(_COPY_IN), String(_COMMIT)],
    )
    assert_equal(len(log.copied_rows(0)), 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

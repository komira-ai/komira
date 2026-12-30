# The MySQL table kind called from a task on `WorkStealingRuntime`
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime", and step 15 of "Order of work"). A worker of that runtime marks its
# thread as one that drives a runtime, so a library that starts a runtime of
# its own inside the call fails there with `NestedRuntimeError`; the kind
# starts none, and reads on a reactor the task makes for its own thread. The
# test runs the real wire client against the fake server (loopback, port 0,
# TLS verified against the fake's throwaway root): the fake's client thread
# starts a runtime of two workers, spawns one task and joins it. The task
# checks that its thread is marked, then probes and opens a table.
#
# What the test proves:
#   * test_a_table_read_from_a_worker_task_ends_without_nested_runtime_error:
#     the probe and an open of a table, called from a task, end with the
#     table's rows, and the open's connection sent the session statement, the
#     transaction statements, the two metadata queries, the SELECT and COMMIT,
#     then quit.

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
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
from db_source import DbLogin, DbLoginSource
from db_source_mysql import MysqlScanResolver, my_columns_sql, my_tables_sql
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
from morsel.scan_morsel_resolver import ScanRequest
from scan_source.scan_params import ScanParams
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _SELECT = "SELECT `id` FROM `t`"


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
    p.put_str("database", "shop")
    p.put_str("tls", "verify-full")
    p.put_str("table", "t")
    return p^


def _read(port: UInt16) raises -> List[Int64]:
    """Probe and open `t`; the ids it read, in order."""
    var resolver = MysqlScanResolver[_Logins](
        False,
        _Logins(),
        Optional(Path(FAKE_MY_TLS_ROOT_PATH).read_text()),
        True,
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


struct _Task(StealableTask):
    """One step: check the thread is a worker's, then read."""

    comptime Output = List[Int64]

    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def step(mut self, mut io: StepIo) -> TaskStep[List[Int64]]:
        if not thread_drives_runtime():
            return TaskStep[List[Int64]].error(
                String("the task ran on a thread that drives no runtime")
            )
        try:
            return TaskStep[List[Int64]].done(_read(self.port))
        except e:
            return TaskStep[List[Int64]].error(String(e))


struct _OnWorker(FakeMyClient):
    """The fake's client: a runtime of two workers runs one `_Task`; keeps how
    it ended."""

    var outcome: UInt8
    var message: String
    var values: List[Int64]

    def __init__(out self):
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
        var ended = rt.spawn(_Task(port))^.join()
        self.outcome = ended.kind()
        self.message = ended.message()
        if self.outcome == OUTCOME_DONE:
            self.values = ended.take_value()
        _ = rt^


def _ok() -> FakeMyAnswer:
    return FakeMyAnswer.ok()


def _names(*names: String) -> List[FakeMyColumn]:
    var cols = List[FakeMyColumn]()
    for n in names:
        cols.append(FakeMyColumn(n, FAKE_MY_TYPE_VAR_STRING))
    return cols^


def _script() -> FakeMyScript:
    """The session, transaction and metadata statements of `t` (one `id`
    bigint column) and its SELECT of three rows; a probe and an open."""
    var s = FakeMyScript(
        String(_USER),
        String(_PASSWORD),
        String("shop"),
        connections=2,
    )
    s.add_query(String(MY_SET_SESSION), _ok())
    s.add_query(String(MY_ISOLATION), _ok())
    s.add_query(String(MY_SNAPSHOT), _ok())
    s.add_query(String(MY_COMMIT), _ok())
    var table = List[FakeMyRow]()
    var t = FakeMyRow()
    t.add_text("t")
    t.add_text("BASE TABLE")
    t.add_text("InnoDB")
    table.append(t^)
    s.add_query(
        my_tables_sql("t"),
        FakeMyAnswer.rows(_names("TABLE_NAME", "TABLE_TYPE", "ENGINE"), table^),
    )
    var info = List[FakeMyRow]()
    var c = FakeMyRow()
    c.add_text("id")
    c.add_text("bigint")
    c.add_text("bigint")
    c.add_text("19")
    c.add_text("0")
    c.add_null()
    info.append(c^)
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
            info^,
        ),
    )
    var rows = List[FakeMyRow]()
    for i in range(1, 4):
        var r = FakeMyRow()
        r.add_text(String(i))
        rows.append(r^)
    s.add_query(String(_SELECT), FakeMyAnswer.rows(_names("id"), rows^))
    return s^


def test_a_table_read_from_a_worker_task_ends_without_nested_runtime_error() raises:
    var client = _OnWorker()
    var log = run_fake_mysql(_script(), client)
    assert_equal(client.message, "")
    assert_equal(client.outcome, OUTCOME_DONE)
    assert_equal(len(client.values), 3)
    for i in range(3):
        assert_equal(client.values[i], Int64(i + 1))
    assert_equal(log.connections(), 2)
    for c in range(2):
        assert_true(log.logged_in(c))
        assert_true(log.quit(c))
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
    assert_equal(open[5], _SELECT)
    assert_equal(open[6], MY_COMMIT)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

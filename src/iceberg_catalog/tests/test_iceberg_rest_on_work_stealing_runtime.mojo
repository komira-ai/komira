# =============================================================================
# test_iceberg_rest_on_work_stealing_runtime.mojo — the REST catalog client,
#   over the production HttpIcebergRestTransport, called from tasks on
#   async_rt's WorkStealingRuntime.
# =============================================================================
#
# A worker thread of WorkStealingRuntime carries the "drives a runtime" mark,
# and building a `BlockingRuntime` on such a thread raises
# `NestedRuntimeError` (async_rt/runtime/nested_runtime.mojo). The library
# starts no runtime of its own: every call takes the reactor of its caller.
# Each task here is that caller. Its step builds a reactor, the IcebergRestCatalog
# and its transport, then resolves a table through the `IcebergCatalog` seam
# (GET /v1/config, then loadTable) on that reactor, with the runtime type
# `WorkStealingRuntime[_LoadOnWorker]` as `RT`. The task holds no reactor across
# steps; until http_client runs on the runtime's shared reactor, a task hands
# the call a reactor of its own.
#
# The connector is in-process (no socket, no DNS: the host is an IP literal):
# it answers GET /v1/config with an empty config, a loadTable of `gone` with a
# 404 ErrorModel, and a loadTable of any other table with a metadata location
# that names the table. Every result is the task's outcome, read by the test
# thread with `join`; no case waits on time.
#
#   * test_rest_load_on_a_worker_finishes_without_nested_runtime_error: one
#     task resolves `db.orders`. It finishes DONE, on a thread that carries
#     the mark, with the location the catalog answered. A library that started
#     a private BlockingRuntime inside the call would end the task ERR with
#     `NestedRuntimeError: BlockingRuntime: cannot start a runtime on a thread
#     that drives one`.
#   * test_rest_loads_from_many_tasks_each_get_their_own_table: twelve tasks
#     on three workers each resolve their own table at once. Every task
#     finishes DONE with its own table's location: no call reads another's
#     response, and none starts a runtime on the worker it runs on.
#   * test_rest_404_on_a_worker_is_the_catalogs_error: a task resolves
#     `db.gone`. It ends ERR with the catalog's typed error by exact text,
#     not with NestedRuntimeError: the failure path starts no runtime either.
#   * test_transport_failure_on_a_worker_is_catalog_unavailable: the
#     connector factory fails. The task ends ERR with
#     `ICEBERG_CATALOG_UNAVAILABLE` naming the config request and the
#     connector's error, by exact text.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from containers.slab import Slab
from http_core.transport.io_stream import (
    Connector,
    IoStream,
    NEGOTIATED_HTTP_1_1,
    StreamIo,
    TRANSPORT_KIND_KERNEL_TCP,
)
from http_core.transport.scripted import ScriptedStream

from iceberg_catalog.iceberg_catalog import IcebergCatalog, ResolvedTable
from iceberg_catalog.iceberg_rest_catalog_client import (
    IcebergRestCatalog,
    StaticBearerToken,
)
from iceberg_catalog.iceberg_rest_transport import HttpIcebergRestTransport


comptime _HOST: String = "192.0.2.1"
comptime _PORT: UInt16 = 8181
comptime _GONE_BODY: String = (
    '{"error":{"message":"Table does not exist",'
    '"type":"NoSuchTableException","code":404}}'
)
# What a task's outcome starts with when its step ran on a marked thread.
comptime _ON_WORKER: String = "on a worker: "


# =============================================================================
# the routing connector
# =============================================================================


def _request_path(written: List[UInt8]) -> String:
    """The path of the request line `GET <path> HTTP/1.1` in `written`."""
    var n = len(written)
    var start = -1
    for i in range(n):
        if written[i] == UInt8(32):
            if start < 0:
                start = i + 1
            else:
                return String(unsafe_from_utf8=Span(written)[start:i])
    return String("")


def _location(table: String) -> String:
    return String("s3://wh/db/") + table + "/metadata/00001.metadata.json"


def _answer(path: String) -> List[UInt8]:
    """The response to the request for `path`: the config, a 404 for the table
    `gone`, else the loadTable result of the table the path names."""
    var status = 200
    var body: String
    if path.startswith(String("/v1/config")):
        body = String('{"defaults":{},"overrides":{}}')
    else:
        var table = String(path[byte = path.rfind("/").or_else(-1) + 1 :])
        if table == String("gone"):
            status = 404
            body = String(_GONE_BODY)
        else:
            body = (
                String('{"metadata-location":"')
                + _location(table)
                + '","metadata":{"format-version":2},"config":{}}'
            )
    var text = (
        String("HTTP/1.1 ")
        + String(status)
        + " Answer\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


struct _RouteStream(IoStream, Movable, Deinitable):
    var _written: List[UInt8]
    var _answer: ScriptedStream
    var _answered: Bool

    def __init__(out self):
        self._written = List[UInt8]()
        self._answer = ScriptedStream()
        self._answered = False

    def try_read[
        RT: Runtime, o: Origin[mut=True],
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        dst: Span[UInt8, o],
    ) raises -> StreamIo:
        if not self._answered:
            self._answered = True
            self._answer = ScriptedStream.from_read_script(
                _answer(_request_path(self._written))
            )
        return self._answer.try_read[RT, o](reactor, dst)

    def try_write[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        src: Span[UInt8, _],
    ) raises -> StreamIo:
        self._written.extend(src)
        return StreamIo.ready(Int64(len(src)))

    def unread(mut self, src: Span[UInt8, _]) raises:
        self._answer.unread(src)

    def close(var self):
        pass

    def negotiated_protocol(self) -> UInt8:
        return NEGOTIATED_HTTP_1_1

    def fd(self) -> Int32:
        return Int32(-1)


struct _RouteConnector(Connector, Movable, Deinitable):
    comptime Stream = _RouteStream

    def __init__(out self):
        pass

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> _RouteStream:
        _ = ip_be
        _ = port
        return _RouteStream()

    def transport_kind(self) -> UInt8:
        return TRANSPORT_KIND_KERNEL_TCP

    def is_tls(self) -> Bool:
        return False

    def set_dial_host(mut self, var host: String):
        _ = host^


def _route() raises -> _RouteConnector:
    return _RouteConnector()


def _refusing() raises -> _RouteConnector:
    raise Error("connector setup failed")


comptime _Transport = HttpIcebergRestTransport[_RouteConnector]
comptime _Catalog = IcebergRestCatalog[_Transport, StaticBearerToken]


# =============================================================================
# the task
# =============================================================================


def _backend() -> UInt8:
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


def _resolve[
    C: IcebergCatalog, //, RT: Runtime
](
    mut catalog: C, mut reactor: Reactor[RT.Sink], table: String
) raises -> ResolvedTable:
    """`table` of namespace `db`, through the seam the read path uses."""
    return catalog.load_table[RT](reactor, String("db"), table)


struct _LoadOnWorker(StealableTask):
    """Resolves `db.<table>` in one step, on the reactor the step builds.
    `refuse` makes the transport's connector factory fail. Its outcome starts
    with `_ON_WORKER` when the step ran on a thread that drives a runtime."""

    comptime Output = String

    var table: String
    var refuse: Bool

    def __init__(out self, var table: String, refuse: Bool = False):
        self.table = table^
        self.refuse = refuse

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var where = String("")
        if thread_drives_runtime():
            where = String(_ON_WORKER)
        try:
            var reactor = Reactor[NoopSink](
                NoopSink(_placeholder=UInt8(0)), _backend()
            )
            var transport = _Transport(_route)
            if self.refuse:
                transport = _Transport(_refusing)
            var catalog = _Catalog(
                String(_HOST),
                transport^,
                StaticBearerToken(String("t0k")),
                port=_PORT,
            )
            var t = _resolve[WorkStealingRuntime[_LoadOnWorker]](
                catalog, reactor, self.table
            )
            return TaskStep[String].done(where + t.metadata_location)
        except e:
            return TaskStep[String].error(where + String(e))


# =============================================================================
# helpers
# =============================================================================


def _runtime(workers: Int, max_tasks: Int) raises -> WorkStealingRuntime[
    _LoadOnWorker
]:
    return WorkStealingRuntime[_LoadOnWorker](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _join_done(var handle: WorkStealingJoinHandle[_LoadOnWorker]) raises -> String:
    """Join a task that must finish DONE and return its value; a task that
    ended ERR fails the test with its message."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(String("the task did not finish: ") + outcome.message())
    return outcome.take_value()


def _join_error(var handle: WorkStealingJoinHandle[_LoadOnWorker]) raises -> String:
    """Join a task that must end ERR and return its message."""
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    return outcome.message()


# =============================================================================
# cases
# =============================================================================


def test_rest_load_on_a_worker_finishes_without_nested_runtime_error() raises:
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_LoadOnWorker(String("orders")))
    assert_equal(
        _join_done(handle^), String(_ON_WORKER) + _location(String("orders"))
    )
    _ = rt^


def test_rest_loads_from_many_tasks_each_get_their_own_table() raises:
    comptime TASKS = 12
    var rt = _runtime(3, TASKS)
    var handles = Slab[WorkStealingJoinHandle[_LoadOnWorker]]()
    for i in range(TASKS):
        handles.append(rt.spawn(_LoadOnWorker(String("t") + String(i))))
    # Joined last to first: `pop` takes the last handle.
    for i in range(TASKS - 1, -1, -1):
        var last = handles.pop()
        assert_equal(
            _join_done(last.take()),
            String(_ON_WORKER) + _location(String("t") + String(i)),
        )
    _ = rt^


def test_rest_404_on_a_worker_is_the_catalogs_error() raises:
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_LoadOnWorker(String("gone")))
    assert_equal(
        _join_error(handle^),
        String(_ON_WORKER)
        + "ICEBERG_TABLE_NOT_FOUND: loadTable 'db.gone': HTTP 404:"
        + " NoSuchTableException: Table does not exist",
    )
    _ = rt^


def test_transport_failure_on_a_worker_is_catalog_unavailable() raises:
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_LoadOnWorker(String("orders"), refuse=True))
    assert_equal(
        _join_error(handle^),
        String(_ON_WORKER)
        + "ICEBERG_CATALOG_UNAVAILABLE: GET /v1/config: transport error:"
        + " connector setup failed",
    )
    _ = rt^


def main() raises:
    test_rest_load_on_a_worker_finishes_without_nested_runtime_error()
    test_rest_loads_from_many_tasks_each_get_their_own_table()
    test_rest_404_on_a_worker_is_the_catalogs_error()
    test_transport_failure_on_a_worker_is_catalog_unavailable()
    print("PASS iceberg_catalog rest on work-stealing runtime")

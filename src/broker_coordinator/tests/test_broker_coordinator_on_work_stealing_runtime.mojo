# =============================================================================
# broker_coordinator/tests/test_broker_coordinator_on_work_stealing_runtime.mojo
#   The coordinator serves from a task on WorkStealingRuntime: it takes the
#   runtime from its caller and starts none of its own.
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime", and step 15 of its "Order of work". Every worker thread of
# `WorkStealingRuntime` is marked as one that drives a runtime, so a library
# that starts a runtime of its own inside a call fails there with
# `NestedRuntimeError`. Here one task builds a `BrokerCoordinatorService` on a
# worker and serves three requests through it, with the runtime it runs on
# (`WorkStealingRuntime`) passed to `run_for`: a first heartbeat (a membership
# change, whose reassign parks once on the in-memory CAS store and resumes), a
# second heartbeat from the same node (a coalesce hit, answered in one step),
# and a `GET /health`. The task must finish with all three answered 200.
#
# The task does everything in one step, so the worker it starts on is the one
# it ends on; the client is a blocking libc socket on loopback with port 0
# (the kernel picks it). Every read waits at most 10 s for a reply, so a reply
# that never comes fails the task instead of hanging it. No clock is read.
# =============================================================================

from std.ffi import external_call
from std.sys.info import CompilationTarget

from std.testing import assert_equal, assert_false

from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)

from broker import ClusterAssignmentStore
from broker_coordinator import (
    BrokerCoordinatorService,
    BrokerHeartbeatCoordinator,
)
from objectstore.shared_in_memory_slow_cas_store import (
    SharedInMemorySlowCasStore,
)

from http_server.server import HttpServerConfig

from supervisor_proto.supervisor import (
    SupervisorHeartbeat as PbSupervisorHeartbeat,
    JobPhase as PbJobPhase,
)
from broker_proto.broker import NodeLoad as PbNodeLoad
from proto_codec import encode_proto


comptime _Store = SharedInMemorySlowCasStore


# =============================================================================
# §1 — a blocking libc client on loopback.
# =============================================================================
comptime _AF_INET: Int32 = 2
comptime _SOCK_STREAM: Int32 = 1
comptime _RECV_WAIT_MS: Int32 = 10_000


def _sockaddr_in_loopback(port: UInt16) -> Array[UInt8, 16]:
    var addr = Array[UInt8, 16](fill=UInt8(0))
    comptime if CompilationTarget.is_macos():
        addr[0] = UInt8(16)
        addr[1] = UInt8(_AF_INET)
    else:
        addr[0] = UInt8(_AF_INET)
    addr[2] = UInt8(Int(port >> 8) & 0xFF)
    addr[3] = UInt8(Int(port) & 0xFF)
    addr[4] = UInt8(127)
    addr[7] = UInt8(1)
    return addr^


def _connect(port: UInt16) raises -> Int32:
    var fd = external_call["socket", Int32](
        Int32(_AF_INET), Int32(_SOCK_STREAM), Int32(0)
    )
    if fd < Int32(0):
        raise Error("test: socket() failed")
    var addr = _sockaddr_in_loopback(port)
    # SAFETY: `addr` is a local 16-byte array that outlives the `connect`
    # call, the only reader of this pointer; origin: the local `addr`.
    var addr_ptr = Pointer(to=addr).unsafe_bitcast[UInt8]()
    var rc = external_call["connect", Int32](fd, addr_ptr, UInt32(16))
    if rc < Int32(0):
        _ = external_call["close", Int32](fd)
        raise Error("test: connect() failed")
    return fd


def _send_all(fd: Int32, bytes: List[UInt8]) raises:
    var total = len(bytes)
    var sent = 0
    # SAFETY: `bytes` is borrowed for the whole loop and not resized, so its
    # buffer of `total` bytes stays valid; each send reads inside it.
    var raw = bytes.unsafe_ptr()
    while sent < total:
        var rc = external_call["send", Int64](
            fd, raw + sent, UInt64(total - sent), Int32(0)
        )
        if rc <= Int64(0):
            raise Error("test: send() failed")
        sent = sent + Int(rc)


def _recv_some(fd: Int32, max_bytes: Int) raises -> String:
    """Wait at most 10 s for the socket to be readable (poll for POLLIN, 1 on
    Linux and macOS; `struct pollfd` is {int fd; short events; short revents},
    so events sits in the low half of the second Int32), then read once."""
    var pfd = Array[Int32, 2](fill=Int32(0))
    pfd[0] = fd
    pfd[1] = Int32(1)
    # SAFETY: `pfd` is a local 8-byte pollfd that outlives the `poll` call,
    # which reads and writes only inside it; origin: the local `pfd`.
    var pfd_ptr = Pointer(to=pfd).unsafe_bitcast[UInt8]()
    var ready = external_call["poll", Int32](pfd_ptr, UInt64(1), _RECV_WAIT_MS)
    if ready < Int32(0):
        raise Error("test: poll() failed")
    if ready == Int32(0):
        raise Error("test: no reply within 10 s: the serve loop did not answer")
    var buf = List[UInt8]()
    buf.resize(unsafe_uninit_length=max_bytes)
    # SAFETY: `buf` holds `max_bytes` bytes and is not resized while `recv`
    # writes at most `max_bytes` into it; origin: the local `buf`.
    var n = external_call["recv", Int64](
        fd, buf.unsafe_ptr(), UInt64(max_bytes), Int32(0)
    )
    if n < Int64(0):
        raise Error("test: recv() failed")
    var out = String("")
    for i in range(Int(n)):
        out += chr(Int(buf[i]))
    return out^


# =============================================================================
# §2 — the requests.
# =============================================================================
def _heartbeat_request(node_id: String) raises -> List[UInt8]:
    var load = PbNodeLoad(UInt64(0), UInt32(0), Optional[UInt32]())
    var hb = PbSupervisorHeartbeat(
        String("00000000-0000-0000-0000-000000000000"),  # job_id (nil)
        PbJobPhase(PbJobPhase.JOB_PHASE_RUNNING),
        String("broker-node-") + node_id,
        None,
        None,
        None,
        Optional[String](node_id),
        Optional[PbNodeLoad](load^),
        List[UInt32](),
        Optional[String](String("127.0.0.1")),
        Optional[UInt32](UInt32(9092)),
    )
    var body = encode_proto[PbSupervisorHeartbeat](hb)
    var head = String("POST /internal/heartbeat HTTP/1.1\r\n")
    head += String("Host: localhost\r\n")
    head += String("Content-Type: application/protobuf\r\n")
    head += String("Content-Length: ") + String(len(body)) + String("\r\n\r\n")
    var out = List[UInt8]()
    var hbytes = head.as_bytes()
    for i in range(len(hbytes)):
        out.append(hbytes[i])
    for i in range(len(body)):
        out.append(body[i])
    return out^


def _health_request() -> List[UInt8]:
    var s = String("GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n")
    var bytes = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(bytes)):
        out.append(bytes[i])
    return out^


# =============================================================================
# §3 — one request served through the service, on the runtime passed in.
# =============================================================================
def _serve_request[
    RT: Runtime
](
    mut service: BrokerCoordinatorService[_Store],
    var request: List[UInt8],
    content_type: String,
) raises:
    """Connect, drive accept, send `request`, drive the round trip, and
    require a `200` reply of `content_type`; raise with the reply when it is
    anything else."""
    var c = _connect(service.local_port())
    service.run_for[RT](6, Int32(300_000))
    _send_all(c, request)
    service.run_for[RT](12, Int32(50_000))
    var reply = _recv_some(c, 1024)
    _ = external_call["close", Int32](c)
    if not reply.startswith("HTTP/1.1 200"):
        raise Error(String("test: expected a 200 reply, got: ") + reply)
    if reply.lower().find(String("content-type: ") + content_type).or_else(-1) < 0:
        raise Error(
            String("test: expected content-type ")
            + content_type
            + String(", got: ")
            + reply
        )


def _serve_three[RT: Runtime]() raises -> Int:
    """Build a coordinator over a CAS store that parks each round trip once,
    and serve the three requests of the module header through it. Returns
    the number answered 200."""
    var store = ClusterAssignmentStore[_Store](
        _Store(slow_ticks=1, raise_on_read_start=False), String("cl-ws")
    )
    var coord = BrokerHeartbeatCoordinator[_Store](
        store^, String("cl-ws"), String("example-data"), 6
    )
    var service = BrokerCoordinatorService[_Store](
        coord^, HttpServerConfig.default_ephemeral()
    )
    var answered = 0
    # A membership change: the reassign parks on the store and resumes.
    _serve_request[RT](
        service, _heartbeat_request(String("1")), String("application/protobuf")
    )
    answered += 1
    if service.driver_ref().park_count() < Int64(1):
        raise Error("test: the first heartbeat's reassign did not park")
    # The same membership: a coalesce hit, one step.
    _serve_request[RT](
        service, _heartbeat_request(String("1")), String("application/protobuf")
    )
    answered += 1
    _serve_request[RT](service, _health_request(), String("application/json"))
    answered += 1
    _ = service^
    return answered


# =============================================================================
# §4 — the task.
# =============================================================================
struct _ServeOnWorker(StealableTask):
    """A task that serves the coordinator's requests in its one step, on the
    worker thread that runs it, with `WorkStealingRuntime` as the runtime."""

    comptime Output = Int

    var answered: Int

    def __init__(out self):
        self.answered = 0

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        if not thread_drives_runtime():
            return TaskStep[Int].error(
                String("test: the step ran on a thread not marked as a worker")
            )
        try:
            self.answered = _serve_three[WorkStealingRuntime[_ServeOnWorker]]()
        except e:
            return TaskStep[Int].error(String(e))
        return TaskStep[Int].done(self.answered)


def _runtime() raises -> WorkStealingRuntime[_ServeOnWorker]:
    return WorkStealingRuntime[_ServeOnWorker](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=2,
            worker_threads=Optional[Int](2),
        )
    )


# =============================================================================
# TESTS
# =============================================================================
def test_coordinator_serves_from_a_work_stealing_task() raises:
    """A task on `WorkStealingRuntime` builds the coordinator on its worker
    and serves a parked reassign, a coalesce hit and a health check with the
    runtime it runs on: it finishes DONE with all three answered, not ERR
    with `NestedRuntimeError`. The thread that spawns and joins is not
    marked."""
    var rt = _runtime()
    var handle = rt.spawn(_ServeOnWorker())
    var outcome = handle^.join()
    if outcome.kind() == OUTCOME_ERR:
        raise Error(String("the task failed: ") + outcome.message())
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), 3)
    assert_false(thread_drives_runtime())
    _ = rt^
    print("  test_coordinator_serves_from_a_work_stealing_task: PASS")


def main() raises:
    print(
        "test_broker_coordinator_on_work_stealing_runtime — the coordinator"
        " takes its runtime from its caller"
    )
    test_coordinator_serves_from_a_work_stealing_task()
    print("ALL test_broker_coordinator_on_work_stealing_runtime tests PASS")

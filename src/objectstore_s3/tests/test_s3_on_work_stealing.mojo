# =============================================================================
# test_s3_on_work_stealing.mojo -- objectstore_s3's stores, file system and
# streams read from tasks on WorkStealingRuntime
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. objectstore_s3 takes its caller's runtime `RT`
# and a factory of that runtime's reactors (`mk_reactor`) beside its
# connector factory, and each store sends on a reactor the factory made, so
# a read from a task starts no runtime.
#
# Each task here builds what it reads with in one step, on a worker, with
# `RT` the runtime it runs on, and reads:
#
#   * a whole object through `S3Store.get`;
#   * four ranges too far apart to coalesce through
#     `S3Fs.read_ranges_prefetched` with three in flight: the first request
#     is sent alone (it pins the handle's ETag), then the other three at
#     once on fork_join's helper threads, over three stores, each with a
#     reactor of its own from the factory;
#   * a footer through the `S3Fs` an `S3ScanFs` opens;
#   * an object written and read back through `S3ConditionalStore`'s
#     streamed verbs (`put_stream`, `get_stream`), whose `S3Streams` sends on
#     a reactor of its own and reads the body on the same one;
#   * an absent key, which must end with S3's NOT_FOUND, word for word;
#   * a HEAD whose dial is refused, which must end NOT_SENT with the
#     client's error, not `NestedRuntimeError`.
#
# The task finishes DONE with what it read and says whether its thread was
# marked, so a pass is a read made on a worker and not on the thread that
# spawned it. A batch of nine reads on three workers runs more tasks than
# workers. Outside a task, a reactor factory that raises makes the store's
# construction raise its error, unchanged.
#
# The fake: komira_test_fake_s3's `FakeS3Connector` (S3's answers from an
# in-memory bucket, no socket). The ranged read's stores dial the process's
# one shared fake (`FakeS3Connector.shared()`), so all of them read the same
# version of the object. The reactor: the factory makes a BACKEND_MOCK
# reactor of the runtime's sink (`NoopSink`), which opens no descriptor,
# since the fake has no socket to wait on.
#
# No clock and no sleep: each test joins its tasks, and every answer the
# tasks read is final (a 200, a 206, a 404), so no send is retried; the
# refused dial is sent once (`max_attempts=1`).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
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
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from containers.slab import Slab
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource
from objectstore.types import WritePrecondition
from objectstore_s3 import (
    AddressingStyle,
    S3ConditionalStore,
    S3Config,
    S3Fs,
    S3FsOptions,
    S3ScanFs,
    S3Store,
)
from plan_expr.fs_descriptor_pod import FS_SCHEME_S3
from retry import Backoff, Jitter, RetryPolicy


comptime _GET: Int = 0  # S3Store.get
comptime _PREFETCH: Int = 1  # S3Fs.read_ranges_prefetched, three in flight
comptime _FOOTER: Int = 2  # S3ScanFs.open_scan_fs, then S3Fs.read_footer
comptime _STREAMED: Int = 3  # S3ConditionalStore.put_stream, get_stream
comptime _ABSENT: Int = 4  # S3Store.get of a key the bucket does not hold
comptime _REFUSED: Int = 5  # S3Store.head, its dial refused

comptime _T0 = 1790000000
comptime _DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"  # 36 bytes
# The ranged read's object: byte i is 'a' + i % 26. Its ranges start
# _FAR apart, too far for S3Fs to coalesce two into one request.
comptime _BIG = 3_400_000
comptime _FAR = 1_100_000
comptime _BUCKET_FAR = "far"


comptime _Rt = WorkStealingRuntime[_S3Read]


# ---- the factories ----------------------------------------------------------


def _mock_reactor() raises -> Reactor[NoopSink]:
    """The reactor factory every store here takes: a reactor of the
    runtime's sink that opens no descriptor."""
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)


def _no_reactor() raises -> Reactor[NoopSink]:
    """A reactor factory that cannot make one."""
    raise Error("no reactor for this store")


def _mk_lake() raises -> FakeS3Connector:
    """A fake of its own whose bucket `lake` holds `d/digits`."""
    var c = FakeS3Connector()
    c.seed("d/digits", _DIGITS)
    return c^


def _mk_shared() raises -> FakeS3Connector:
    """The process's one shared fake, which `_seed_far` filled."""
    return FakeS3Connector.shared()


def _mk_refused() raises -> ScriptedConnector:
    """A connector whose one dial is refused (ECONNREFUSED)."""
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    return c^


# ---- the settings -----------------------------------------------------------


def _config() raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=1,
            deadline_ms=Int64(60_000),
        ),
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(
            String("AKIDEXAMPLE"),
            String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            String(""),
        )
    )


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _buf_text(b: SharedAlignedBuffer[HeapRegion]) -> String:
    var view = b.view_range_ro(0, b.len())
    return String(unsafe_from_utf8=view.into_span())


def _letters(start: Int, n: Int) -> String:
    """Bytes `start`..`start + n` of the ranged read's object."""
    var out = List[UInt8]()
    for i in range(start, start + n):
        out.append(UInt8(0x61 + i % 26))
    return _text(out)


def _seed_far() raises:
    """Puts the ranged read's object in bucket `far` of the shared fake."""
    var body = List[UInt8](capacity=_BIG)
    for i in range(_BIG):
        body.append(UInt8(0x61 + i % 26))
    var c = FakeS3Connector.shared()
    c.seed_in(_BUCKET_FAR, "r/big", body^)


struct _Source(ChunkSource, Movable):
    """`data`, read once."""

    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(len(dst), len(self.data) - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


struct _Sink(ChunkSink, Movable):
    """Keeps every chunk."""

    var bytes: List[UInt8]

    def __init__(out self):
        self.bytes = List[UInt8]()

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        self.bytes.extend(chunk)


# ---- the reads, one per task kind -------------------------------------------


def _get() raises -> String:
    var store = S3Store[_Rt, FakeS3Connector, StaticCredsSource, FixedClock](
        _config(), _mk_lake, _mock_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    return _text(store.get("lake", "d/digits"))


def _prefetch() raises -> String:
    var fs = S3Fs[_Rt, FakeS3Connector, StaticCredsSource, FixedClock].built(
        _BUCKET_FAR,
        _config(),
        _mk_shared,
        _mock_reactor,
        HttpClientConfig.defaults(),
        _creds(),
        FixedClock(_T0),
        S3FsOptions(prefetch_max_inflight=3),
    )
    var f = fs.open("r/big")
    var ranges = List[Tuple[Int64, Int64]]()
    ranges.append((Int64(0), Int64(3)))
    ranges.append((Int64(_FAR), Int64(3)))
    ranges.append((Int64(2 * _FAR), Int64(3)))
    ranges.append((Int64(3 * _FAR), Int64(3)))
    var out = fs.read_ranges_prefetched(f, ranges)
    return (
        _buf_text(out[0])
        + " "
        + _buf_text(out[1])
        + " "
        + _buf_text(out[2])
        + " "
        + _buf_text(out[3])
        + " stores="
        + String(fs.stores_built())
    )


def _footer() raises -> String:
    var opener = S3ScanFs[_Rt, FakeS3Connector, StaticCredsSource, FixedClock](
        _config(), _mk_lake, _mock_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    var fs = opener.open_scan_fs(FS_SCHEME_S3, "lake")
    var footer = fs.read_footer("d/digits", 10)
    return _text(footer.bytes) + " of " + String(footer.file_size)


def _streamed() raises -> String:
    var store = S3ConditionalStore[_Rt, FakeS3Connector, StaticCredsSource, FixedClock].built(
        "lake", _config(), _mk_lake, _mock_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    var body = _Source(_bytes("streamed from a worker"))
    _ = store.put_stream(Path.parse("w/streamed"), WritePrecondition.if_none_match_star(), 8, body)
    var sink = _Sink()
    _ = store.get_stream(Path.parse("w/streamed"), None, 5, sink)
    return _text(sink.bytes)


def _absent() raises -> String:
    var store = S3Store[_Rt, FakeS3Connector, StaticCredsSource, FixedClock](
        _config(), _mk_lake, _mock_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    return _text(store.get("lake", "absent"))


def _refused() raises -> String:
    var store = S3Store[_Rt, ScriptedConnector, StaticCredsSource, FixedClock](
        _config(), _mk_refused, _mock_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    return String(store.head("lake", "d/digits").size)


def _read(kind: Int) raises -> String:
    if kind == _GET:
        return _get()
    if kind == _PREFETCH:
        return _prefetch()
    if kind == _FOOTER:
        return _footer()
    if kind == _STREAMED:
        return _streamed()
    if kind == _ABSENT:
        return _absent()
    return _refused()


# ---- the task ---------------------------------------------------------------


struct _S3Read(StealableTask):
    """One read of kind `kind`, in one step: DONE with "marked " or
    "unmarked " (whether the worker's thread drives a runtime) and what it
    read, or ERR with the read's error."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var mark = String("marked ") if thread_drives_runtime() else String("unmarked ")
        try:
            return TaskStep[String].done(mark + _read(self.kind))
        except e:
            return TaskStep[String].error(String(e))


def _runtime(workers: Int, max_tasks: Int) raises -> _Rt:
    return _Rt(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _join_done(var handle: WorkStealingJoinHandle[_S3Read]) raises -> String:
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error("the task did not finish DONE: " + outcome.message())
    return outcome.take_value()


def _join_error(var handle: WorkStealingJoinHandle[_S3Read]) raises -> String:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR, "the task finished, but its read should have failed")
    return outcome.message()


def _one(kind: Int) raises -> String:
    """`kind` read from one task on a runtime of two workers."""
    var rt = _runtime(2, 4)
    var out = _join_done(rt.spawn(_S3Read(kind)))
    _ = rt^
    return out^


def _one_error(kind: Int) raises -> String:
    var rt = _runtime(2, 4)
    var out = _join_error(rt.spawn(_S3Read(kind)))
    _ = rt^
    return out^


# ---- the tests --------------------------------------------------------------


def test_a_store_reads_an_object_from_a_task() raises:
    assert_equal(_one(_GET), "marked " + _DIGITS)
    # The spawning thread drives no runtime: the read ran on a worker.
    assert_false(thread_drives_runtime())


def test_a_prefetch_from_a_task_runs_on_a_store_and_reactor_per_worker() raises:
    _seed_far()
    assert_equal(
        _one(_PREFETCH),
        "marked "
        + _letters(0, 3)
        + " "
        + _letters(_FAR, 3)
        + " "
        + _letters(2 * _FAR, 3)
        + " "
        + _letters(3 * _FAR, 3)
        + " stores=3",
    )


def test_a_scan_file_system_reads_a_footer_from_a_task() raises:
    assert_equal(_one(_FOOTER), "marked qrstuvwxyz of 36")


def test_the_streamed_verbs_write_and_read_from_a_task() raises:
    assert_equal(_one(_STREAMED), "marked streamed from a worker")


def test_nine_reads_on_three_workers() raises:
    var rt = _runtime(3, 16)
    var handles = Slab[WorkStealingJoinHandle[_S3Read]]()
    for _ in range(9):
        handles.append(rt.spawn(_S3Read(_GET)))
    for _ in range(len(handles)):
        var last = handles.pop()
        assert_equal(_join_done(last.take()), "marked " + _DIGITS)
    _ = rt^


def test_an_absent_key_from_a_task_is_not_found() raises:
    assert_equal(
        _one_error(_ABSENT),
        "StoreError[NOT_FOUND] GetObject s3://lake/absent status=404 s3_code=NoSuchKey s3_message=fake",
    )


def test_a_refused_dial_from_a_task_is_not_sent() raises:
    var message = _one_error(_REFUSED)
    assert_true(message.startswith("StoreError[NOT_SENT] HEAD s3://lake/d/digits: "), message)
    assert_true(message.find("CONNECT_FAILED").or_else(-1) >= 0, message)
    assert_true(message.find("NestedRuntimeError").or_else(-1) < 0, message)


def test_a_reactor_factory_that_fails_fails_the_store() raises:
    # Outside a task: the store calls the factory as it is built, and its
    # error comes through as it is.
    var message = String("")
    try:
        _ = S3Store[_Rt, FakeS3Connector, StaticCredsSource, FixedClock](
            _config(), _mk_lake, _no_reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
        )
    except e:
        message = String(e)
    assert_equal(message, "no reactor for this store")


def main() raises:
    test_a_store_reads_an_object_from_a_task()
    test_a_prefetch_from_a_task_runs_on_a_store_and_reactor_per_worker()
    test_a_scan_file_system_reads_a_footer_from_a_task()
    test_the_streamed_verbs_write_and_read_from_a_task()
    test_nine_reads_on_three_workers()
    test_an_absent_key_from_a_task_is_not_found()
    test_a_refused_dial_from_a_task_is_not_sent()
    test_a_reactor_factory_that_fails_fails_the_store()
    print("PASS objectstore_s3 reads on WorkStealingRuntime")

# =============================================================================
# test_gcs_grpc_backend_runtimes.mojo — StorageGrpcBackend runs on the runtime
#   its caller picks.
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": the backend is generic over its caller's `RT: Runtime` and drives
# the `Reactor[RT.Sink]` the caller hands it. Each case here builds the
# backend over one of the three runtimes a program may pick (the blocking
# runtime of a synchronous caller, the engine's per-core runtime, the
# work-stealing runtime of a service that shares its host), with a reactor
# the test built, and runs a whole GetObject on it: the call's reply comes
# back mapped onto the seam's value, or its gRPC status onto its StoreError
# kind. The runtimes are named as types only; none is started.
#
# The wire is a scripted HTTP/2 connection, as in test_gcs_grpc_backend: the
# connector reports TLS and ALPN h2, and the "server" is a pre-written frame
# script served one byte per read. No socket, no credential, no service.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import WorkStealingRuntime
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask, TaskStep
from gcp_core import StaticTokenSource
from http_client.client import HttpClientConfig
from http_core.codec.h2.frame import (
    SETTINGS_INITIAL_WINDOW_SIZE,
    SettingsEntry,
    encode_data_frame,
    encode_headers_frame,
    encode_settings_frame,
    encode_window_update_frame,
)
from http_core.codec.h2.hpack import HpackEncoder, HpackHeader
from http_core.transport.io_stream import NEGOTIATED_HTTP_2
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock

from objectstore_gcs import (
    GCS_ERR_NOT_FOUND,
    StorageGrpcBackend,
    gcs_store_error_kind_from_message,
)


comptime _BUCKET = "acme"
comptime _RESOURCE = "projects/_/buckets/acme"
comptime _KEY = "logs/a.parquet"
comptime _NOT_FOUND = 5
"""google.rpc.Code NOT_FOUND."""


struct _Finished(StealableTask):
    """The task type the work-stealing runtime is named with: it finishes on
    its first step. No runtime here is started, so it never runs."""

    comptime Output = Int

    def __init__(out self):
        pass

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        return TaskStep[Int].done(0)


comptime _Blocking = BlockingRuntime[NoopSink]
comptime _PerCore = PerCoreAsyncRuntime[NoopSink]
comptime _WorkStealing = WorkStealingRuntime[_Finished]


# =============================================================================
# The caller's reactor.
# =============================================================================


def _reactor() raises -> Reactor[NoopSink]:
    """The reactor a caller hands the backend: the sink of all three
    runtimes is `NoopSink`, on the host's own backend."""
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


# =============================================================================
# The scripted HTTP/2 server.
# =============================================================================


def _varint(mut out: List[UInt8], v: UInt64):
    var x = v
    while x >= 0x80:
        out.append(UInt8((x & 0x7F) | 0x80))
        x >>= 7
    out.append(UInt8(x))


def _str(mut out: List[UInt8], field: Int, s: String):
    _varint(out, UInt64(field * 8 + 2))
    _varint(out, UInt64(s.byte_length()))
    for b in s.as_bytes():
        out.append(b)


def _int(mut out: List[UInt8], field: Int, v: Int):
    _varint(out, UInt64(field * 8))
    _varint(out, UInt64(v))


def _object(name: String, generation: Int, size: Int, etag: String) -> List[UInt8]:
    """A google.storage.v2.Object as the service sends it."""
    var out = List[UInt8]()
    _str(out, 1, name)
    _str(out, 2, _RESOURCE)
    _int(out, 3, generation)
    _int(out, 6, size)
    _str(out, 27, etag)
    return out^


def _prologue() -> List[UInt8]:
    """The server's SETTINGS and a connection WINDOW_UPDATE, so flow control
    never holds the request: this script cannot react to the client."""
    var out = List[UInt8]()
    var entries = List[SettingsEntry]()
    entries.append(SettingsEntry(SETTINGS_INITIAL_WINDOW_SIZE, UInt32(0x7FFFFFFF)))
    encode_settings_frame(entries^, out)
    encode_window_update_frame(UInt32(0), UInt32(0x7FFFFFFF - 65535), out)
    return out^


def _ok_script(message: List[UInt8]) raises -> List[UInt8]:
    """HEADERS, `message` as one gRPC message in one DATA frame, then
    trailers with `grpc-status: 0`."""
    var out = _prologue()
    var hpack = HpackEncoder(max_table_size=4096)
    var hdrs = List[HpackHeader]()
    hdrs.append(HpackHeader(String(":status"), String("200")))
    hdrs.append(HpackHeader(String("content-type"), String("application/grpc")))
    encode_headers_frame(UInt32(1), hpack.encode_block(hdrs^), end_stream=False, end_headers=True, out=out)
    var body = List[UInt8]()
    body.append(UInt8(0))
    var n = len(message)
    body.append(UInt8((n >> 24) & 0xFF))
    body.append(UInt8((n >> 16) & 0xFF))
    body.append(UInt8((n >> 8) & 0xFF))
    body.append(UInt8(n & 0xFF))
    for i in range(n):
        body.append(message[i])
    encode_data_frame(UInt32(1), body^, end_stream=False, out=out)
    var trailers = List[HpackHeader]()
    trailers.append(HpackHeader(String("grpc-status"), String("0")))
    encode_headers_frame(UInt32(1), hpack.encode_block(trailers^), end_stream=True, end_headers=True, out=out)
    return out^


def _status_script(status: Int) raises -> List[UInt8]:
    """A trailers-only failure: one HEADERS frame with END_STREAM,
    `grpc-status: status` and the server's text, which no error repeats."""
    var out = _prologue()
    var hpack = HpackEncoder(max_table_size=4096)
    var hdrs = List[HpackHeader]()
    hdrs.append(HpackHeader(String(":status"), String("200")))
    hdrs.append(HpackHeader(String("content-type"), String("application/grpc")))
    hdrs.append(HpackHeader(String("grpc-status"), String(status)))
    hdrs.append(HpackHeader(String("grpc-message"), String("no such object")))
    encode_headers_frame(UInt32(1), hpack.encode_block(hdrs^), end_stream=True, end_headers=True, out=out)
    return out^


def _connector(var script: List[UInt8]) -> ScriptedConnector:
    """One h2 connection over TLS (as the connector reports it), one byte per
    read."""
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var s = ScriptedStream.from_read_script_with_capture(script^, capture)
    s.set_negotiated_protocol(NEGOTIATED_HTTP_2)
    s.set_max_read_per_call(1)
    return ScriptedConnector.with_stream_tls(s^)


# =============================================================================
# One GetObject on the caller's runtime.
# =============================================================================


def _backend[
    RT: Runtime
](var script: List[UInt8], var reactor: Reactor[RT.Sink]) raises -> StorageGrpcBackend[
    RT, ScriptedConnector, StaticTokenSource, ManualClock
]:
    """A backend of the caller's runtime `RT` over `script`, driving the
    caller's `reactor`."""
    return StorageGrpcBackend[RT, ScriptedConnector, StaticTokenSource, ManualClock](
        _connector(script^),
        StaticTokenSource(String("tok")),
        ManualClock(5_000_000),
        reactor^,
        HttpClientConfig.defaults(),
    )


def _get_object_maps_the_metadata[RT: Runtime](var reactor: Reactor[RT.Sink]) raises:
    """A GetObject whose reply is an object: the backend returns its key,
    size, generation and etag."""
    var backend = _backend[RT](_ok_script(_object(_KEY, 7, 1234, "CAc=")), reactor^)
    var meta = backend.get_object(_BUCKET, _KEY)
    assert_equal(meta.key, _KEY)
    assert_equal(meta.size, Int64(1234))
    assert_equal(meta.generation, Int64(7))
    assert_equal(meta.etag, "CAc=")


def _get_object_raises_not_found[RT: Runtime](var reactor: Reactor[RT.Sink]) raises:
    """A GetObject the service answers NOT_FOUND raises
    `StoreError[NOT_FOUND]`: the whole message, with no server text."""
    var backend = _backend[RT](_status_script(_NOT_FOUND), reactor^)
    var msg = String("")
    try:
        _ = backend.get_object(_BUCKET, _KEY)
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "StoreError[NOT_FOUND] GetObject gs://acme/logs/a.parquet status=404 grpc_code=5 (NOT_FOUND)",
    )
    assert_true(gcs_store_error_kind_from_message(msg) == GCS_ERR_NOT_FOUND, msg)


def test_get_object_on_the_blocking_runtime() raises:
    """A synchronous caller's runtime."""
    _get_object_maps_the_metadata[_Blocking](_reactor())
    _get_object_raises_not_found[_Blocking](_reactor())


def test_get_object_on_the_per_core_runtime() raises:
    """The engine's runtime."""
    _get_object_maps_the_metadata[_PerCore](_reactor())
    _get_object_raises_not_found[_PerCore](_reactor())


def test_get_object_on_the_work_stealing_runtime() raises:
    """The runtime of a service that shares its host."""
    _get_object_maps_the_metadata[_WorkStealing](_reactor())
    _get_object_raises_not_found[_WorkStealing](_reactor())


def main() raises:
    test_get_object_on_the_blocking_runtime()
    test_get_object_on_the_per_core_runtime()
    test_get_object_on_the_work_stealing_runtime()
    print("all StorageGrpcBackend runtime tests passed (3)")

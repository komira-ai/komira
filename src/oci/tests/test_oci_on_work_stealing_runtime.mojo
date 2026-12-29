# =============================================================================
# test_oci_on_work_stealing_runtime.mojo — the HTTP transport and a pull over
#   it, called from a task on `WorkStealingRuntime`, finish without
#   `NestedRuntimeError`.
# =============================================================================
#
# A library never picks or starts a runtime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"). Each worker of `WorkStealingRuntime` marks its thread as one that
# drives a runtime, and a `BlockingRuntime` built on a marked thread raises
# `NestedRuntimeError`. So a transport that starts a private runtime inside a
# call fails on a worker by name; one that runs on the reactor its caller
# passes in finishes.
#
# Every case runs in a task on a two-worker `WorkStealingRuntime`, checks
# first that its thread carries the mark, and passes the calls a reactor the
# task owns for the one step it runs in. (A task on this runtime is handed no
# per-core `Reactor`, and the HTTP client drives one; the reactor's `Sink` is
# the runtime's, `NoopSink`. The scripted stream never waits, so the reactor
# is never polled.)
#
#   (1) `send` of a bodiless GET returns the body whole;
#   (2) `send` of a PUT with a body returns the answer's status and
#       `Location`;
#   (3) `fetch_into` hands a 2xx body larger than one piece to the receiver
#       whole, and the file holds it;
#   (4) `fetch_into` of a non-2xx answer returns its status and body, and the
#       receiver gets nothing;
#   (5) `OciPuller.fetch_blob` over the HTTP transport refuses a body that
#       does not hash to its digest, by the digest's words, and keeps nothing.
#
# The connector is http_core's `ScriptedConnector`: an in-process stream that
# replays the server's bytes, opens no socket and looks no name up.
# =============================================================================

from std.os.path import isfile
from std.sys.info import CompilationTarget
from std.pathlib import Path
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_false, assert_raises, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import WorkStealingConfig, WorkStealingRuntime
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import OUTCOME_DONE, StealableTask, TaskStep
from http_core.codec.types import HTTP_METHOD_GET, HTTP_METHOD_PUT
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

from oci.oci_auth import OciAuth
from oci.oci_blob_receiver import BLOB_PARTIAL_SUFFIX, OciBlobReceiver
from oci.oci_digest import digest_of_bytes
from oci.oci_pull import OciPuller
from oci.oci_pull_manifest import MEDIA_TYPE_OCI_LAYER_TAR_GZIP, OciBlobDescriptor
from oci.oci_transport import OCI_BLOB_PIECE_BYTES, HttpOciTransport, OciRequest

comptime _HOST: String = "registry.example.com"
comptime _REPO: String = "team/app"

comptime _SEND_GET: Int = 1
comptime _SEND_PUT: Int = 2
comptime _FETCH_2XX: Int = 3
comptime _FETCH_404: Int = 4
comptime _PULL_SUBSTITUTED: Int = 5


def _layer_bytes(seed: Int) -> List[UInt8]:
    """A body one piece and a half long, so it crosses a piece boundary."""
    var out = List[UInt8]()
    for i in range(OCI_BLOB_PIECE_BYTES + OCI_BLOB_PIECE_BYTES // 2):
        out.append(UInt8((i * 7 + seed) % 251))
    return out^


def _reply(status_line: String, var body: List[UInt8]) -> ScriptedConnector:
    var head = (
        String("HTTP/1.1 ") + status_line + String("\r\nContent-Length: ")
        + String(len(body))
        + String("\r\nDocker-Content-Digest: ") + digest_of_bytes(Span(body))
        + String("\r\n\r\n")
    )
    var script = List[UInt8]()
    var raw = head.as_bytes()
    for i in range(len(raw)):
        script.append(raw[i])
    for i in range(len(body)):
        script.append(body[i])
    var stream = ScriptedStream.from_read_script(script^)
    stream.set_max_read_per_call(1000)
    return ScriptedConnector.with_stream_tls(stream^)


def _serves_layer(host: String) -> ScriptedConnector:
    return _reply(String("200 OK"), _layer_bytes(1))


def _serves_other_bytes(host: String) -> ScriptedConnector:
    return _reply(String("200 OK"), _layer_bytes(2))


def _serves_not_found(host: String) -> ScriptedConnector:
    var body = List[UInt8]()
    var raw = String("not here!").as_bytes()
    for i in range(len(raw)):
        body.append(raw[i])
    return _reply(String("404 Not Found"), body^)


def _serves_created(host: String) -> ScriptedConnector:
    var head = String(
        "HTTP/1.1 201 Created\r\nLocation: /v2/team/app/blobs/x\r\nContent-Length: 0\r\n\r\n"
    )
    var script = List[UInt8]()
    var raw = head.as_bytes()
    for i in range(len(raw)):
        script.append(raw[i])
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(script^))


def _descriptor(data: List[UInt8]) -> OciBlobDescriptor:
    return OciBlobDescriptor(
        String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), digest_of_bytes(Span(data)), len(data)
    )


def _get(digest: String) -> OciRequest:
    return OciRequest(
        HTTP_METHOD_GET, String(_HOST), String("/v2/") + _REPO + String("/blobs/") + digest
    )


def _task_reactor() raises -> Reactor[NoopSink]:
    """A reactor of the host's backend, owned by the task that builds it."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _run_case(kind: Int, path: String) raises:
    """One case, on the calling thread (a worker of the runtime)."""
    assert_true(thread_drives_runtime(), "the case runs on a marked worker thread")
    var reactor = _task_reactor()
    var data = _layer_bytes(1)
    if kind == _SEND_GET:
        var reader = HttpOciTransport[ScriptedConnector](_serves_layer)
        var got = reader.send[_WS](_get(digest_of_bytes(Span(data))), reactor)
        assert_equal(got.status, 200)
        assert_true(got.body == data, "a bodiless GET returns the body whole")
    elif kind == _SEND_PUT:
        var writer = HttpOciTransport[ScriptedConnector](_serves_created)
        var put = OciRequest(
            HTTP_METHOD_PUT, String(_HOST), String("/v2/team/app/blobs/uploads/s?digest=x")
        )
        put.with_body(_layer_bytes(3))
        var answer = writer.send[_WS](put^, reactor)
        assert_equal(answer.status, 201)
        assert_equal(answer.header(String("location")), String("/v2/team/app/blobs/x"))
    elif kind == _FETCH_2XX:
        var transport = HttpOciTransport[ScriptedConnector](_serves_layer)
        var receiver = OciBlobReceiver(_descriptor(data), path.copy())
        var response = transport.fetch_into[_WS](
            _get(digest_of_bytes(Span(data))), receiver, reactor
        )
        assert_equal(response.status, 200)
        assert_equal(len(response.body), 0, "the body went to the receiver, not the response")
        assert_equal(receiver.received_bytes(), len(data), "every byte reached the receiver")
        receiver.finish()
        assert_true(Path(path).read_bytes() == data, "the file holds the body")
    elif kind == _FETCH_404:
        var transport = HttpOciTransport[ScriptedConnector](_serves_not_found)
        var receiver = OciBlobReceiver(_descriptor(data), path.copy())
        var response = transport.fetch_into[_WS](
            _get(digest_of_bytes(Span(data))), receiver, reactor
        )
        assert_equal(response.status, 404)
        assert_equal(String(unsafe_from_utf8=Span(response.body)), String("not here!"))
        assert_equal(receiver.received_bytes(), 0, "an error body is not the blob")
        receiver.abandon()
    else:
        var puller = OciPuller[HttpOciTransport[ScriptedConnector]](
            HttpOciTransport[ScriptedConnector](_serves_other_bytes),
            String(_HOST),
            String(_REPO),
            OciAuth.none(),
        )
        with assert_raises(
            contains=String("was served as bytes that hash to ")
            + digest_of_bytes(Span(_layer_bytes(2)))
        ):
            puller.fetch_blob[_WS](_descriptor(data), path, reactor)


struct _OciCall(StealableTask):
    """A task that runs one case in its one step: DONE with the case's number,
    or ERR with what the case raised."""

    comptime Output = Int

    var kind: Int
    var path: String

    def __init__(out self, kind: Int, var path: String):
        self.kind = kind
        self.path = path^

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        try:
            _run_case(self.kind, self.path)
        except e:
            return TaskStep[Int].error(String(e))
        return TaskStep[Int].done(self.kind)


# The runtime the cases run on: the `RT` of every call they make.
comptime _WS = WorkStealingRuntime[_OciCall]


def _runtime() raises -> _WS:
    return _WS(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=8,
            worker_threads=Optional[Int](2),
        )
    )


def _on_a_worker(kind: Int, path: String) raises:
    """Run case `kind` in a task on the runtime; it finishes DONE."""
    var rt = _runtime()
    var outcome = rt.spawn(_OciCall(kind, path.copy()))^.join()
    assert_equal(outcome.message(), String(""), "the task raised nothing")
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), kind)
    _ = rt^


def test_send_of_a_get_from_a_work_stealing_task_returns_the_body() raises:
    _on_a_worker(_SEND_GET, String(""))
    print("  test_send_of_a_get_from_a_work_stealing_task_returns_the_body: PASS")


def test_send_of_a_put_from_a_work_stealing_task_returns_the_answer() raises:
    _on_a_worker(_SEND_PUT, String(""))
    print("  test_send_of_a_put_from_a_work_stealing_task_returns_the_answer: PASS")


def test_fetch_into_from_a_work_stealing_task_hands_the_body_over() raises:
    var path = mkdtemp() + String("/layer")
    _on_a_worker(_FETCH_2XX, path)
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_fetch_into_from_a_work_stealing_task_hands_the_body_over: PASS")


def test_fetch_into_of_an_error_from_a_work_stealing_task_keeps_its_body() raises:
    var path = mkdtemp() + String("/layer")
    _on_a_worker(_FETCH_404, path)
    assert_false(isfile(path), "nothing is kept")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_fetch_into_of_an_error_from_a_work_stealing_task_keeps_its_body: PASS")


def test_pull_from_a_work_stealing_task_refuses_a_substituted_body() raises:
    var path = mkdtemp() + String("/layer")
    _on_a_worker(_PULL_SUBSTITUTED, path)
    assert_false(isfile(path), "nothing is at the path")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_pull_from_a_work_stealing_task_refuses_a_substituted_body: PASS")


def main() raises:
    test_send_of_a_get_from_a_work_stealing_task_returns_the_body()
    test_send_of_a_put_from_a_work_stealing_task_returns_the_answer()
    test_fetch_into_from_a_work_stealing_task_hands_the_body_over()
    test_fetch_into_of_an_error_from_a_work_stealing_task_keeps_its_body()
    test_pull_from_a_work_stealing_task_refuses_a_substituted_body()
    print("test_oci_on_work_stealing_runtime: ALL PASS")

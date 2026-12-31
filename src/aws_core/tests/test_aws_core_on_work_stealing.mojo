# =============================================================================
# test_aws_core_on_work_stealing.mojo — aws_core's sends and a credential
# refresh from tasks on WorkStealingRuntime
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. A library that started a private runtime for
# its own I/O would fail by that name when a service calls it from a task.
#
# Each task here makes one aws_core call in one step, on a worker, through
# the forms that take the caller's runtime `RT` and its reactor:
#
#   * a signed send (`send_sigv4_signed_request[RT]`), over a connector
#     factory, as a generated client's `send` makes it;
#   * an unsigned send (`send_unsigned_request[RT]`);
#   * a streamed GET (`send_sigv4_signed_streaming_request[RT]`, then
#     `AwsStreamingTransport.next_piece[RT]` until the body ends);
#   * a credential refresh (`SharedCredsSource.credentials[RT]` over the
#     default chain, which asks the container endpoint through
#     `SchemeSplitCredentialTransport` and `AwsConnectorTransport`);
#   * a send whose dial is refused (`AwsConnectorTransport.send[RT]`),
#     which must end with the client's own error;
#   * the signed send WITHOUT a reactor, which still starts a runtime of its
#     own: on a worker it must fail at once by the name `NestedRuntimeError`,
#     not be retried as a transport failure.
#
# Each transport sends over a http_core `ScriptedConnector` (canned HTTP/1.1
# answers, no socket), built in the step, on the worker. The task finishes
# DONE with what the call returned, and says whether its thread was marked,
# so a pass is a call made on a worker and not on the thread that spawned it.
#
# The reactor. http_client sends on a `Reactor[RT.Sink]`, and a task holds
# no `Reactor` between steps (the `StealableTask` rule), so each step makes
# one of its own for the call: a BACKEND_MOCK reactor, which opens no
# descriptor, since a ScriptedConnector has no socket to wait on. `RT` is
# the runtime the task runs on, `WorkStealingRuntime`, whose `Sink` is
# `NoopSink`.
#
# No clock and no sleep: each test joins its tasks. Every answer is a 200,
# so no send is retried and the retry loop never sleeps.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.nested_runtime import (
    NESTED_RUNTIME_MESSAGE,
    thread_drives_runtime,
)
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
from aws_core import (
    AwsConnectorTransport,
    AwsCredential,
    AwsCredentialParams,
    AwsEndpoint,
    AwsPayloadSigning,
    AwsRetryQuota,
    AwsStreamingTransport,
    CredentialHttpRequest,
    DefaultChainCredsSource,
    FixedClock,
    Header,
    MapEnv,
    MapFiles,
    SchemeSplitCredentialTransport,
    SharedCredsSource,
    send_sigv4_signed_request,
    send_sigv4_signed_streaming_request,
    send_unsigned_request,
)
from containers.slab import Slab
from http_client.body import EmptyBody
from http_client.body_pieces import BodyPieceWindow
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime _SIGNED: Int = 0  # send_sigv4_signed_request[RT]
comptime _UNSIGNED: Int = 1  # send_unsigned_request[RT]
comptime _STREAMED: Int = 2  # send_sigv4_signed_streaming_request[RT]
comptime _CREDENTIALS: Int = 3  # SharedCredsSource.credentials[RT]
comptime _REFUSED: Int = 4  # AwsConnectorTransport.send[RT], dial refused
comptime _WITHOUT_REACTOR: Int = 5  # send_sigv4_signed_request, no reactor

# 2026-09-19T12:00:00Z
comptime _NOW = 1789819200

comptime _CONTAINER_BODY = (
    '{"AccessKeyId":"ASIAFROMWORKER","SecretAccessKey":"FAKEsecret",'
    + '"Token":"FAKE-TOKEN","Expiration":"2026-09-19T13:00:00Z"}'
)

comptime _Conn = AwsConnectorTransport[ScriptedConnector]
comptime _Chain = DefaultChainCredsSource[
    MapEnv,
    MapFiles,
    SchemeSplitCredentialTransport[_Conn, _Conn],
    FixedClock,
]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(body: String) -> ScriptedStream:
    """A 200 answer carrying `body`, closing the connection after it."""
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 200 OK\r\nContent-Length: ")
            + String(body.byte_length())
            + "\r\nConnection: close\r\n\r\n"
            + body
        )
    )


def _mk_ok() raises -> ScriptedConnector:
    """The connector factory of the sends: one dial, answered 200 "ok"."""
    return ScriptedConnector.with_stream(_answer(String("ok")))


def _cred() -> AwsCredential:
    return AwsCredential(
        String("AKIDEXAMPLE"),
        String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
        String(""),
    )


def _endpoint() raises -> AwsEndpoint:
    return AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("s3"))


def _signed(mut reactor: Reactor[NoopSink]) raises -> String:
    var quota = AwsRetryQuota()
    var res = send_sigv4_signed_request[_Rt](
        _mk_ok,
        HttpClientConfig.defaults(),
        quota,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        reactor,
    )
    return String(res.status) + " " + String(unsafe_from_utf8=Span(res.body))


def _unsigned(mut reactor: Reactor[NoopSink]) raises -> String:
    var quota = AwsRetryQuota()
    var res = send_unsigned_request[_Rt](
        _mk_ok,
        HttpClientConfig.defaults(),
        quota,
        String("GET"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        reactor,
    )
    return String(res.status) + " " + String(unsafe_from_utf8=Span(res.body))


def _streamed(mut reactor: Reactor[NoopSink]) raises -> String:
    """A streamed GET of a 2,500-byte object, read in pieces of at most
    1,000 bytes: the status, then each piece's size."""
    var body = String()
    for _ in range(2500):
        body += "x"
    var transport = AwsStreamingTransport[ScriptedConnector](
        HttpClientConfig.defaults(), ScriptedConnector.with_stream(_answer(body))
    )
    var clock = FixedClock(_NOW)
    var resp = send_sigv4_signed_streaming_request[_Rt](
        transport,
        clock,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        EmptyBody.new(),
        List[Header](),
        AwsPayloadSigning.hashed(),
        reactor,
    )
    var out = String(resp.status)
    var window = BodyPieceWindow(pieces=2, piece_bytes=1000)
    while True:
        var got = transport.next_piece[_Rt](resp, window, reactor)
        if not got:
            break
        var piece = got.take()
        out += " " + String(len(piece))
        window.give_back(piece^)
    return out^


def _credentials(mut reactor: Reactor[NoopSink]) raises -> String:
    """The access key id the default chain finds at the container endpoint,
    asked through the shared source."""
    var env = MapEnv()
    env.set("HOME", "/home/u")
    env.set("AWS_CONTAINER_CREDENTIALS_RELATIVE_URI", "/v2/credentials/example")
    var plain = _Conn(
        HttpClientConfig.defaults(),
        ScriptedConnector.with_stream(_answer(String(_CONTAINER_BODY))),
    )
    # The container endpoint is plain http: the TLS side is never dialled.
    var tls = _Conn(HttpClientConfig.defaults(), ScriptedConnector())
    var source = SharedCredsSource[_Chain](
        _Chain(
            AwsCredentialParams(),
            env^,
            MapFiles(),
            SchemeSplitCredentialTransport[_Conn, _Conn](plain^, tls^),
            FixedClock(_NOW),
        )
    )
    return source.credentials[_Rt](reactor).access_key_id


def _refused(mut reactor: Reactor[NoopSink]) raises -> String:
    """A send whose one dial is refused (ECONNREFUSED): it raises."""
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    var transport = _Conn(HttpClientConfig.defaults(), c^)
    var req = CredentialHttpRequest(
        String("GET"), String("http"), String("127.0.0.1"), 9000, String("/k")
    )
    var res = transport.send[_Rt](req, reactor)
    return String(res.status)


def _without_reactor() raises -> String:
    """The signed send without a reactor, which builds a runtime of its
    own."""
    var quota = AwsRetryQuota()
    var res = send_sigv4_signed_request[ScriptedConnector](
        _mk_ok,
        HttpClientConfig.defaults(),
        quota,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
    )
    return String(res.status)


def _call(kind: Int) raises -> String:
    """The aws_core call of `kind`, made on a reactor of the step's own,
    and what it returned."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    if kind == _SIGNED:
        return _signed(reactor)
    if kind == _UNSIGNED:
        return _unsigned(reactor)
    if kind == _STREAMED:
        return _streamed(reactor)
    if kind == _CREDENTIALS:
        return _credentials(reactor)
    if kind == _WITHOUT_REACTOR:
        return _without_reactor()
    return _refused(reactor)


struct _AwsCall(StealableTask):
    """A task whose one step makes the aws_core call of `kind`. It finishes
    DONE with "marked " or "unmarked " (whether its thread drives a
    runtime), then what the call returned; ERR with the call's message."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var mark = String("marked ") if thread_drives_runtime() else String(
            "unmarked "
        )
        try:
            return TaskStep[String].done(mark + _call(self.kind))
        except e:
            return TaskStep[String].error(String(e))


comptime _Rt = WorkStealingRuntime[_AwsCall]
"""The runtime the tasks run on, and the `RT` of each aws_core call."""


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


def _join_done(var handle: WorkStealingJoinHandle[_AwsCall]) raises -> String:
    """Join a task that must finish DONE; its value. A task that ended ERR
    fails here with its message, so a NestedRuntimeError is named."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(
            String("the task did not finish DONE: ") + outcome.message()
        )
    return outcome.take_value()


def test_signed_sends_from_work_stealing_tasks_need_no_runtime_of_their_own() raises:
    """Every task of a batch larger than the worker count makes a signed
    send, and each got the server's 200 "ok" on a marked worker thread. The
    spawning thread is not marked."""
    var rt = _runtime(3, 16)
    var handles = Slab[WorkStealingJoinHandle[_AwsCall]]()
    for _ in range(9):
        handles.append(rt.spawn(_AwsCall(_SIGNED)))
    for _ in range(len(handles)):
        var last = handles.pop()
        assert_equal(_join_done(last.take()), "marked 200 ok")
    assert_false(thread_drives_runtime())
    _ = rt^


def test_an_unsigned_send_from_a_work_stealing_task_needs_no_runtime_of_its_own() raises:
    """A task's unsigned send gets the server's 200 "ok" on a marked worker
    thread."""
    var rt = _runtime(2, 4)
    assert_equal(_join_done(rt.spawn(_AwsCall(_UNSIGNED))), "marked 200 ok")
    _ = rt^


def test_a_streamed_get_from_a_work_stealing_task_reads_every_piece() raises:
    """A task's streamed GET gets the 200 and the whole 2,500-byte body in
    pieces of 1,000, 1,000 and 500 bytes, on a marked worker thread."""
    var rt = _runtime(2, 4)
    assert_equal(
        _join_done(rt.spawn(_AwsCall(_STREAMED))), "marked 200 1000 1000 500"
    )
    _ = rt^


def test_a_credential_refresh_from_a_work_stealing_task_needs_no_runtime_of_its_own() raises:
    """A task asks the shared default chain for a credential, which it finds
    at the container endpoint, and gets that endpoint's access key id on a
    marked worker thread."""
    var rt = _runtime(2, 4)
    assert_equal(
        _join_done(rt.spawn(_AwsCall(_CREDENTIALS))), "marked ASIAFROMWORKER"
    )
    _ = rt^


def test_a_refused_dial_from_a_work_stealing_task_ends_with_its_own_error() raises:
    """A send from a task whose dial is refused ends ERR with the client's
    connect error, and not with a runtime the call started."""
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_AwsCall(_REFUSED))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_true(msg.startswith(String("HttpError[CONNECT_FAILED]")), msg)
    assert_false("NestedRuntimeError" in msg, msg)
    _ = rt^


def test_a_send_without_a_reactor_on_a_worker_fails_by_name_at_once() raises:
    """The signed send without a reactor, from a task, ends ERR with exactly
    the `NestedRuntimeError` its runtime's build raises, not with "the AWS
    request got no response" after retries."""
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_AwsCall(_WITHOUT_REACTOR))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    assert_equal(
        outcome.message(),
        String("NestedRuntimeError: BlockingRuntime: ") + NESTED_RUNTIME_MESSAGE,
    )
    _ = rt^


def main() raises:
    test_signed_sends_from_work_stealing_tasks_need_no_runtime_of_their_own()
    test_an_unsigned_send_from_a_work_stealing_task_needs_no_runtime_of_its_own()
    test_a_streamed_get_from_a_work_stealing_task_reads_every_piece()
    test_a_credential_refresh_from_a_work_stealing_task_needs_no_runtime_of_its_own()
    test_a_refused_dial_from_a_work_stealing_task_ends_with_its_own_error()
    test_a_send_without_a_reactor_on_a_worker_fails_by_name_at_once()
    print("PASS aws_core calls on WorkStealingRuntime")

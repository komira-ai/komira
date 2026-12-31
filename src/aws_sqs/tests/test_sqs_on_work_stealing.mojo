# =============================================================================
# test_sqs_on_work_stealing.mojo — the generated SQS client's operations from
# tasks on WorkStealingRuntime
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. A generated client whose operation started a
# private runtime for its send would fail by that name when a service calls
# it from a task.
#
# Each task here makes one call of the generated `SQSClient` in one step, on
# a worker, passing the caller's runtime `RT` and a reactor:
#
#   * `get_queue_url[RT]`, the operation, which signs with the client's
#     credential source and sends through the client's connector factory;
#   * `send_message_with[RT]`, the operation over the caller's transport,
#     signing clock, retry loop and budget, answered with a 500 and then a
#     200, so the retry is made on the same reactor;
#   * `get_queue_url[RT]` for a queue that does not exist, which must end
#     with the client's own error naming the query code, and not with a
#     runtime the call started.
#
# Each client sends over a http_core `ScriptedConnector` (canned HTTP/1.1
# answers, no socket), built in the step, on the worker. A task finishes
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
# No wall clock and no real sleep: each test joins its tasks, and the one
# retry sleeps on a `RecordingSleeper`.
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
from aws_core import (
    AwsClock,
    AwsConnectorTransport,
    AwsCredential,
    AwsRetryQuota,
    StaticCredsSource,
    aws_standard_retry_policy,
)
from aws_sqs.aws_sqs import (
    SQSClient,
    SQSEndpointConfig,
    SQSGetQueueUrlRequest,
    SQSSendMessageRequest,
    parse_send_message_response,
)
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock, RecordingSleeper, RetryLoop, SplitMix64Rng


comptime _FOUND: Int = 0  # get_queue_url[RT], answered
comptime _SEND_WITH: Int = 1  # send_message_with[RT], a 500 then a 200
comptime _MISSING: Int = 2  # get_queue_url[RT], the queue does not exist

comptime _QUEUE = "http://127.0.0.1:9324/000000000000/jobs"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: Int, reason: String, body: String, headers: String) -> String:
    return (
        String("HTTP/1.1 ")
        + String(status)
        + " "
        + reason
        + "\r\nContent-Type: application/x-amz-json-1.0\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n"
        + headers
        + "\r\n"
        + body
    )


def _mk_found() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        ScriptedStream.from_read_script(
            _bytes(_answer(200, "OK", '{"QueueUrl":"' + String(_QUEUE) + '"}', ""))
        )
    )


def _mk_missing() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        ScriptedStream.from_read_script(
            _bytes(
                _answer(
                    400,
                    "Bad Request",
                    '{"__type":"com.amazonaws.sqs#QueueDoesNotExist",'
                    '"message":"The specified queue does not exist."}',
                    "x-amzn-query-error: AWS.SimpleQueueService.NonExistentQueue;Sender\r\n",
                )
            )
        )
    )


def _500_then_sent() raises -> ScriptedConnector:
    """Two dials: a 500, then the SendMessage answer."""
    var c = ScriptedConnector.with_stream(
        ScriptedStream.from_read_script(
            _bytes(_answer(500, "Internal Server Error", '{"__type":"InternalError"}', ""))
        )
    )
    c.arm_next(
        ScriptedStream.from_read_script(
            _bytes(
                _answer(
                    200,
                    "OK",
                    '{"MD5OfMessageBody":"5d41402abc4b2a76b9719d911017c592",'
                    '"MessageId":"0f8c8a3e-0000-4000-8000-000000000005"}',
                    "",
                )
            )
        )
    )
    return c^


def _client[C: Connector](
    mk: def () raises thin -> C,
) raises -> SQSClient[C, StaticCredsSource]:
    var config = SQSEndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:9324"))
    return SQSClient[C, StaticCredsSource](
        mk,
        HttpClientConfig.defaults(),
        StaticCredsSource(
            AwsCredential(
                String("AKIDEXAMPLE"),
                String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
                String(""),
            )
        ),
        String("us-east-1"),
        config^,
    )


struct _Clock(AwsClock, Movable):
    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int:
        return 1_790_000_000


def _found(mut reactor: Reactor[NoopSink]) raises -> String:
    var client = _client(_mk_found)
    var out = client.get_queue_url[_Rt](SQSGetQueueUrlRequest(String("jobs")), reactor)
    return out.queue_url.value()


def _send_with(mut reactor: Reactor[NoopSink]) raises -> String:
    var transport = AwsConnectorTransport[ScriptedConnector](_500_then_sent())
    var clock = _Clock()
    var loop = RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng](
        aws_standard_retry_policy(), ManualClock(), RecordingSleeper(), SplitMix64Rng(7)
    )
    var quota = AwsRetryQuota()
    var client = _client(_mk_found)
    var res = client.send_message_with[_Rt](
        SQSSendMessageRequest(String(_QUEUE), String("hello")),
        transport,
        clock,
        loop,
        quota,
        reactor,
    )
    var status = res.status
    var out = parse_send_message_response(res^.into_response())
    return String(status) + " " + out.message_id.value()


def _missing(mut reactor: Reactor[NoopSink]) raises -> String:
    var client = _client(_mk_missing)
    var out = client.get_queue_url[_Rt](SQSGetQueueUrlRequest(String("gone")), reactor)
    return out.queue_url.value()


def _call(kind: Int) raises -> String:
    """The client call of `kind`, made on a reactor of the step's own, and
    what it returned."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    if kind == _FOUND:
        return _found(reactor)
    if kind == _SEND_WITH:
        return _send_with(reactor)
    return _missing(reactor)


struct _SqsCall(StealableTask):
    """A task whose one step makes the client call of `kind`. It finishes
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


comptime _Rt = WorkStealingRuntime[_SqsCall]
"""The runtime the tasks run on, and the `RT` of each client call."""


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


def _join_done(var handle: WorkStealingJoinHandle[_SqsCall]) raises -> String:
    """Join a task that must finish DONE; its value. A task that ended ERR
    fails here with its message, so a NestedRuntimeError is named."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(
            String("the task did not finish DONE: ") + outcome.message()
        )
    return outcome.take_value()


def test_an_operation_from_work_stealing_tasks_needs_no_runtime_of_its_own() raises:
    """Three tasks on two workers each call `get_queue_url`, and each got the
    queue's URL on a marked worker thread. The spawning thread is not
    marked."""
    var rt = _runtime(2, 8)
    var a = rt.spawn(_SqsCall(_FOUND))
    var b = rt.spawn(_SqsCall(_FOUND))
    var c = rt.spawn(_SqsCall(_FOUND))
    assert_equal(_join_done(a^), String("marked ") + _QUEUE)
    assert_equal(_join_done(b^), String("marked ") + _QUEUE)
    assert_equal(_join_done(c^), String("marked ") + _QUEUE)
    assert_false(thread_drives_runtime())
    _ = rt^


def test_an_operation_over_its_seams_retries_on_the_tasks_reactor() raises:
    """A task's `send_message_with` gets a 500, is retried on the same
    reactor and transport, and returns the 200 whose message id the
    generated parser reads, on a marked worker thread."""
    var rt = _runtime(2, 4)
    assert_equal(
        _join_done(rt.spawn(_SqsCall(_SEND_WITH))),
        "marked 200 0f8c8a3e-0000-4000-8000-000000000005",
    )
    _ = rt^


def test_an_error_answer_from_a_task_is_the_clients_named_error() raises:
    """A task's `get_queue_url` for a missing queue ends ERR with the
    client's error naming the operation, the status and the query code, and
    not with a runtime the call started."""
    var rt = _runtime(2, 4)
    var outcome = rt.spawn(_SqsCall(_MISSING))^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_equal(
        msg,
        "SQS.GetQueueUrl failed: HTTP 400 AWS.SimpleQueueService.NonExistentQueue"
        " The specified queue does not exist.",
    )
    assert_true("NestedRuntimeError" not in msg, msg)
    _ = rt^


def main() raises:
    test_an_operation_from_work_stealing_tasks_needs_no_runtime_of_its_own()
    test_an_operation_over_its_seams_retries_on_the_tasks_reactor()
    test_an_error_answer_from_a_task_is_the_clients_named_error()
    print("PASS the generated SQS client on WorkStealingRuntime")

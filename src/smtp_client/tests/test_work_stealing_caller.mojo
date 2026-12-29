# A send from a task of WorkStealingRuntime. The runtime's worker threads
# carry the "drives a runtime" mark (async_rt/runtime/nested_runtime.mojo), so
# a library that starts a runtime of its own inside the call fails there with
# NestedRuntimeError (docs/design/work_stealing_runtime.md, "A library never
# picks or starts a runtime"). The client takes its runtime from its caller.
#
# Each task sends one message over a ScriptedStream in one step and finishes
# with what the client wrote, or with what the server's refusal said. The
# task is the caller: it makes the reactor the client runs on for the length
# of the step (a task holds no reactor between steps), and names the runtime
# it runs on as the session's RT. The scripted stream has no descriptor, so
# no wait parks on the reactor: it is the mock backend.
#
# What each case catches:
# - test_send_from_a_task_finishes_without_nested_runtime_error: a session or
#   a send that starts a runtime of its own (the task ends with
#   NestedRuntimeError's message instead of the bytes); a step that did not
#   run on a marked worker (the task ends with an error naming that), so the
#   case cannot pass on an unmarked thread.
# - test_refused_send_from_a_task_returns_the_refusal: a refusal at the
#   greeting comes back to the task as a SendResult, stage and code, and not
#   as a raised error.

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false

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
    StealableTask,
    TaskStep,
)
from containers.slab import Slab
from http_core.transport.scripted import ScriptedStream
from smtp_client import (
    NoWaitHook,
    SmtpClientConfig,
    SmtpSecurity,
    SmtpSession,
    send_via_session,
)

comptime _ACCEPTS = (
    "220 mail.test ready\r\n250 mail.test\r\n250 ok\r\n250 ok\r\n"
    "354 go ahead\r\n250 2.0.0 queued as Q1\r\n221 bye\r\n"
)
comptime _REFUSES = "554 5.7.1 no service here\r\n"
comptime _WIRE = (
    "EHLO client.test\r\nMAIL FROM:<ann@example.com>\r\n"
    "RCPT TO:<bob@example.org>\r\nDATA\r\nSubject: t\r\n\r\nhi\r\n.\r\n"
    "QUIT\r\n"
)
comptime _TASKS: Int = 6


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(s.as_bytes())
    return out^


def _send(script: String) raises -> String:
    """Send one message over a scripted server that says `script`, on the
    calling thread and on a reactor made here, as a task of
    `WorkStealingRuntime[_SendTask]`. Returns what the client wrote when the message was
    accepted, else `<stage> <code>` of the result."""
    var wire = ArcPointer[List[UInt8]](List[UInt8]())
    var stream = ScriptedStream.from_read_script_with_capture(
        _bytes(script), wire
    )
    # One byte per read, as a server that answers each command in turn: the
    # client never pipelines, and refuses a reply that is already buffered
    # when it is about to write the next command.
    stream.set_max_read_per_call(1)
    var config = SmtpClientConfig(
        String("mail.test"),
        UInt16(25),
        SmtpSecurity.plaintext(),
        String("client.test"),
    )
    var reactor = Reactor[NoopSink](
        NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
    )
    var session = SmtpSession[
        ScriptedStream, NoWaitHook, WorkStealingRuntime[_SendTask]
    ].new(stream^, NoWaitHook(), config)
    var recipients = List[String]()
    recipients.append(String("bob@example.org"))
    var message = _bytes(String("Subject: t\r\n\r\nhi\r\n"))
    var result = send_via_session(
        session^,
        reactor,
        config,
        None,
        String("ann@example.com"),
        recipients,
        Span(message),
    )
    if not result.is_accepted():
        return result.stage + " " + String(result.code)
    # SAFETY: every byte the client wrote here is ASCII.
    return String(unsafe_from_utf8=Span(wire[]))


struct _SendTask(StealableTask):
    """A task that sends one message in its one step."""

    comptime Output = String

    var script: String

    def __init__(out self, script: String):
        self.script = script

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        if not thread_drives_runtime():
            return TaskStep[String].error(
                String("the step ran on a thread that drives no runtime")
            )
        try:
            return TaskStep[String].done(_send(self.script))
        except e:
            return TaskStep[String].error(String(e))


def _runtime() raises -> WorkStealingRuntime[_SendTask]:
    return WorkStealingRuntime[_SendTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=_TASKS,
            worker_threads=Optional[Int](2),
        )
    )


def _pop(
    mut handles: Slab[WorkStealingJoinHandle[_SendTask]],
) -> WorkStealingJoinHandle[_SendTask]:
    """The last handle of `handles`, taken out; the caller loops `len` times."""
    var last = handles.pop()
    return last.take()


def _join(var handle: WorkStealingJoinHandle[_SendTask]) raises -> String:
    """Join a task that must finish with a value, and return it; a task that
    ended otherwise fails the test with its message."""
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    return outcome.take_value()


def test_send_from_a_task_finishes_without_nested_runtime_error() raises:
    """Tasks on the workers of WorkStealingRuntime each send a message: each
    finishes with exactly the bytes of the conversation, and the thread that
    spawns and joins is not marked."""
    var rt = _runtime()
    var handles = Slab[WorkStealingJoinHandle[_SendTask]]()
    for _ in range(_TASKS):
        handles.append(rt.spawn(_SendTask(String(_ACCEPTS))))
    for _ in range(len(handles)):
        assert_equal(_join(_pop(handles)), String(_WIRE))
    assert_false(thread_drives_runtime())
    _ = rt^


def test_refused_send_from_a_task_returns_the_refusal() raises:
    """A server that refuses at the greeting: the task finishes with the
    result's stage and code."""
    var rt = _runtime()
    var handle = rt.spawn(_SendTask(String(_REFUSES)))
    assert_equal(_join(handle^), String("greeting 554"))
    _ = rt^


def main() raises:
    test_send_from_a_task_finishes_without_nested_runtime_error()
    test_refused_send_from_a_task_returns_the_refusal()
    print("PASS smtp_client work-stealing caller")

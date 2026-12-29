# =============================================================================
# tests/test_conjur_on_work_stealing.mojo: `ConjurSecretStore` called from a
#   task on `WorkStealingRuntime`. No socket, no DNS, no real appliance.
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks itself as a thread
# that drives a runtime, and building a `BlockingRuntime` on it raises
# `NestedRuntimeError`. A store that starts its own runtime inside `resolve`
# fails there; a store that drives the reactor its caller passes in does not.
#
# The task resolves through `LiveConjurAuthSource`, so both requests the
# package sends (the authn POST and the variable GET) run on the worker. The
# scripted connector answers at once and never waits for readiness, so the
# step hands the store a reactor of the mock backend, which holds no
# descriptor (as http_client's scripted tests do); the runtime named is the
# one the task runs on.
# =============================================================================

from std.testing import assert_equal, assert_false

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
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

from http_core.transport.scripted import ScriptedConnector, ScriptedStream

from secret_store.secret_value import SecretValue

from secrets_conjur.conjur_auth_source import LiveConjurAuthSource
from secrets_conjur.conjur_secret_store import ConjurSecretStore


comptime _SECRET: String = "s3cr3t-on-a-worker"
comptime _TOKEN: String = "dG9rZW4tb24tYS13b3JrZXI="
comptime _REF: String = "myorg/app/db/password"


def _answer(body: String) -> ScriptedConnector:
    var reply = (
        String("HTTP/1.1 200 OK\r\nContent-Length: ")
        + String(body.byte_length())
        + String("\r\nContent-Type: text/plain\r\n\r\n")
        + body
    )
    var script = List[UInt8]()
    script.extend(Span(reply.as_bytes()))
    return ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script(script^)
    )


def _authn_answer() -> ScriptedConnector:
    return _answer(String(_TOKEN))


def _read_answer() -> ScriptedConnector:
    return _answer(String(_SECRET))


comptime _Store = ConjurSecretStore[
    ScriptedConnector, LiveConjurAuthSource[ScriptedConnector]
]


def _store() -> _Store:
    var auth = LiveConjurAuthSource[ScriptedConnector](
        _authn_answer,
        String("127.0.0.1"),
        UInt16(443),
        String("myorg"),
        String("host%2Fmy-app"),
        String("an-api-key"),
    )
    return _Store(_read_answer, auth^, String("127.0.0.1"))


struct _Resolve(StealableTask):
    """A task whose one step resolves `_REF` on the worker that runs it. It
    fails with "not on a marked worker" if that thread is not one that
    drives a runtime, so a pass cannot come from an unmarked thread."""

    comptime Output = SecretValue

    var secret_ref: String

    def __init__(out self, var secret_ref: String):
        self.secret_ref = secret_ref^

    def step(mut self, mut io: StepIo) -> TaskStep[SecretValue]:
        if not thread_drives_runtime():
            return TaskStep[SecretValue].error(
                String("not on a marked worker")
            )
        try:
            var reactor = Reactor[NoopSink](
                NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
            )
            var store = _store()
            var value = store.resolve[_Runtime](self.secret_ref, reactor)
            return TaskStep[SecretValue].done(value^)
        except e:
            return TaskStep[SecretValue].error(String(e))


comptime _Runtime = WorkStealingRuntime[_Resolve]


def test_resolve_from_a_work_stealing_task_raises_no_nested_runtime_error() raises:
    """A task on `WorkStealingRuntime` resolves a variable on the worker
    thread, through the live authn POST and the variable GET, and finishes
    DONE with the secret's bytes: neither request starts a runtime on the
    worker. The thread that spawns and joins is not marked."""
    var rt = _Runtime(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=2,
            worker_threads=Optional[Int](1),
        )
    )
    var handle = rt.spawn(_Resolve(String(_REF)))
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        assert_equal(outcome.message(), String(""), "the task failed")
    assert_equal(outcome.kind(), OUTCOME_DONE)
    var value = outcome.take_value()
    var expected = String(_SECRET).as_bytes()
    assert_equal(value.len(), len(expected))
    var got = value.revealed_bytes()
    for i in range(len(expected)):
        assert_equal(got[i], expected[i])
    assert_false(thread_drives_runtime())
    _ = value^
    _ = rt^


def main() raises:
    test_resolve_from_a_work_stealing_task_raises_no_nested_runtime_error()
    print("PASS test_conjur_on_work_stealing")

# =============================================================================
# tests/test_key_vault_on_work_stealing.mojo: `AzureKeyVaultStore` and the
#   live token sources called from tasks of a `WorkStealingRuntime`, over
#   `ScriptedConnector`. No socket, no DNS, no vault.
# =============================================================================
#
# A worker thread of `WorkStealingRuntime` drives a runtime, so starting a
# `BlockingRuntime` on it raises `NestedRuntimeError`
# (async_rt/runtime/nested_runtime.mojo). Each task here checks that it runs
# on such a thread, then makes one call of this package with the reactor the
# task hands it:
#
#   * `resolve` of a handle the scripted vault answers with 200: the task
#     finishes with the secret's plaintext;
#   * `resolve` of a handle the scripted vault answers with 404: the task
#     fails with the store's own 404 error, word for word;
#   * `access_token` of the service-principal source and of the
#     managed-identity source: the task finishes with the minted token.
#
# Several tasks of each kind run on two workers at once.
#
# The HTTP stack under this package (http_client, azure_core's providers)
# still takes a per-core `Reactor`, and a task of `WorkStealingRuntime` holds
# none (a `StealableTask` may not hold one as a field), so each step builds
# the reactor it hands in. A reactor is not a runtime: building one is not
# refused on a worker thread. The calls name `WorkStealingRuntime` as their
# runtime type, whose `Sink` that reactor has.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal

from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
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

from http_core.transport.scripted import ScriptedConnector, ScriptedStream

from secrets_azure.azure_key_vault_store import AzureKeyVaultStore
from secrets_azure.azure_token_source import (
    ManagedIdentityTokenSource,
    ServicePrincipalTokenSource,
    StaticAzureTokenSource,
)


comptime _SECRET: String = "pw-on-a-worker"
comptime _REF: String = "https://acme-kv.vault.azure.net/secrets/pg-conn"
comptime _TOKEN: String = "kv-test-token"
# The loopback dial host: the scripted stream is reached with no DNS.
comptime _DIAL_HOST: String = "127.0.0.1"
comptime _NOT_ON_A_WORKER: String = "the step ran on a thread that drives no runtime"

# The task kinds.
comptime _RESOLVE: Int = 0
comptime _RESOLVE_404: Int = 1
comptime _SP_TOKEN: Int = 2
comptime _MI_TOKEN: Int = 3

# Tasks of each kind, and the workers they run on.
comptime _PER_KIND: Int = 4
comptime _KINDS: Int = 4
comptime _WORKERS: Int = 2


# -----------------------------------------------------------------------------
# Scripted answers.
# -----------------------------------------------------------------------------


def _connector(status_line: String, body: String, tls: Bool) -> ScriptedConnector:
    var reply = String("HTTP/1.1 ") + status_line + "\r\nContent-Length: "
    reply += String(body.byte_length())
    reply += "\r\nContent-Type: application/json\r\n\r\n" + body
    var script = List[UInt8]()
    script.extend(Span(reply.as_bytes()))
    var stream = ScriptedStream.from_read_script(script^)
    if tls:
        return ScriptedConnector.with_stream_tls(stream^)
    return ScriptedConnector.with_stream(stream^)


def _mk_ok() -> ScriptedConnector:
    return _connector(
        "200 OK", String('{"value":"') + _SECRET + '","id":"x"}', True
    )


def _mk_404() -> ScriptedConnector:
    return _connector(
        "404 Not Found",
        '{"error":{"code":"SecretNotFound","message":"no such secret"}}',
        True,
    )


def _mk_sp_token() -> ScriptedConnector:
    return _connector(
        "200 OK",
        '{"token_type":"Bearer","expires_in":3599,"access_token":"sp-tok"}',
        True,
    )


def _mk_imds_token() -> ScriptedConnector:
    # The metadata endpoint is plain http, so its stream is plaintext.
    return _connector(
        "200 OK",
        '{"access_token":"imds-tok","expires_in":"3599","token_type":"Bearer"}',
        False,
    )


# -----------------------------------------------------------------------------
# The task.
# -----------------------------------------------------------------------------

# The runtime the tasks run on: the type the calls take as `RT`.
comptime _RT = WorkStealingRuntime[_KvTask]


def _task_reactor() raises -> Reactor[NoopSink]:
    """The reactor a step hands to this package's calls (module header)."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _resolve_on_worker(
    mk: def () thin -> ScriptedConnector, mut reactor: Reactor[NoopSink]
) raises -> String:
    var store = AzureKeyVaultStore[
        ScriptedConnector, StaticAzureTokenSource
    ].with_dial_host(mk, StaticAzureTokenSource(_TOKEN), _DIAL_HOST)
    var value = store.resolve[_RT](_REF, reactor)
    return String(unsafe_from_utf8=value.revealed_bytes())


def _sp_token_on_worker(mut reactor: Reactor[NoopSink]) raises -> String:
    var src = ServicePrincipalTokenSource[ScriptedConnector](
        _mk_sp_token, "tenant.example", "app-id", "app-secret"
    )
    return src.access_token[_RT](reactor)


def _mi_token_on_worker(mut reactor: Reactor[NoopSink]) raises -> String:
    var src = ManagedIdentityTokenSource[ScriptedConnector](_mk_imds_token)
    return src.access_token[_RT](reactor)


struct _KvTask(StealableTask):
    """One call of this package, made by the task's one step on a worker."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        if not thread_drives_runtime():
            return TaskStep[String].error(_NOT_ON_A_WORKER)
        try:
            var reactor = _task_reactor()
            if self.kind == _RESOLVE:
                return TaskStep[String].done(_resolve_on_worker(_mk_ok, reactor))
            if self.kind == _RESOLVE_404:
                return TaskStep[String].done(_resolve_on_worker(_mk_404, reactor))
            if self.kind == _SP_TOKEN:
                return TaskStep[String].done(_sp_token_on_worker(reactor))
            return TaskStep[String].done(_mi_token_on_worker(reactor))
        except e:
            return TaskStep[String].error(String(e))


# -----------------------------------------------------------------------------
# The test.
# -----------------------------------------------------------------------------


def test_calls_from_work_stealing_tasks_finish_without_nested_runtime_error() raises:
    """Tasks on the worker threads of a `WorkStealingRuntime` resolve a
    secret, get the store's own 404 error for a missing one, and mint tokens
    from the service-principal and managed-identity sources: no call starts a
    runtime, so none fails with `NestedRuntimeError`."""
    var rt = WorkStealingRuntime[_KvTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=_PER_KIND * _KINDS,
            worker_threads=Optional[Int](_WORKERS),
        )
    )
    var handles = Slab[WorkStealingJoinHandle[_KvTask]]()
    var kinds = List[Int]()
    for i in range(_PER_KIND * _KINDS):
        handles.append(rt.spawn(_KvTask(i % _KINDS)))
        kinds.append(i % _KINDS)
    var want_404 = (
        String("AzureKeyVaultStore: resolve of secret_ref '")
        + _REF
        + "' failed: HTTP 404 (SecretNotFound — the secret does not exist in"
        " the vault)"
    )
    for i in range(len(handles) - 1, -1, -1):
        var last = handles.pop()
        var handle = last.take()
        var outcome = handle^.join()
        var kind = kinds[i]
        if kind == _RESOLVE_404:
            assert_equal(outcome.message(), want_404, "the store's 404 error")
            assert_equal(outcome.kind(), OUTCOME_ERR)
            continue
        assert_equal(outcome.message(), String(""), "task " + String(i))
        assert_equal(outcome.kind(), OUTCOME_DONE)
        var got = outcome.take_value()
        if kind == _RESOLVE:
            assert_equal(got, String(_SECRET), "the resolved plaintext")
        elif kind == _SP_TOKEN:
            assert_equal(got, String("sp-tok"), "the service-principal token")
        else:
            assert_equal(got, String("imds-tok"), "the managed-identity token")
    _ = rt^


def main() raises:
    test_calls_from_work_stealing_tasks_finish_without_nested_runtime_error()
    print("PASS test_key_vault_on_work_stealing")

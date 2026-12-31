# =============================================================================
# tests/test_stores_through_the_trait.mojo: the stores that talk to a service,
#   and the in-memory double, used through secret_store's `SecretStore` trait.
#   Over `ScriptedConnector`: no socket, no DNS, no service.
# =============================================================================
#
# Every resolve here goes through `_text_through[S: SecretStore, RT: Runtime]`,
# which knows nothing of the store but the trait, and hands the store the
# reactor of the caller's runtime:
#
#   * test_gcp_store_through_the_trait, test_azure_store_through_the_trait,
#     test_conjur_store_through_the_trait, test_static_store_through_the_trait:
#     a handle the store holds answers its value, on the reactor of a
#     `BlockingRuntime` the test built, as a synchronous program calls it;
#   * test_missing_secret_errors_through_the_trait: a handle the service
#     answers with 404 (and one the double does not hold) raises the store's
#     own error, unchanged by the trait;
#   * test_stores_through_the_trait_from_work_stealing_tasks: tasks on the
#     worker threads of a `WorkStealingRuntime` resolve through the trait with
#     each store, and finish with the value: no store starts a runtime, so
#     none fails with `NestedRuntimeError`. This is the only case that catches
#     a store that starts a runtime of its own: on an ordinary thread, as in
#     the cases above, building a `BlockingRuntime` is not refused.
#
# A task of `WorkStealingRuntime` holds no `Reactor` (`StealableTask`'s rule),
# so its step builds the one it hands in; a reactor is not a runtime, and
# building one is not refused on a worker thread. The calls name
# `WorkStealingRuntime` as their runtime type, whose `Sink` that reactor has.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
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
    StealableTask,
    TaskStep,
)
from gcp_core import StaticTokenSource
from gcp_secretmanager.service import SecretManagerServiceClient
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from secret_store import SecretStore, StaticSecretStore

from gcp_secret_store import GcpSecretManagerStore
from secrets_azure.azure_key_vault_store import AzureKeyVaultStore
from secrets_azure.azure_token_source import StaticAzureTokenSource
from secrets_conjur.conjur_auth_source import StaticConjurAuthSource
from secrets_conjur.conjur_secret_store import ConjurSecretStore


comptime _Blocking = BlockingRuntime[NoopSink]

comptime _GcpStore = GcpSecretManagerStore[ScriptedConnector, StaticTokenSource]
comptime _AzureStore = AzureKeyVaultStore[ScriptedConnector, StaticAzureTokenSource]
comptime _ConjurStore = ConjurSecretStore[ScriptedConnector, StaticConjurAuthSource]

comptime _GCP_REF: String = "projects/demo-project/secrets/smtp"
comptime _GCP_GONE: String = "projects/demo-project/secrets/gone"
comptime _AZURE_REF: String = "https://acme-kv.vault.azure.net/secrets/pg-conn"
comptime _AZURE_GONE: String = "https://acme-kv.vault.azure.net/secrets/gone"
comptime _CONJUR_REF: String = "myorg/app/db/password"
comptime _CONJUR_GONE: String = "myorg/app/db/gone"
comptime _STATIC_REF: String = "db/password"

comptime _GCP_VALUE: String = "hunter2"
comptime _AZURE_VALUE: String = "pw-from-key-vault"
comptime _CONJUR_VALUE: String = "pw-from-conjur"
comptime _STATIC_VALUE: String = "pw-from-the-double"

comptime _NOT_ON_A_WORKER: String = "the step ran on a thread that drives no runtime"

comptime _GCP: Int = 0
comptime _AZURE: Int = 1
comptime _CONJUR: Int = 2
comptime _STATIC: Int = 3
comptime _KINDS: Int = 4
comptime _PER_KIND: Int = 2
comptime _WORKERS: Int = 2


# -----------------------------------------------------------------------------
# The one generic caller: it knows the store only as a `SecretStore`.
# -----------------------------------------------------------------------------


def _text_through[
    S: SecretStore, RT: Runtime
](mut store: S, secret_ref: String, mut reactor: Reactor[RT.Sink]) raises -> String:
    """The value `store` resolves `secret_ref` to, as text, through the trait
    on `reactor`, the reactor of the caller's runtime `RT`."""
    var value = store.resolve[RT](secret_ref, reactor)
    var out = List[UInt8]()
    out.extend(value.revealed_bytes())
    return String(unsafe_from_utf8=Span(out))


def _blocking_text[S: SecretStore](mut store: S, secret_ref: String) raises -> String:
    """`_text_through` as a synchronous program calls it: on the reactor of the
    `BlockingRuntime` it built."""
    var rt = _Blocking.new(NoopSink(_placeholder=UInt8(0)))
    return _text_through[S, _Blocking](store, secret_ref, rt.reactor())


def _error_of[S: SecretStore](mut store: S, secret_ref: String) -> String:
    """The text of the error resolving `secret_ref` through the trait raises,
    or "no error"."""
    try:
        _ = _blocking_text(store, secret_ref)
    except e:
        return String(e)
    return String("no error")


# -----------------------------------------------------------------------------
# The scripted services.
# -----------------------------------------------------------------------------


def _http(status_line: String, content_type: String, body: String) -> List[UInt8]:
    var reply = (
        String("HTTP/1.1 ")
        + status_line
        + "\r\nContent-Type: "
        + content_type
        + "\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )
    var out = List[UInt8]()
    out.extend(Span(reply.as_bytes()))
    return out^


def _tls(var answer: List[UInt8]) -> ScriptedConnector:
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(answer^))


def _gcp_store(var answer: List[UInt8]) raises -> _GcpStore:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var stream = ScriptedStream.from_read_script_with_capture(answer^, capture)
    var client = SecretManagerServiceClient[ScriptedConnector, StaticTokenSource](
        HttpClient[ScriptedConnector].with_defaults(ScriptedConnector.with_stream_tls(stream^)),
        StaticTokenSource(String("test-access-token")),
    )
    client.set_rest_host(String("localhost"))
    return _GcpStore(client^)


def _gcp_ok() raises -> _GcpStore:
    # "aHVudGVyMg==" is base64 of "hunter2"; 1736498283 its CRC32C.
    return _gcp_store(
        _http(
            "200 OK",
            "application/json",
            '{"name":"projects/000000000000/secrets/smtp/versions/3",'
            + '"payload":{"data":"aHVudGVyMg==","dataCrc32c":"1736498283"}}',
        )
    )


def _gcp_404() raises -> _GcpStore:
    return _gcp_store(
        _http(
            "404 Not Found",
            "application/json",
            '{"error":{"code":404,"message":"not found.","status":"NOT_FOUND"}}',
        )
    )


def _azure_ok_connector() -> ScriptedConnector:
    return _tls(
        _http(
            "200 OK",
            "application/json",
            String('{"value":"') + _AZURE_VALUE + '","id":"x"}',
        )
    )


def _azure_404_connector() -> ScriptedConnector:
    return _tls(
        _http(
            "404 Not Found",
            "application/json",
            '{"error":{"code":"SecretNotFound","message":"no such secret"}}',
        )
    )


def _azure_store(mk: def () thin -> ScriptedConnector) -> _AzureStore:
    return _AzureStore.with_dial_host(
        mk, StaticAzureTokenSource(String("kv-test-token")), String("127.0.0.1")
    )


def _conjur_ok_connector() -> ScriptedConnector:
    return _tls(_http("200 OK", "text/plain", String(_CONJUR_VALUE)))


def _conjur_404_connector() -> ScriptedConnector:
    return _tls(_http("404 Not Found", "text/plain", String("")))


def _conjur_store(mk: def () thin -> ScriptedConnector) -> _ConjurStore:
    return _ConjurStore(
        mk,
        StaticConjurAuthSource(String("dG9rZW4tZm9yLXRoZS10cmFpdA==")),
        String("127.0.0.1"),
    )


def _static_store() -> StaticSecretStore:
    var store = StaticSecretStore()
    store.put(String(_STATIC_REF), String(_STATIC_VALUE))
    return store^


# -----------------------------------------------------------------------------
# Synchronous callers.
# -----------------------------------------------------------------------------


def test_gcp_store_through_the_trait() raises:
    var store = _gcp_ok()
    assert_equal(_blocking_text(store, _GCP_REF), String(_GCP_VALUE))
    print("  test_gcp_store_through_the_trait PASS")


def test_azure_store_through_the_trait() raises:
    var store = _azure_store(_azure_ok_connector)
    assert_equal(_blocking_text(store, _AZURE_REF), String(_AZURE_VALUE))
    print("  test_azure_store_through_the_trait PASS")


def test_conjur_store_through_the_trait() raises:
    var store = _conjur_store(_conjur_ok_connector)
    assert_equal(_blocking_text(store, _CONJUR_REF), String(_CONJUR_VALUE))
    print("  test_conjur_store_through_the_trait PASS")


def test_static_store_through_the_trait() raises:
    var store = _static_store()
    assert_equal(_blocking_text(store, _STATIC_REF), String(_STATIC_VALUE))
    assert_equal(store.resolve_count(), 1)
    print("  test_static_store_through_the_trait PASS")


def test_missing_secret_errors_through_the_trait() raises:
    var gcp = _gcp_404()
    var gcp_error = _error_of(gcp, _GCP_GONE)
    assert_true(
        gcp_error.startswith(
            String("GcpSecretManagerStore: resolve of secret_ref ")
            + _GCP_GONE
            + " failed: GET AccessSecretVersion: HTTP 404, NOT_FOUND (code 5)"
        ),
        gcp_error,
    )

    var azure = _azure_store(_azure_404_connector)
    assert_equal(
        _error_of(azure, _AZURE_GONE),
        String("AzureKeyVaultStore: resolve of secret_ref '")
        + _AZURE_GONE
        + "' failed: HTTP 404 (SecretNotFound — the secret does not exist in"
        " the vault)",
    )

    var conjur = _conjur_store(_conjur_404_connector)
    assert_equal(
        _error_of(conjur, _CONJUR_GONE),
        String("ConjurSecretStore: resolve of secret_ref '")
        + _CONJUR_GONE
        + "' failed: HTTP 404 (NOT_FOUND — the variable does not exist)",
    )

    var double = _static_store()
    assert_equal(
        _error_of(double, String("db/missing")),
        String("SecretStore: no secret for secret_ref db/missing"),
    )
    print("  test_missing_secret_errors_through_the_trait PASS")


# -----------------------------------------------------------------------------
# Callers on the workers of a WorkStealingRuntime.
# -----------------------------------------------------------------------------


def _task_reactor() raises -> Reactor[NoopSink]:
    """The reactor a step hands to a store (module header)."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


struct _ResolveTask(StealableTask):
    """A task whose one step resolves through the trait with the store of
    its `kind`, on the worker that runs it: DONE with the value's text, or
    ERR with what was raised (and with `_NOT_ON_A_WORKER` if the thread
    drives no runtime, so a pass cannot come from an unmarked thread)."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        _ = io
        if not thread_drives_runtime():
            return TaskStep[String].error(String(_NOT_ON_A_WORKER))
        try:
            var reactor = _task_reactor()
            if self.kind == _GCP:
                var store = _gcp_ok()
                return TaskStep[String].done(
                    _text_through[_GcpStore, _WsRuntime](store, _GCP_REF, reactor)
                )
            if self.kind == _AZURE:
                var store = _azure_store(_azure_ok_connector)
                return TaskStep[String].done(
                    _text_through[_AzureStore, _WsRuntime](store, _AZURE_REF, reactor)
                )
            if self.kind == _CONJUR:
                var store = _conjur_store(_conjur_ok_connector)
                return TaskStep[String].done(
                    _text_through[_ConjurStore, _WsRuntime](store, _CONJUR_REF, reactor)
                )
            var store = _static_store()
            return TaskStep[String].done(
                _text_through[StaticSecretStore, _WsRuntime](store, _STATIC_REF, reactor)
            )
        except e:
            return TaskStep[String].error(String(e))


comptime _WsRuntime = WorkStealingRuntime[_ResolveTask]


def _want(kind: Int) -> String:
    if kind == _GCP:
        return String(_GCP_VALUE)
    if kind == _AZURE:
        return String(_AZURE_VALUE)
    if kind == _CONJUR:
        return String(_CONJUR_VALUE)
    return String(_STATIC_VALUE)


def test_stores_through_the_trait_from_work_stealing_tasks() raises:
    var rt = _WsRuntime(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=_PER_KIND * _KINDS,
            worker_threads=Optional[Int](_WORKERS),
        )
    )
    var handles = Slab[WorkStealingJoinHandle[_ResolveTask]]()
    var kinds = List[Int]()
    for i in range(_PER_KIND * _KINDS):
        handles.append(rt.spawn(_ResolveTask(i % _KINDS)))
        kinds.append(i % _KINDS)
    for i in range(len(handles) - 1, -1, -1):
        var last = handles.pop()
        var handle = last.take()
        var outcome = handle^.join()
        assert_equal(outcome.message(), String(""), "task " + String(i))
        assert_equal(outcome.kind(), OUTCOME_DONE)
        assert_equal(outcome.take_value(), _want(kinds[i]), "task " + String(i))
    _ = rt^
    print("  test_stores_through_the_trait_from_work_stealing_tasks PASS")


def main() raises:
    test_gcp_store_through_the_trait()
    test_azure_store_through_the_trait()
    test_conjur_store_through_the_trait()
    test_static_store_through_the_trait()
    test_missing_secret_errors_through_the_trait()
    test_stores_through_the_trait_from_work_stealing_tasks()
    print("PASS test_stores_through_the_trait")

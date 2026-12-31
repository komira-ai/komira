# =============================================================================
# notify_client/tests/test_token_transport.mojo -- `HttpTokenTransport`, and
#   the production composition (`NotifyClient` over https with its token from
#   `HttpTokenTransport`), over http_core's scripted connector: no socket,
#   no DNS.
# =============================================================================
#
# What each test proves:
#   * test_the_token_request_on_the_wire: `post_form` sends
#     `POST /token` with the form content type, `Accept: application/json`
#     and the form as the body, and hands back the status and the body of
#     the answer; a refusal (400) is an answer, not a raise.
#   * test_what_the_token_transport_raises: a connection refused raises
#     http_client's error, and a body that is not UTF-8 raises naming that,
#     never a reply with a garbled body.
#   * test_the_production_composition: a `NotifyClient` over a TLS connector
#     with its token source over `HttpTokenTransport` gets the app's token
#     from the token endpoint and then publishes over https with it: the
#     token request carries the client-credentials grant, the publish carries
#     `Bearer` and that token, and the outcome is read from the answer. A
#     token endpoint that refuses the connection is a FAILED publish naming
#     `no access token: OAuthError: the token request failed`, with nothing
#     sent to the service.
#   * test_a_task_on_the_work_stealing_runtime_publishes: the same
#     composition built and called by a task on `WorkStealingRuntime`, whose
#     worker threads are marked as threads that drive a runtime, with the
#     reactors the task builds, publishes and ends DONE: the client starts
#     no runtime of its own, so no `NestedRuntimeError`. Catches a client or
#     a token transport that builds a `BlockingRuntime` (the task would end
#     ERR with that error).
#
# The synchronous tests are the program: each builds a `BlockingRuntime` and
# passes its reactor to every call. The token transport is given a reactor
# of its own (`_reactor`), as its caller builds one.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import WorkStealingConfig, WorkStealingRuntime
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import OUTCOME_DONE, StealableTask, TaskStep
from encoding import base64_url_decode_nopad
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from jose import JwsSigner
from oauth import ClientCredentialSource
from secret_store import SecretValue

from notify_client import (
    NOTIFY_CREATED,
    NOTIFY_FAILED,
    HttpTokenTransport,
    Notice,
    NotifyClient,
    NotifyEndpoint,
    notice_json,
    notify_outcome_name,
)


comptime _A3_D = "jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI"
comptime _TOKEN_URL = "https://issuer.example/token"
comptime _ECONNREFUSED: Int64 = 111
# 2026-11-01T00:00:00Z.
comptime _NOW_US: Int64 = 1_793_491_200_000_000


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _response(status_line: String, body: String) -> List[UInt8]:
    return _bytes(
        String("HTTP/1.1 ") + status_line + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length()) + "\r\n\r\n" + body
    )


def _scripted_tls(var script: List[UInt8], written: ArcPointer[List[UInt8]]) -> ScriptedConnector:
    return ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(script^, written)
    )


def _wire(written: ArcPointer[List[UInt8]]) -> String:
    return String(from_utf8_lossy=Span(written[].copy()))


comptime _RT = BlockingRuntime[NoopSink]


def _runtime() raises -> _RT:
    """The test's own runtime, as a synchronous program builds one."""
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor on the host's backend, as the caller builds one."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _transport[
    RT: Runtime
](var c: ScriptedConnector, var reactor: Reactor[RT.Sink]) -> HttpTokenTransport[RT, ScriptedConnector]:
    return HttpTokenTransport[RT, ScriptedConnector](
        HttpClient[ScriptedConnector].with_defaults(c^), reactor^
    )


def test_the_token_request_on_the_wire() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var body = String('{"access_token":"tok-app","token_type":"Bearer","expires_in":3600}')
    var t = _transport[_RT](_scripted_tls(_response("200 OK", body), written), _reactor())
    var reply = t.post_form(String(_TOKEN_URL), String("grant_type=client_credentials&x=1"))
    assert_equal(reply.status, 200)
    assert_equal(reply.body, body)
    var wire = _wire(written)
    assert_true(wire.startswith("POST /token HTTP/1.1\r\n"), wire)
    var lower = wire.lower()
    assert_true(lower.find("content-type: application/x-www-form-urlencoded\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("accept: application/json\r\n").or_else(-1) >= 0, wire)
    assert_true(wire.endswith("\r\n\r\ngrant_type=client_credentials&x=1"), wire)

    var refused = String('{"error":"invalid_client"}')
    var written2 = ArcPointer[List[UInt8]](List[UInt8]())
    var t2 = _transport[_RT](_scripted_tls(_response("400 Bad Request", refused), written2), _reactor())
    var r2 = t2.post_form(String(_TOKEN_URL), String("grant_type=client_credentials"))
    assert_equal(r2.status, 400, "a refusal is an answer")
    assert_equal(r2.body, refused)
    print("  test_the_token_request_on_the_wire PASS")


def test_what_the_token_transport_raises() raises:
    var c = ScriptedConnector()
    c.arm_connect_error(_ECONNREFUSED)
    var t = _transport[_RT](c^, _reactor())
    var msg = String("<answered>")
    try:
        _ = t.post_form(String(_TOKEN_URL), String("grant_type=client_credentials"))
    except e:
        msg = String(e)
    assert_true(msg.startswith("HttpError["), msg)

    var script = _bytes("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n")
    script.append(UInt8(0xFF))
    script.append(UInt8(0xFE))
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var t2 = _transport[_RT](_scripted_tls(script^, written), _reactor())
    msg = String("<answered>")
    try:
        _ = t2.post_form(String(_TOKEN_URL), String("grant_type=client_credentials"))
    except e:
        msg = String(e)
    assert_equal(msg, "notify_client: the token endpoint's body is not UTF-8 text")
    print("  test_what_the_token_transport_raises PASS")


def _tokens[
    RT: Runtime
](var c: ScriptedConnector, var reactor: Reactor[RT.Sink]) raises -> ClientCredentialSource[
    HttpTokenTransport[RT, ScriptedConnector]
]:
    var d = base64_url_decode_nopad(_A3_D)
    return ClientCredentialSource[HttpTokenTransport[RT, ScriptedConnector]](
        _transport[RT](c^, reactor^),
        JwsSigner.es256(SecretValue(Span(d))),
        client_id="app-jobs",
        token_endpoint=_TOKEN_URL,
        assertion_audience="https://issuer.example",
        resource="https://notify.example",
        scope="",
    )


comptime _Production[RT: Runtime] = NotifyClient[
    ScriptedConnector, HttpTokenTransport[RT, ScriptedConnector]
]


def test_the_production_composition() raises:
    var token_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var token_answer = _response(
        "200 OK", '{"access_token":"tok-app-9","token_type":"Bearer","expires_in":3600}'
    )
    var publish_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var publish_answer = _response(
        "201 Created", '{"notification":{"id":"env-1.n.1","state":"open"},"created":true}'
    )
    var rt = _runtime()
    ref reactor = rt.reactor()
    var client = _Production[_RT](
        HttpClient[ScriptedConnector].with_defaults(_scripted_tls(publish_answer^, publish_wire)),
        _tokens[_RT](_scripted_tls(token_answer^, token_wire), _reactor()),
        NotifyEndpoint.https(String("notify.example.com"), 443),
    )
    var notice = Notice(String("job_failed"), String("A job failed"), dedupe_key=String("job_failed:j-1"))
    var o = client.publish[_RT](notice, _NOW_US, reactor)
    assert_equal(notify_outcome_name(o.kind), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(o.notification_id, "env-1.n.1")
    assert_equal(client.failures_named(), 0)

    var tw = _wire(token_wire)
    assert_true(tw.startswith("POST /token HTTP/1.1\r\n"), tw)
    assert_true(tw.find("grant_type=client_credentials").or_else(-1) >= 0, tw)
    var pw = _wire(publish_wire)
    assert_true(pw.startswith("POST /v1/notifications HTTP/1.1\r\n"), pw)
    var lower = pw.lower()
    assert_true(lower.find("host: notify.example.com\r\n").or_else(-1) >= 0, pw)
    assert_true(lower.find("authorization: bearer tok-app-9\r\n").or_else(-1) >= 0, pw)
    assert_true(lower.find("content-type: application/json; charset=utf-8\r\n").or_else(-1) >= 0, pw)
    assert_true(pw.endswith(String("\r\n\r\n") + notice_json(notice, False)), pw)

    # The token endpoint refuses the connection: the publish fails, named,
    # and the service is never dialled.
    var down = ScriptedConnector()
    down.arm_connect_error(_ECONNREFUSED)
    var unused = ArcPointer[List[UInt8]](List[UInt8]())
    var tokenless = _Production[_RT](
        HttpClient[ScriptedConnector].with_defaults(_scripted_tls(List[UInt8](), unused)),
        _tokens[_RT](down^, _reactor()),
        NotifyEndpoint.https(String("notify.example.com"), 443),
    )
    var f = tokenless.publish[_RT](notice, _NOW_US, reactor)
    assert_equal(notify_outcome_name(f.kind), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(f.http_status, 0)
    assert_equal(tokenless.failures_named(), 1)
    assert_equal(
        tokenless.last_failure(),
        "notify_client: publish of kind job_failed, key job_failed:j-1, failed:"
        " no access token: OAuthError: the token request failed",
    )
    assert_equal(len(unused[]), 0, "nothing was sent to the service")
    print("  test_the_production_composition PASS")


struct _PublishTask(StealableTask):
    """One step: `_publish_once`, its text the task's value, or its error.
    The task holds no reactor: the reactors are built inside the step and
    dropped before it returns."""

    comptime Output = String

    def __init__(out self):
        pass

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        try:
            return TaskStep[String].done(_publish_once())
        except e:
            return TaskStep[String].error(String(e))


def _publish_once() raises -> String:
    """Build the production composition and publish once, on reactors this
    caller builds; the outcome's name, the notification id, the failures
    named, and whether the calling thread drives a runtime."""
    var token_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var token_answer = _response(
        "200 OK", '{"access_token":"tok-app-9","token_type":"Bearer","expires_in":3600}'
    )
    var publish_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var publish_answer = _response(
        "201 Created", '{"notification":{"id":"env-1.n.1","state":"open"},"created":true}'
    )
    var client = _Production[WorkStealingRuntime[_PublishTask]](
        HttpClient[ScriptedConnector].with_defaults(_scripted_tls(publish_answer^, publish_wire)),
        _tokens[WorkStealingRuntime[_PublishTask]](_scripted_tls(token_answer^, token_wire), _reactor()),
        NotifyEndpoint.https(String("notify.example.com"), 443),
    )
    var notice = Notice(String("job_failed"), String("A job failed"), dedupe_key=String("job_failed:j-1"))
    var reactor = _reactor()
    var o = client.publish[WorkStealingRuntime[_PublishTask]](notice, _NOW_US, reactor)
    return (
        notify_outcome_name(o.kind) + " " + o.notification_id + " named="
        + String(client.failures_named()) + " marked=" + String(thread_drives_runtime())
    )


def test_a_task_on_the_work_stealing_runtime_publishes() raises:
    var rt = WorkStealingRuntime[_PublishTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=2,
            worker_threads=Optional[Int](2),
        )
    )
    var handle = rt.spawn(_PublishTask())
    var outcome = handle^.join()
    assert_equal(outcome.message(), "", "the task's error")
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), "created env-1.n.1 named=0 marked=True")
    _ = rt^
    print("  test_a_task_on_the_work_stealing_runtime_publishes PASS")


def main() raises:
    test_the_token_request_on_the_wire()
    test_what_the_token_transport_raises()
    test_the_production_composition()
    test_a_task_on_the_work_stealing_runtime_publishes()
    print("PASS notify_client token transport")

# SchemeSplitCredentialTransport sends an `http` credential request over its
# plain transport and an `https` one over its TLS transport, returns the
# response's status and body as the chain reads them, and refuses any other
# scheme (the chain's providers only build http and https requests, so a
# third is a bug that must not be sent anywhere). Two scripted
# AwsHttpTransports stand in for the connectors: no socket.

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime

from aws_core import (
    AwsHttpTransport,
    CredentialHttpRequest,
    CredentialTransport,
    HttpResult,
    SchemeSplitCredentialTransport,
)


comptime _RT = BlockingRuntime[NoopSink]
"""The runtime of each test: a synchronous caller's."""


def _runtime() raises -> _RT:
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


struct _Answers(AwsHttpTransport, Movable, Deinitable):
    """Answers every request with `status` and `body`, and remembers the last
    host it was asked for."""

    var status: Int
    var body: String
    var calls: Int
    var last_host: String

    def __init__(out self, status: Int, body: String):
        self.status = status
        self.body = body
        self.calls = 0
        self.last_host = String("")

    def send[
        RT: Runtime
    ](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> HttpResult:
        _ = reactor
        self.calls += 1
        self.last_host = req.host.copy()
        var bytes = List[UInt8]()
        bytes.extend(Span(self.body.as_bytes()))
        return HttpResult(self.status, bytes^)


def _request(scheme: String, host: String) -> CredentialHttpRequest:
    return CredentialHttpRequest("GET", scheme, host, 80, "/latest/meta-data/")


def test_the_scheme_picks_the_transport() raises:
    var t = SchemeSplitCredentialTransport[_Answers, _Answers](
        _Answers(200, "plain-body"), _Answers(201, "tls-body")
    )
    var rt = _runtime()
    var plain = t.send[_RT](_request("http", "169.254.169.254"), rt.reactor())
    assert_equal(plain.status, 200)
    assert_equal(plain.body, "plain-body")
    var tls = t.send[_RT](
        _request("https", "sts.us-east-1.amazonaws.com"), rt.reactor()
    )
    assert_equal(tls.status, 201)
    assert_equal(tls.body, "tls-body")
    assert_equal(t._plain.calls, 1)
    assert_equal(t._plain.last_host, "169.254.169.254")
    assert_equal(t._tls.calls, 1)
    assert_equal(t._tls.last_host, "sts.us-east-1.amazonaws.com")


def test_another_scheme_is_refused_and_sent_nowhere() raises:
    var t = SchemeSplitCredentialTransport[_Answers, _Answers](
        _Answers(200, "a"), _Answers(200, "b")
    )
    var rt = _runtime()
    var raised = False
    try:
        _ = t.send[_RT](_request("ftp", "example.com"), rt.reactor())
    except e:
        raised = True
        assert_true(String(e).find("neither http nor https").or_else(-1) >= 0, String(e))
    assert_true(raised, "a request with another scheme was sent")
    assert_equal(t._plain.calls + t._tls.calls, 0)


def main() raises:
    test_the_scheme_picks_the_transport()
    test_another_scheme_is_refused_and_sent_nowhere()
    print("OK")

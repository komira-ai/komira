# =============================================================================
# wns/tests/test_wns_http.mojo -- `WnsHttpTransport` on the wire, and the
#   production composition (`WnsProvider` over two `WnsHttpTransport`s and
#   `SystemWnsClock`), over http_core's scripted connector: no socket, no
#   DNS. Each test is the synchronous caller: it builds a `BlockingRuntime`
#   and passes its reactor to the transport it makes.
# =============================================================================
#
# What each test proves:
#   * test_wns_wake_on_the_wire: `post_wake` sends `POST /?token=... HTTP/1.1`
#     to the channel's host with `Authorization: Bearer <token>`,
#     `Content-Type: application/octet-stream`, `X-WNS-Type: wns/raw`,
#     `X-WNS-Cache-Policy: cache`, `X-WNS-TTL: 3600` and the wake as the
#     body, and answers the status read off the wire (200, and a 410 as an
#     answer, not a raise).
#   * test_wns_token_request_on_the_wire: `post_form` sends the form with its
#     content type and `Accept: application/json` and answers the status and
#     the body; a 400 is an answer.
#   * test_what_the_http_transport_raises: a refused connection raises
#     http_client's error from either method, and a token body that is not
#     UTF-8 raises naming that.
#   * test_the_production_composition: the provider gets its token from the
#     token endpoint over https with the client-secret form, then sends the
#     wake over https to the channel with that token: ACCEPTED. A token
#     endpoint that refuses the connection makes `send_one` raise, and the
#     channel is never written to. Each transport borrows the reactor of a
#     runtime of its own.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from oauth import ClientSecretSource
from push_provider import DeviceCredential, DeviceTransport
from secret_store import SecretValue

from wns import (
    WNS_LIVE_SCOPE,
    WNS_LIVE_TOKEN_ENDPOINT,
    SystemWnsClock,
    WnsHttpTransport,
    WnsProvider,
    WnsRequest,
)


comptime _ECONNREFUSED: Int64 = 111
comptime _CHANNEL = "https://db5.notify.windows.com/?token=AwYAAAB%2Bx"
comptime _WAKE = '{"id":"evt-0001","kind":"job.failed"}'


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


comptime _Rt = BlockingRuntime[NoopSink]


def _runtime() raises -> _Rt:
    return _Rt.new(NoopSink(_placeholder=UInt8(0)))


def _transport[
    o: MutOrigin
](var c: ScriptedConnector, ref [o] reactor: Reactor[NoopSink]) -> WnsHttpTransport[ScriptedConnector, _Rt, o]:
    return WnsHttpTransport[ScriptedConnector, _Rt, o](
        HttpClient[ScriptedConnector].with_defaults(c^), reactor
    )


def _wake(token: String) -> WnsRequest:
    return WnsRequest(String(_CHANNEL), token.copy(), String(_WAKE))


def test_wns_wake_on_the_wire() raises:
    var rt = _runtime()
    ref reactor = rt.reactor()
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var t = _transport(_scripted_tls(_response("200 OK", ""), written), reactor)
    assert_equal(t.post_wake(_wake("tok-wns-1")), 200)
    var wire = _wire(written)
    assert_true(wire.startswith("POST /?token=AwYAAAB%2Bx HTTP/1.1\r\n"), wire)
    var lower = wire.lower()
    assert_true(lower.find("host: db5.notify.windows.com\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("authorization: bearer tok-wns-1\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("content-type: application/octet-stream\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("x-wns-type: wns/raw\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("x-wns-cache-policy: cache\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("x-wns-ttl: 3600\r\n").or_else(-1) >= 0, wire)
    assert_true(wire.endswith(String("\r\n\r\n") + _WAKE), wire)

    var written2 = ArcPointer[List[UInt8]](List[UInt8]())
    var gone = _transport(_scripted_tls(_response("410 Gone", ""), written2), reactor)
    assert_equal(gone.post_wake(_wake("tok-wns-1")), 410, "a 410 is an answer")
    print("  test_wns_wake_on_the_wire PASS")


def test_wns_token_request_on_the_wire() raises:
    var rt = _runtime()
    ref reactor = rt.reactor()
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var body = String('{"access_token":"tok-wns","token_type":"bearer","expires_in":86400}')
    var t = _transport(_scripted_tls(_response("200 OK", body), written), reactor)
    var reply = t.post_form(String(WNS_LIVE_TOKEN_ENDPOINT), String("grant_type=client_credentials&x=1"))
    assert_equal(reply.status, 200)
    assert_equal(reply.body, body)
    var wire = _wire(written)
    assert_true(wire.startswith("POST /accesstoken.srf HTTP/1.1\r\n"), wire)
    var lower = wire.lower()
    assert_true(lower.find("host: login.live.com\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("content-type: application/x-www-form-urlencoded\r\n").or_else(-1) >= 0, wire)
    assert_true(lower.find("accept: application/json\r\n").or_else(-1) >= 0, wire)
    assert_true(wire.endswith("\r\n\r\ngrant_type=client_credentials&x=1"), wire)

    var refused = String('{"error":"invalid_client"}')
    var written2 = ArcPointer[List[UInt8]](List[UInt8]())
    var t2 = _transport(_scripted_tls(_response("400 Bad Request", refused), written2), reactor)
    var r2 = t2.post_form(String(WNS_LIVE_TOKEN_ENDPOINT), String("grant_type=client_credentials"))
    assert_equal(r2.status, 400, "a refusal is an answer")
    assert_equal(r2.body, refused)
    print("  test_wns_token_request_on_the_wire PASS")


def test_what_the_http_transport_raises() raises:
    var rt = _runtime()
    ref reactor = rt.reactor()
    var c = ScriptedConnector()
    c.arm_connect_error(_ECONNREFUSED)
    var t = _transport(c^, reactor)
    var msg = String("<answered>")
    try:
        _ = t.post_wake(_wake("tok"))
    except e:
        msg = String(e)
    assert_true(msg.startswith("HttpError["), msg)

    var c2 = ScriptedConnector()
    c2.arm_connect_error(_ECONNREFUSED)
    var t2 = _transport(c2^, reactor)
    msg = String("<answered>")
    try:
        _ = t2.post_form(String(WNS_LIVE_TOKEN_ENDPOINT), String("grant_type=client_credentials"))
    except e:
        msg = String(e)
    assert_true(msg.startswith("HttpError["), msg)

    var script = _bytes("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n")
    script.append(UInt8(0xFF))
    script.append(UInt8(0xFE))
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var t3 = _transport(_scripted_tls(script^, written), reactor)
    msg = String("<answered>")
    try:
        _ = t3.post_form(String(WNS_LIVE_TOKEN_ENDPOINT), String("grant_type=client_credentials"))
    except e:
        msg = String(e)
    assert_equal(msg, "wns: the token endpoint's body is not UTF-8 text")
    print("  test_what_the_http_transport_raises PASS")


comptime _Http[o: MutOrigin] = WnsHttpTransport[ScriptedConnector, _Rt, o]
comptime _Production[t: MutOrigin, w: MutOrigin] = WnsProvider[_Http[t], _Http[w], SystemWnsClock]


def _production[
    t: MutOrigin, w: MutOrigin
](
    var token_connector: ScriptedConnector,
    var wns_connector: ScriptedConnector,
    ref [t] token_reactor: Reactor[NoopSink],
    ref [w] wake_reactor: Reactor[NoopSink],
) raises -> _Production[t, w]:
    """The provider over two transports, each on its own reactor: a call
    cannot take two values that borrow one reactor mutably."""
    return _Production[t, w](
        ClientSecretSource[_Http[t]](
            _transport(token_connector^, token_reactor),
            SecretValue.from_string("s3cr+t"),
            client_id="ms-app://s-1-15-2-1111",
            token_endpoint=WNS_LIVE_TOKEN_ENDPOINT,
            scope=WNS_LIVE_SCOPE,
        ),
        _transport(wns_connector^, wake_reactor),
        SystemWnsClock(),
    )


def _credential() -> DeviceCredential:
    return DeviceCredential(DeviceTransport.wns(), String(_CHANNEL), String(""), String(""))


def test_the_production_composition() raises:
    var token_rt = _runtime()
    var wake_rt = _runtime()
    var token_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var token_answer = _response(
        "200 OK", '{"access_token":"tok-wns-9","token_type":"bearer","expires_in":86400}'
    )
    var wake_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var p = _production(
        _scripted_tls(token_answer^, token_wire),
        _scripted_tls(_response("200 OK", ""), wake_wire),
        token_rt.reactor(),
        wake_rt.reactor(),
    )
    var o = p.send_one(_credential(), String("evt-0001"), String("job.failed"))
    assert_equal(o.name(), "accepted")
    var tw = _wire(token_wire)
    assert_true(tw.startswith("POST /accesstoken.srf HTTP/1.1\r\n"), tw)
    assert_true(
        tw.endswith(
            "\r\n\r\ngrant_type=client_credentials&client_id=ms-app%3A%2F%2Fs-1-15-2-1111"
            "&client_secret=s3cr%2Bt&scope=notify.windows.com"
        ),
        tw,
    )
    var ww = _wire(wake_wire)
    assert_true(ww.startswith("POST /?token=AwYAAAB%2Bx HTTP/1.1\r\n"), ww)
    var lower = ww.lower()
    assert_true(lower.find("host: db5.notify.windows.com\r\n").or_else(-1) >= 0, ww)
    assert_true(lower.find("authorization: bearer tok-wns-9\r\n").or_else(-1) >= 0, ww)
    assert_true(ww.endswith(String("\r\n\r\n") + _WAKE), ww)

    # The token endpoint refuses the connection: send_one raises and the
    # channel is never written to.
    var down = ScriptedConnector()
    down.arm_connect_error(_ECONNREFUSED)
    var unused = ArcPointer[List[UInt8]](List[UInt8]())
    var down_token_rt = _runtime()
    var down_wake_rt = _runtime()
    var tokenless = _production(
        down^,
        _scripted_tls(List[UInt8](), unused),
        down_token_rt.reactor(),
        down_wake_rt.reactor(),
    )
    var msg = String("<no raise>")
    try:
        _ = tokenless.send_one(_credential(), String("evt-0001"), String("job.failed"))
    except e:
        msg = String(e)
    assert_equal(msg, "wns: no access token: OAuthError: the token request failed")
    assert_equal(len(unused[]), 0, "nothing was sent to the channel")
    print("  test_the_production_composition PASS")


def main() raises:
    test_wns_wake_on_the_wire()
    test_wns_token_request_on_the_wire()
    test_what_the_http_transport_raises()
    test_the_production_composition()
    print("PASS wns http")

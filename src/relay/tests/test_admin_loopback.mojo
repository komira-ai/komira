# =============================================================================
# test_admin_loopback.mojo: both listeners of one relay over loopback sockets.
#
# One `Relay` is stepped by two loops in this thread: `serve_one_iteration`
# on the WebSocket listener and an `HttpServer`'s dispatch step on the admin
# listener, both on 127.0.0.1 port 0. WebSocket clients connect with tickets
# from the test issuer; the app calls the admin routes over HTTP with its
# service token. It proves, end to end:
#   - a publish over HTTP answers `{"delivered":1}` and the subscriber's socket
#     receives the exact signal frame, while a socket of another share
#     receives nothing;
#   - list over HTTP shows the app's open connection;
#   - close over HTTP sends the socket the 4002 CLOSE and the relay drops it;
#   - a request without a token is refused over the wire with 401.
#
# Waiting: a WebSocket step waits in `wait_readable` without a time limit on
# the socket it needs, as in test_serve_routing. The HTTP client steps the
# admin server with a zero timeout and reads without waiting until the whole
# reply is in, bounded by a count of steps. No test reads a clock or sleeps.
# =============================================================================

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_io_connect, try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth import FixedAuthClock
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from relay import (
    TICKET_TYP,
    Relay,
    TicketPolicy,
    bind_relay_listener_check,
    conn_name,
    relay_bound_port,
    serve_one_iteration,
)


comptime _ISS = "https://id.example.test"
comptime _AUD = "https://relay.example.test"
comptime _ENV = "example"
comptime _START: Int64 = 1800000000
comptime _LEEWAY: Int64 = 30
comptime _KEY = "dGhlIHNhbXBsZSBub25jZQ=="
comptime _MAX_STEPS = 20000

comptime _Rt = BlockingRuntime[NoopSink]
comptime _R = Relay[FixedAuthClock]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(s.as_bytes())
    return out^


def _text(b: List[UInt8]) -> String:
    var s = String("")
    for i in range(len(b)):
        s += chr(Int(b[i]))
    return s^


def _dial(port: UInt16, listen_fd: Int32) raises -> Int32:
    """A client socket connected to `port`; returns once the listener holds
    the connection."""
    var fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd, Span[UInt8](addr))
    if r.is_error():
        close_fd(fd)
        raise Error("test: connect failed, errno " + String(r.value()))
    _ = wait_readable(listen_fd, Int32(-1), -1)
    return fd


def _send(fd: Int32, bytes: List[UInt8]) raises:
    var w = try_io_write(fd, Span[UInt8](bytes))
    if not w.is_ready() or Int(w.value()) != len(bytes):
        raise Error("test: a client write was short or failed")


def _read_now(fd: Int32, mut got: List[UInt8]) -> Int:
    """Read what is there without waiting: the count, 0 at end of stream, -1
    when nothing is there yet."""
    var buf = List[UInt8]()
    buf.resize(unsafe_uninit_length=65536)
    var r = try_io_read(fd, Span[UInt8](buf))
    if not r.is_ready():
        return -1
    var n = Int(r.value())
    for i in range(n):
        got.append(buf[i])
    return n


def _recv(fd: Int32) raises -> List[UInt8]:
    _ = wait_readable(fd, Int32(-1), -1)
    var got = List[UInt8]()
    _ = _read_now(fd, got)
    return got^


@fieldwise_init
struct _Reply(Movable):
    var status: Int
    var body: String


def _http(
    mut server: HttpServer[NoopGrpcDispatch],
    mut relay: _R,
    method: String,
    target: String,
    token: String,
    body: String,
) raises -> _Reply:
    """One request over a new connection, stepping the admin server until the
    reply is whole. The bound is a count of steps, not a time."""
    var fd = _dial(server.local_port(), server.listen_fd())
    var req = method + " " + target + " HTTP/1.1\r\nHost: relay\r\nConnection: close\r\n"
    if token.byte_length() > 0:
        req += "Authorization: Bearer " + token + "\r\n"
    req += "Content-Length: " + String(body.byte_length()) + "\r\n\r\n" + body
    _send(fd, _bytes(req))
    var got = List[UInt8]()
    for _ in range(_MAX_STEPS):
        _ = server.serve_one_iteration_dispatch[_R, _Rt](relay, Int32(0))
        if _read_now(fd, got) == 0:
            break
    close_fd(fd)
    var t = _text(got)
    var head_end = t.find("\r\n\r\n").or_else(-1)
    assert_true(head_end > 0, "the reply arrived")
    return _Reply(
        Int(String(t[byte=9:12])), String(t[byte = head_end + 4 : t.byte_length()])
    )


def _ticket(mut iss: TestIssuer, sub: String, share: String, n: Int) raises -> String:
    var now = iss.now()
    var claims = (
        String('{"iss":"') + _ISS + '","aud":"' + _AUD + '","env":"' + _ENV
        + '","sub":"' + sub + '","app":"demo","shares":["' + share
        + '"],"max_age":7200,"iat":' + String(now) + ',"exp":' + String(now + 60)
        + ',"jti":"loopback-ticket-' + String(n) + '"}'
    )
    return iss.sign_claims(claims, Optional[String](TICKET_TYP))


def _open_socket(
    mut relay: _R, listen_fd: Int32, ticket: String
) raises -> Int32:
    """Connect a WebSocket client with `ticket` and read its 101."""
    var fd = _dial(relay_bound_port(listen_fd), listen_fd)
    _ = serve_one_iteration(relay, listen_fd)
    var head = String("GET /v1/connect HTTP/1.1\r\nUpgrade: websocket\r\n")
    head += "Connection: Upgrade\r\nSec-WebSocket-Key: " + _KEY + "\r\n"
    head += "Sec-WebSocket-Version: 13\r\n"
    head += "Sec-WebSocket-Protocol: komira-relay.v1, ticket." + ticket + "\r\n\r\n"
    _send(fd, _bytes(head))
    var ids = relay.registry().all_conn_ids()
    _ = wait_readable(relay.registry().fd_of(ids[len(ids) - 1]), Int32(-1), -1)
    var out = serve_one_iteration(relay, listen_fd)
    assert_equal(out.handshakes_completed, 1, "the ticket is admitted")
    var reply = _text(_recv(fd))
    assert_true(reply.find("101 Switching Protocols").or_else(-1) > 0, reply)
    return fd


def test_admin_calls_over_http_reach_websocket_clients() raises:
    var iss = TestIssuer(
        issuer=_ISS, alg="ES256", typ="at+jwt", max_ttl_s=3600, leeway_s=0,
        publish_lead_s=0, seed="relay-admin-loopback", now=_START,
    )
    var clock = FixedAuthClock(_START)
    var relay = _R(
        TicketPolicy(issuer=_ISS, audience=_AUD, environment_id=_ENV),
        JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
        clock.share(),
    )
    clock.advance(_LEEWAY)
    iss.advance(_LEEWAY)
    var ws_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var server = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var token = iss.mint_user_token(
        subject="demo", audience=_AUD, client_id="demo", scope=""
    )

    var a = _open_socket(relay, ws_fd, _ticket(iss, "u-1", "demo/a", 1))
    var b = _open_socket(relay, ws_fd, _ticket(iss, "u-2", "demo/b", 2))
    var a_id = relay.registry().all_conn_ids()[0]

    var refused = _http(server, relay, "GET", "/v1/conns", "", "")
    assert_equal(refused.status, 401)

    var pub = _http(
        server, relay, "POST", "/v1/publish", token,
        '{"share":"demo/a","ref":"board","cursor":"9"}',
    )
    assert_equal(pub.status, 200)
    assert_equal(pub.body, '{"delivered":1}')
    _ = serve_one_iteration(relay, ws_fd)
    var signal = String('{"type":"stale","share":"demo/a","ref":"board","cursor":"9"}')
    var want: List[UInt8] = [0x81, UInt8(signal.byte_length())]
    want.extend(signal.as_bytes())
    assert_true(_recv(a) == want, "the subscriber gets the exact signal")
    assert_true(not wait_readable(b, Int32(-1), 0), "the other share gets nothing")

    var listed = _http(server, relay, "GET", "/v1/conns?share=demo%2Fa", token, "")
    assert_equal(listed.status, 200)
    assert_true(listed.body.find(conn_name(a_id)).or_else(-1) > 0, listed.body)
    assert_true(listed.body.find('"sub":"u-2"').or_else(-1) < 0, listed.body)

    var closed = _http(
        server, relay, "POST", "/v1/close", token,
        String('{"conn":"') + conn_name(a_id) + '"}',
    )
    assert_equal(closed.body, '{"closed":1}')
    var drop = serve_one_iteration(relay, ws_fd)
    assert_equal(drop.conns_dropped, 1, "the closed socket is dropped")
    var close_4002: List[UInt8] = [0x88, 0x02, 0x0F, 0xA2]
    assert_true(_recv(a) == close_4002, "the socket gets 4002")
    assert_equal(len(_recv(a)), 0, "then the end of stream")

    close_fd(a)
    close_fd(b)
    for cid in relay.registry().all_conn_ids():
        close_fd(relay.registry().drop(cid))
    close_fd(ws_fd)


def main() raises:
    test_admin_calls_over_http_reach_websocket_clients()
    print("PASS relay test_admin_loopback")

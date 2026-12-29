# =============================================================================
# test_e2e_grpc_metadata_details.mojo -- over a live TLS + h2 connection, a
# gRPC handler reads the caller's request metadata, and status details reach
# the client as a `grpc-status-details-bin` trailer
# =============================================================================
#
# A real `HttpServer[_Probe]` holding http_core's fixture leaf (ALPN `h2`) on
# 127.0.0.1:0, stepped through its TLS accept path and `serve_read_round_h2`,
# which hands every gRPC request to the `GrpcDispatch` / `GrpcStreamDispatch`
# seam together with the request's `GrpcMetadata`. `_Probe` conforms to the
# seam directly (no ConnectService), so what a handler is given is exactly
# what the serve loop passes.
#
# On the other thread komira's own client drives it: `GrpcClient` for the
# calls it can make, and a plain `HttpClient` where the test must read the
# trailer block itself (the `GrpcClient` does not expose it, and its error
# carries the status code and message only, not the details). The trailer's
# details value is decoded with the grpc package's `base64_decode_standard`,
# the decoder its `-bin` metadata goes through.
#
# The legs, all against ONE server:
#   A. unary: `GrpcClient.unary_call` sends `authorization` through
#      `CallOptions.raw_metadata`; the handler answers what it read, so the
#      reply carries the token. A second call with another token gets that
#      token back (the handler does not see a stale value).
#   B. server streaming: a raw call carrying `authorization` and a repeated
#      `x-tenant`; each streamed message carries what the streaming handler
#      read, the repeated field in order, and no pseudo header.
#   C. a refusal with details: the trailer holds grpc-status 6, the message
#      and `grpc-status-details-bin` exactly as written out by hand below
#      (unpadded standard base64), and `base64_decode_standard` turns it back
#      into the bytes the handler sent.
#   D. the same refusal through `GrpcClient.unary_call`: it still raises
#      `[grpc:6]` with its message; details do not disturb status handling.
#   E. answers without details, an OK unary and a refusal with no details:
#      no `grpc-status-details-bin` in their trailers, the trailer of the OK
#      call holds `grpc-status` alone and the refusal's `grpc-status` and
#      `grpc-message` alone (the wire every existing service sends).
#
# HERMETIC: in-process server, loopback socket, throwaway certificates staged
# by `test_data`, no network beyond 127.0.0.1.
# =============================================================================

from std.memory import Pointer
from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from atomic_alias import AtomicI64
from clock import now_ns
from fork_join import ForkJoinBody, fork_join

from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime

from http_client.body import BytesBody
from http_client.client import HttpClient, build_streaming_request
from http_client.header_map import HeaderMap
from http_client.pool import VERIFY_PEER
from http_client.request_writer import method_post
from http_client.response_body import collect_body
from http_client.tls_connector import TlsConnector
from http_client.url import Url
from http_core.tls import TlsConfig, tls_init
from http_core.transport.grpc_emit import (
    GRPC_KIND_SERVER_STREAM,
    GRPC_KIND_UNARY,
    GrpcDispatch,
    GrpcResponse,
    GrpcStreamDispatch,
    GrpcStreamResponse,
)
from http_core.transport.grpc_metadata import GrpcMetadata
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig

from connect.codec_grpc import GRPC_CONTENT_TYPE_PROTO, grpc_encode_unary

from grpc import (
    CallOptions,
    GrpcClient,
    ProtocolGrpcProto,
    STREAM_OUTCOME_MESSAGE,
    ServerStreamDecoder,
    base64_decode_standard,
    build_stream_request_headers,
    build_unary_request_headers,
    encode_stream_message,
    encode_unary_request,
    parse_grpc_error_message,
)

comptime _Rt = BlockingRuntime[NoopSink]
comptime _Tls = TlsConnector[KernelTcpConnector]

comptime _WHOAMI = "/jobs.v1.Jobs/Whoami"
comptime _WATCH = "/jobs.v1.Jobs/Watch"
comptime _CONFLICT = "/jobs.v1.Jobs/Conflict"
comptime _INVALID = "/jobs.v1.Jobs/Invalid"

comptime _STREAM_N = 3

# google.rpc.Status{code: 6, message: "job exists"} by hand: 08 06 12 0a and
# the ten message bytes; then 0xFB 0xFF, so the alphabet's `+` and `/` both
# appear. 16 bytes: padded base64 would end in `==`.
comptime _DETAILS_WIRE = "CAYSCmpvYiBleGlzdHP7/w"

comptime _LEAF_CERT = "src/http_core/tests/fixtures/tls/leaf_cert.pem"
comptime _LEAF_KEY = "src/http_core/tests/fixtures/tls/leaf_key.pem"
comptime _ROOT_CA = "src/http_core/tests/fixtures/tls/root_ca.pem"

comptime _HANDSHAKE_DEADLINE_US: Int64 = 10_000_000
comptime _REQUEST_TIMEOUT_US = 10_000_000
comptime _SERVE_POLL_TIMEOUT_US: Int32 = 5_000
comptime _SERVE_DEADLINE_NS: UInt64 = 120_000_000_000


# =============================================================================
# §1 -- the service: conforms to the dispatch seam directly
# =============================================================================


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _details() -> List[UInt8]:
    var out: List[UInt8] = [UInt8(0x08), UInt8(0x06), UInt8(0x12), UInt8(0x0A)]
    var m = _bytes(String("job exists"))
    for i in range(len(m)):
        out.append(m[i])
    out.append(UInt8(0xFB))
    out.append(UInt8(0xFF))
    return out^


def _or_none(value: Optional[String]) -> String:
    if value:
        return value.value()
    return String("<none>")


def _what_i_saw(metadata: GrpcMetadata) -> String:
    """What a handler read: the caller's token, every `x-tenant` value in
    order, and whether `:path` was offered as metadata."""
    var tenants = metadata.get_all(String("x-tenant"))
    var joined = String()
    for i in range(len(tenants)):
        if i > 0:
            joined += ","
        joined += tenants[i]
    return (
        String("auth=")
        + _or_none(metadata.get(String("authorization")))
        + "|tenant="
        + joined
        + "|path="
        + _or_none(metadata.get(String(":path")))
    )


struct _Probe(GrpcDispatch, GrpcStreamDispatch):
    def __init__(out self):
        pass

    def dispatch_grpc(
        mut self,
        path: String,
        content_type: String,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcResponse:
        if path == _CONFLICT:
            return GrpcResponse(
                List[UInt8](),
                UInt16(200),
                UInt8(6),  # ALREADY_EXISTS
                String("job exists"),
                String(GRPC_CONTENT_TYPE_PROTO),
                True,
                grpc_status_details=_details(),
            )
        if path == _INVALID:
            return GrpcResponse(
                List[UInt8](),
                UInt16(200),
                UInt8(3),  # INVALID_ARGUMENT
                String("wall time must be positive"),
                String(GRPC_CONTENT_TYPE_PROTO),
                True,
            )
        var said = _bytes(_what_i_saw(metadata))
        return GrpcResponse(
            grpc_encode_unary(Span(said)),
            UInt16(200),
            UInt8(0),
            String(""),
            String(GRPC_CONTENT_TYPE_PROTO),
            True,
        )

    def dispatch_grpc_stream(
        mut self,
        path: String,
        content_type: String,
        kind: UInt8,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcStreamResponse:
        var msgs = List[List[UInt8]]()
        for i in range(_STREAM_N):
            var said = _bytes(String(i) + ":" + _what_i_saw(metadata))
            msgs.append(grpc_encode_unary(Span(said)))
        return GrpcStreamResponse(
            msgs^,
            UInt16(200),
            UInt8(0),
            String(""),
            String(GRPC_CONTENT_TYPE_PROTO),
        )

    def grpc_stream_kind(self, path: String) -> UInt8:
        if path == _WATCH:
            return GRPC_KIND_SERVER_STREAM
        return GRPC_KIND_UNARY


# =============================================================================
# §2 -- TLS material (http_core's fixtures, staged by test_data)
# =============================================================================


def _read_fixture(path: StaticString) raises -> String:
    return Path(String(path)).read_text()


def _alpn() -> List[String]:
    var alpn = List[String]()
    alpn.append(String("h2"))
    alpn.append(String("http/1.1"))
    return alpn^


def _server_tls_config() raises -> TlsConfig:
    var config = TlsConfig()
    config.set_cipher_preferences(String("default_tls13"))
    config.load_cert(_read_fixture(_LEAF_CERT), _read_fixture(_LEAF_KEY))
    config.set_alpn_protocols(_alpn())
    return config^


def _http_client() raises -> HttpClient[_Tls]:
    """Trusts only the fixture root, pins SNI `localhost`, offers h2 first."""
    var config = TlsConfig()
    config.set_cipher_preferences(String("default_tls13"))
    config.wipe_trust()
    config.add_trust_pem(_read_fixture(_ROOT_CA))
    config.enable_verify_default()
    config.set_alpn_protocols(_alpn())
    var connector = _Tls(config^, KernelTcpConnector.new(), VERIFY_PEER)
    connector.set_server_name_for_next_connect(String("localhost"))
    connector.set_handshake_deadline_us(_HANDSHAKE_DEADLINE_US)
    return HttpClient[_Tls].with_request_timeout_us(
        connector^, _REQUEST_TIMEOUT_US
    )


# =============================================================================
# §3 -- one server and one client on two threads (the duet pattern of
#       test_e2e_live_socket.mojo)
# =============================================================================


struct _ServeLoop(Movable):
    """The server, stepped one bounded poll at a time by thread 0 only."""

    var server: HttpServer[_Probe]

    def __init__(out self, var server: HttpServer[_Probe]):
        self.server = server^

    def step(mut self) raises:
        _ = self.server.serve_one_iteration(_SERVE_POLL_TIMEOUT_US)


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


struct _Duet[so: MutOrigin, co: MutOrigin, fo: MutOrigin](ForkJoinBody):
    """The two-thread body of `_serve_while`."""

    # SAFETY: the three fields borrow `_serve_while`'s locals with concrete
    # origins; that frame outlives both threads because `fork_join` joins
    # inside it. `run` mutates through an immutably borrowed `self`, which is
    # sound because tid 0 alone dereferences `server`, tid 1 alone
    # dereferences `client`, and `flag` is only touched through its AtomicI64.
    var server: Pointer[_ServeLoop, Self.so]
    var client: Pointer[_Legs, Self.co]
    var flag: Pointer[_StopFlag, Self.fo]

    def __init__(
        out self,
        server: Pointer[_ServeLoop, Self.so],
        client: Pointer[_Legs, Self.co],
        flag: Pointer[_StopFlag, Self.fo],
    ):
        self.server = server
        self.client = client
        self.flag = flag

    def run(self, tid: Int) raises:
        if tid == 0:
            var give_up = now_ns() + _SERVE_DEADLINE_NS
            while self.flag[].stop.load() == Int64(0):
                if now_ns() >= give_up:
                    raise Error("serve_while: the client did not finish in time")
                self.server[].step()
            return
        try:
            self.client[].run()
        finally:
            _ = self.flag[].stop.fetch_add(Int64(1))


def _serve_while(mut server: _ServeLoop, mut client: _Legs) raises:
    """Step `server` on one thread while `client.run()` runs on another."""
    var flag = _StopFlag()
    var duet = _Duet(Pointer(to=server), Pointer(to=client), Pointer(to=flag))
    fork_join(duet, 2)
    _ = duet^
    _ = flag^


# =============================================================================
# §4 -- the raw call: the response's sections as the client read them
# =============================================================================


def _now_us() -> Int:
    return Int(now_ns() // 1000)


def _text(b: List[UInt8]) -> String:
    """`b` as text, bytes outside printable ASCII as `<decimal>`."""
    var s = String()
    for i in range(len(b)):
        var c = Int(b[i])
        if c >= 0x20 and c < 0x7F:
            s += chr(c)
        else:
            s += String("<") + String(c) + String(">")
    return s^


struct _RawCall(Movable):
    var status: Int32
    var trailers: HeaderMap
    var body: List[UInt8]

    def __init__(out self, status: Int32, var trailers: HeaderMap, var body: List[UInt8]):
        self.status = status
        self.trailers = trailers^
        self.body = body^

    def trailer(self, name: String) -> String:
        var v = self.trailers.get(name)
        if v:
            return v.value()
        return String("<absent>")


def _raw_send(
    mut http: HttpClient[_Tls],
    port: UInt16,
    path: StaticString,
    var hdrs: HeaderMap,
    var body: List[UInt8],
) raises -> _RawCall:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var req = build_streaming_request[BytesBody](
        method_post(),
        Url.https(String("127.0.0.1"), port, String(path)),
        hdrs^,
        BytesBody.from_bytes(body^),
    )
    var resp = http.send_grpc_pooled[_Rt, BytesBody](req^, reactor)
    var token = CancellationToken.new()
    var bytes = collect_body[_Rt](resp.body, reactor, token)
    var trailers = HeaderMap()
    swap(trailers, resp.trailers)
    return _RawCall(resp.status, trailers^, bytes^)


def _unary_headers() raises -> HeaderMap:
    return build_unary_request_headers[ProtocolGrpcProto](CallOptions(), _now_us())


def _one_byte() -> List[UInt8]:
    var m = List[UInt8]()
    m.append(UInt8(1))
    return encode_unary_request[ProtocolGrpcProto](Span(m))


# =============================================================================
# §5 -- the client legs
# =============================================================================


struct _Legs(Movable):
    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def run(mut self) raises:
        var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var token = CancellationToken.new()
        var client = GrpcClient[_Tls](
            _http_client(), Url.https(String("127.0.0.1"), self.port, String("/"))
        )
        self._leg_a_unary_reads_authorization(client, reactor, token)
        var http = _http_client()
        self._leg_b_stream_reads_metadata(http)
        self._leg_c_details_trailer(http)
        self._leg_d_client_reads_status_with_details(client, reactor, token)
        self._leg_e_no_details_no_field(http)

    def _whoami(
        mut self,
        mut client: GrpcClient[_Tls],
        mut reactor: Reactor[NoopSink],
        ref token: CancellationToken,
        auth: String,
    ) raises -> String:
        var opts = CallOptions()
        opts.raw_metadata.set(String("authorization"), auth)
        var msg = _bytes(String("q"))
        var res = client.unary_call[_Rt, ProtocolGrpcProto](
            String(_WHOAMI), Span(msg), opts, _now_us(), reactor, token
        )
        assert_equal(Int(res.http_status), 200, "A: HTTP status")
        return _text(res.message_bytes)

    def _leg_a_unary_reads_authorization(
        mut self,
        mut client: GrpcClient[_Tls],
        mut reactor: Reactor[NoopSink],
        ref token: CancellationToken,
    ) raises:
        assert_equal(
            self._whoami(client, reactor, token, String("Bearer alpha")),
            String("auth=Bearer alpha|tenant=|path=<none>"),
            "A: the unary handler read the caller's authorization",
        )
        assert_equal(
            self._whoami(client, reactor, token, String("Bearer beta")),
            String("auth=Bearer beta|tenant=|path=<none>"),
            "A: the second call's own token",
        )
        print("  A unary handler reads authorization PASS")

    def _leg_b_stream_reads_metadata(mut self, mut http: HttpClient[_Tls]) raises:
        var hdrs = build_stream_request_headers[ProtocolGrpcProto](
            CallOptions(), _now_us()
        )
        hdrs.insert(String("authorization"), String("Bearer gamma"))
        hdrs.append(String("x-tenant"), String("t1"))
        hdrs.append(String("x-tenant"), String("t2"))
        var body = List[UInt8]()
        var one = List[UInt8]()
        one.append(UInt8(1))
        encode_stream_message[ProtocolGrpcProto](body, Span(one))
        var s = _raw_send(http, self.port, _WATCH, hdrs^, body^)
        assert_equal(Int(s.status), 200, "B: :status")
        assert_equal(s.trailer(String("grpc-status")), String("0"), "B: closes OK")
        var decoder = ServerStreamDecoder[ProtocolGrpcProto].new()
        decoder.feed(Span(s.body))
        for i in range(_STREAM_N):
            var outcome = decoder.try_next_message()
            assert_equal(
                Int(outcome.kind), Int(STREAM_OUTCOME_MESSAGE), "B: a message"
            )
            assert_equal(
                _text(outcome.message_bytes),
                String(i) + ":auth=Bearer gamma|tenant=t1,t2|path=<none>",
                "B: the streaming handler read the caller's metadata",
            )
        print("  B streaming handler reads authorization and x-tenant PASS")

    def _leg_c_details_trailer(mut self, mut http: HttpClient[_Tls]) raises:
        var c = _raw_send(http, self.port, _CONFLICT, _unary_headers(), _one_byte())
        assert_equal(Int(c.status), 200, "C: a refused call still answers 200")
        assert_equal(c.trailer(String("grpc-status")), String("6"), "C: status")
        assert_equal(c.trailer(String("grpc-message")), String("job exists"), "C: message")
        var wire = c.trailer(String("grpc-status-details-bin"))
        assert_equal(wire, String(_DETAILS_WIRE), "C: details on the wire")
        var decoded = base64_decode_standard(wire)
        var want = _details()
        assert_equal(len(decoded), len(want), "C: decoded length")
        for i in range(len(want)):
            assert_equal(Int(decoded[i]), Int(want[i]), "C: decoded byte " + String(i))
        assert_equal(len(c.body), 0, "C: no DATA on a refused call")
        print("  C grpc-status-details-bin: unpadded base64, decodes to the details PASS")

    def _leg_d_client_reads_status_with_details(
        mut self,
        mut client: GrpcClient[_Tls],
        mut reactor: Reactor[NoopSink],
        ref token: CancellationToken,
    ) raises:
        var msg = _bytes(String("q"))
        var caught = String("")
        try:
            _ = client.unary_call[_Rt, ProtocolGrpcProto](
                String(_CONFLICT), Span(msg), CallOptions(), _now_us(), reactor, token
            )
        except e:
            caught = String(e)
        var parsed = parse_grpc_error_message(caught)
        assert_equal(Int(parsed[0]), 6, String("D: [grpc:6], raised: ") + caught)
        assert_equal(parsed[1], String("job exists"), "D: message")
        print("  D GrpcClient reads the status of an answer with details PASS")

    def _leg_e_no_details_no_field(mut self, mut http: HttpClient[_Tls]) raises:
        var ok = _raw_send(http, self.port, _WHOAMI, _unary_headers(), _one_byte())
        assert_equal(ok.trailer(String("grpc-status")), String("0"), "E: OK status")
        assert_false(
            ok.trailers.contains(String("grpc-status-details-bin")),
            "E: an OK answer without details sends no details field",
        )
        assert_equal(ok.trailers.len(), 1, "E: the OK trailer holds grpc-status alone")
        var bad = _raw_send(http, self.port, _INVALID, _unary_headers(), _one_byte())
        assert_equal(bad.trailer(String("grpc-status")), String("3"), "E: status")
        assert_equal(
            bad.trailer(String("grpc-message")),
            String("wall time must be positive"),
            "E: message",
        )
        assert_false(
            bad.trailers.contains(String("grpc-status-details-bin")),
            "E: a refusal without details sends no details field",
        )
        assert_equal(bad.trailers.len(), 2, "E: grpc-status and grpc-message alone")
        print("  E no details: no grpc-status-details-bin PASS")


# =============================================================================
# §6 -- the test
# =============================================================================


def test_metadata_and_details_over_live_tls_h2() raises:
    var server = HttpServer[_Probe](
        config=HttpServerConfig.default_ephemeral(),
        router=Router(),
        tls_config=_server_tls_config(),
        grpc=_Probe(),
    )
    var port = server.local_port()
    var loop = _ServeLoop(server^)
    var legs = _Legs(port)
    _serve_while(loop, legs)


def main() raises:
    tls_init()
    test_metadata_and_details_over_live_tls_h2()
    print("PASS grpc test_e2e_grpc_metadata_details")

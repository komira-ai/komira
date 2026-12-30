# =============================================================================
# test_h2_grpc_request_metadata.mojo: a gRPC handler behind the h2 serve loop
# sees the request's metadata, and its status details reach the wire
# =============================================================================
#
# Drives `serve_h2._dispatch_h2_frames` with client frames (HPACK-encoded by a
# client-side encoder, as a peer sends them) and decodes every frame the
# server queued. The service records the `GrpcMetadata` each handler call was
# given.
#
# The serve loop reaches the gRPC seam on two paths, and each is driven for a
# unary and a streaming method:
#   eager     HEADERS carries END_STREAM: the call is dispatched from the
#             header block just decoded.
#   deferred  the body follows in DATA: the header block is held on the
#             pending-request entry until END_STREAM.
#
# What each case catches:
#   metadata      a handler that is given no headers, or the pseudo headers,
#                 or another stream's headers, on either path.
#   continuation  a header field that arrives in a CONTINUATION frame missing
#                 from the metadata (the view is built from the whole block).
#   repeated      a repeated field collapsed to one value.
#   details       a handler's status details not reaching the trailer through
#                 the serve loop, or a trailer field sent when it has none.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from http_core.codec.h2.connection_state import H2ConnectionState
from http_core.codec.h2.frame import (
    FLAG_END_HEADERS,
    FLAG_END_STREAM,
    FRAME_CONTINUATION,
    FRAME_DATA,
    FRAME_HEADERS,
    decode_frame,
    encode_frame_header,
)
from http_core.codec.h2.hpack import HpackDecoder, HpackEncoder, HpackHeader
from http_core.transport.grpc_emit import (
    GRPC_KIND_SERVER_STREAM,
    GRPC_KIND_UNARY,
    GrpcDispatch,
    GrpcResponse,
    GrpcStreamDispatch,
    GrpcStreamResponse,
)
from http_core.transport.grpc_metadata import GrpcMetadata
from http_server.routing import Router
from http_server.serve_h2 import _dispatch_h2_frames


comptime GRPC_CT = "application/grpc"
comptime UNARY_PATH = "/jobs.v1.Jobs/Submit"
comptime STREAM_PATH = "/jobs.v1.Jobs/Watch"
comptime REFUSE_PATH = "/jobs.v1.Jobs/Refuse"


struct _Recorder(GrpcDispatch, GrpcStreamDispatch):
    """Records the metadata of every call. Unary calls to REFUSE_PATH answer
    ALREADY_EXISTS with status details; every other call answers OK with an
    empty body (unary) or no messages (streaming)."""

    var unary_seen: List[GrpcMetadata]
    var stream_seen: List[GrpcMetadata]

    def __init__(out self):
        self.unary_seen = List[GrpcMetadata]()
        self.stream_seen = List[GrpcMetadata]()

    def dispatch_grpc(
        mut self,
        path: String,
        content_type: String,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcResponse:
        self.unary_seen.append(metadata.copy())
        if path == REFUSE_PATH:
            var details: List[UInt8] = [UInt8(0x08), UInt8(0x06)]
            return GrpcResponse(
                List[UInt8](),
                UInt16(200),
                UInt8(6),
                String("job exists"),
                String(GRPC_CT),
                True,
                grpc_status_details=details^,
            )
        return GrpcResponse(
            List[UInt8](), UInt16(200), UInt8(0), String(""), String(GRPC_CT), True
        )

    def dispatch_grpc_stream(
        mut self,
        path: String,
        content_type: String,
        kind: UInt8,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcStreamResponse:
        self.stream_seen.append(metadata.copy())
        return GrpcStreamResponse(
            List[List[UInt8]](), UInt16(200), UInt8(0), String(""), String(GRPC_CT)
        )

    def grpc_stream_kind(self, path: String) -> UInt8:
        if path == STREAM_PATH:
            return GRPC_KIND_SERVER_STREAM
        return GRPC_KIND_UNARY


def _h(name: String, value: String) -> HpackHeader:
    return HpackHeader(name, value)


def _call(path: String, token: String) -> List[HpackHeader]:
    var hs = List[HpackHeader]()
    hs.append(_h(":method", "POST"))
    hs.append(_h(":scheme", "https"))
    hs.append(_h(":path", path))
    hs.append(_h(":authority", "localhost"))
    hs.append(_h("content-type", GRPC_CT))
    hs.append(_h("te", "trailers"))
    hs.append(_h("authorization", String("Bearer ") + token))
    return hs^


def _raw(kind: UInt8, flags: UInt8, sid: Int, payload: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    encode_frame_header(UInt32(len(payload)), kind, flags, UInt32(sid), out)
    for i in range(len(payload)):
        out.append(payload[i])
    return out^


def _msg() -> List[UInt8]:
    """One gRPC envelope: uncompressed, length 1, payload 2A."""
    var m: List[UInt8] = [UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(1), UInt8(0x2A)]
    return m^


struct _Conn(Movable):
    var h2: H2ConnectionState
    var router: Router
    var rpc: _Recorder
    var enc: HpackEncoder
    var dec: HpackDecoder
    var reqs: Int64
    var sent: Int64

    def __init__(out self):
        self.h2 = H2ConnectionState()
        self.h2.mark_preface_ok()
        self.router = Router()
        self.rpc = _Recorder()
        self.enc = HpackEncoder()
        self.dec = HpackDecoder()
        self.reqs = Int64(0)
        self.sent = Int64(0)

    def send(mut self, bytes: List[UInt8]) -> Bool:
        self.h2.append_recv_bytes(Span(bytes))
        return _dispatch_h2_frames(
            self.h2, self.router, self.rpc, self.reqs, self.sent
        )

    def headers(mut self, sid: Int, var hs: List[HpackHeader], end_stream: Bool) -> Bool:
        var flags = FLAG_END_HEADERS
        if end_stream:
            flags = flags | FLAG_END_STREAM
        return self.send(_raw(FRAME_HEADERS, flags, sid, self.enc.encode_block(hs^)))

    def trailer(mut self) raises -> List[HpackHeader]:
        """Decode every queued frame and return the last HEADERS block (the
        gRPC trailer), checking it closes the stream."""
        var bytes = self.h2.take_out_bytes()
        var cursor = 0
        var last = List[HpackHeader]()
        var last_flags = UInt8(0)
        while cursor < len(bytes):
            var res = decode_frame(Span(bytes)[cursor:], 1 << 24)
            assert_equal(Int(res.status), 0, "a queued frame does not decode")
            cursor += res.consumed
            if res.frame.header.kind == FRAME_HEADERS:
                last = self.dec.decode_block(Span(res.frame.payload))
                last_flags = res.frame.header.flags
        assert_equal(Int(last_flags), Int(FLAG_END_HEADERS | FLAG_END_STREAM))
        return last^


def _assert_caller(md: GrpcMetadata, token: String) raises:
    assert_equal(md.get("authorization").value(), String("Bearer ") + token)
    assert_equal(md.get("content-type").value(), GRPC_CT)
    assert_false(Bool(md.get(":path")), "a pseudo header reached the handler")
    assert_false(Bool(md.get(":authority")), "a pseudo header reached the handler")
    assert_equal(len(md), 3, "content-type, te, authorization")


def _value(hs: List[HpackHeader], name: String) -> String:
    for i in range(len(hs)):
        if hs[i].name == name:
            return hs[i].value
    return String("<absent>")


# -----------------------------------------------------------------------------
# Metadata on both dispatch paths
# -----------------------------------------------------------------------------


def test_unary_eager_call_sees_its_metadata() raises:
    var c = _Conn()
    assert_true(c.headers(1, _call(UNARY_PATH, "eager"), True))
    assert_equal(len(c.rpc.unary_seen), 1)
    _assert_caller(c.rpc.unary_seen[0], "eager")


def test_unary_deferred_call_sees_its_metadata() raises:
    var c = _Conn()
    assert_true(c.headers(1, _call(UNARY_PATH, "deferred"), False))
    assert_equal(len(c.rpc.unary_seen), 0, "held until the body ends")
    assert_true(c.send(_raw(FRAME_DATA, FLAG_END_STREAM, 1, _msg())))
    assert_equal(len(c.rpc.unary_seen), 1)
    _assert_caller(c.rpc.unary_seen[0], "deferred")


def test_streaming_calls_see_their_metadata_on_both_paths() raises:
    var c = _Conn()
    assert_true(c.headers(1, _call(STREAM_PATH, "s-eager"), True))
    assert_true(c.headers(3, _call(STREAM_PATH, "s-deferred"), False))
    assert_true(c.send(_raw(FRAME_DATA, FLAG_END_STREAM, 3, _msg())))
    assert_equal(len(c.rpc.unary_seen), 0)
    assert_equal(len(c.rpc.stream_seen), 2)
    _assert_caller(c.rpc.stream_seen[0], "s-eager")
    _assert_caller(c.rpc.stream_seen[1], "s-deferred")


def test_interleaved_streams_each_see_their_own_metadata() raises:
    """Two calls held at once: each handler call gets its own stream's
    headers, not the last block decoded on the connection."""
    var c = _Conn()
    assert_true(c.headers(1, _call(UNARY_PATH, "one"), False))
    assert_true(c.headers(3, _call(UNARY_PATH, "three"), False))
    assert_true(c.send(_raw(FRAME_DATA, FLAG_END_STREAM, 3, _msg())))
    assert_true(c.send(_raw(FRAME_DATA, FLAG_END_STREAM, 1, _msg())))
    assert_equal(len(c.rpc.unary_seen), 2)
    _assert_caller(c.rpc.unary_seen[0], "three")
    _assert_caller(c.rpc.unary_seen[1], "one")


def test_metadata_from_a_continuation_frame() raises:
    """The header block split across HEADERS and CONTINUATION: the
    authorization field, in the second fragment, is in the metadata."""
    var c = _Conn()
    var block = c.enc.encode_block(_call(UNARY_PATH, "split"))
    var cut = len(block) - 4
    var first = List[UInt8]()
    var rest = List[UInt8]()
    for i in range(len(block)):
        if i < cut:
            first.append(block[i])
        else:
            rest.append(block[i])
    assert_true(c.send(_raw(FRAME_HEADERS, FLAG_END_STREAM, 1, first)))
    assert_equal(len(c.rpc.unary_seen), 0, "waits for the CONTINUATION")
    assert_true(c.send(_raw(FRAME_CONTINUATION, FLAG_END_HEADERS, 1, rest)))
    assert_equal(len(c.rpc.unary_seen), 1)
    _assert_caller(c.rpc.unary_seen[0], "split")


def test_repeated_field_keeps_every_value_in_order() raises:
    var c = _Conn()
    var hs = _call(UNARY_PATH, "r")
    hs.append(_h("x-trace", "a"))
    hs.append(_h("x-trace", "b"))
    assert_true(c.headers(1, hs^, True))
    var all = c.rpc.unary_seen[0].get_all("x-trace")
    assert_equal(len(all), 2)
    assert_equal(all[0], "a")
    assert_equal(all[1], "b")


# -----------------------------------------------------------------------------
# Status details through the serve loop
# -----------------------------------------------------------------------------


def test_status_details_reach_the_trailer() raises:
    var c = _Conn()
    assert_true(c.headers(1, _call(REFUSE_PATH, "d"), False))
    assert_true(c.send(_raw(FRAME_DATA, FLAG_END_STREAM, 1, _msg())))
    var t = c.trailer()
    assert_equal(_value(t, "grpc-status"), "6")
    assert_equal(_value(t, "grpc-message"), "job exists")
    # 08 06 is `CAY=` padded; sent unpadded.
    assert_equal(_value(t, "grpc-status-details-bin"), "CAY")


def test_no_details_no_details_field() raises:
    var c = _Conn()
    assert_true(c.headers(1, _call(UNARY_PATH, "n"), True))
    var t = c.trailer()
    assert_equal(len(t), 1, "the trailer holds grpc-status only")
    assert_equal(_value(t, "grpc-status"), "0")
    assert_true(c.headers(3, _call(STREAM_PATH, "n"), True))
    var st = c.trailer()
    assert_equal(len(st), 1, "a stream's trailer holds grpc-status only")
    assert_equal(_value(st, "grpc-status"), "0")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

# =============================================================================
# test_grpc_metadata_and_details.mojo: what a gRPC handler sees of a request's
# headers (`GrpcMetadata`) and the `grpc-status-details-bin` trailer a
# `GrpcResponse` can carry
# =============================================================================
#
# Spec: grpc/doc/PROTOCOL-HTTP2.md. Custom-Metadata is every request header
# that is not a pseudo header; header names are lowercase on HTTP/2, and a
# lookup by name ignores ASCII case. A `-bin` value is base64; implementations
# "MUST accept padded and un-padded values and should emit un-padded values".
# `grpc-status-details-bin` carries the serialized google.rpc.Status bytes.
#
# What each case catches:
#   pseudo        `:method`, `:scheme`, `:path`, `:authority` reaching a
#                 handler as metadata; the entries reordered or dropped.
#   values        `get` answering a later value than the first; `get_all`
#                 losing a repeated value or reordering them.
#   case          a lookup by `Authorization` missing `authorization`.
#   absent        an absent name answering a value or a stale entry.
#   empty, -bin   a field with an empty value read as absent; a `-bin`
#                 value decoded or altered on its way to the handler.
#   unpadded      the details value written padded, or with the url-safe
#                 alphabet (`-_` in place of `+/`), or not base64 at all;
#                 each base64 tail (no padding, one `=`, two `==`) is
#                 written out by hand below, not computed by the encoder
#                 under test.
#   no details    a trailer field sent for a response with no details: the
#                 wire of every existing service must stay byte-for-byte as
#                 it was (the trailer holds `grpc-status` and, when set,
#                 `grpc-message`, nothing else).
#   empty details a present-but-empty details value dropped instead of sent.
#   no trailer    details written into a response that closes without a
#                 gRPC trailer (a Connect-JSON answer).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from http_core.codec.h2.connection_state import H2ConnectionState
from http_core.codec.h2.frame import (
    FLAG_END_HEADERS,
    FLAG_END_STREAM,
    FRAME_DATA,
    FRAME_HEADERS,
    decode_frame,
)
from http_core.codec.h2.hpack import HpackDecoder, HpackHeader
from http_core.codec.h2.stream import STREAM_STATE_OPEN
from http_core.transport import GrpcMetadata
from http_core.transport.grpc_emit import GrpcResponse, emit_grpc_response


comptime GRPC_CT = "application/grpc+proto"


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _h(name: String, value: String) -> HpackHeader:
    return HpackHeader(name, value)


def _request_headers() -> List[HpackHeader]:
    """A gRPC request's decoded header block, pseudo headers first (RFC 9113
    §8.3), as the h2 serve loop holds it."""
    var hs = List[HpackHeader]()
    hs.append(_h(":method", "POST"))
    hs.append(_h(":scheme", "https"))
    hs.append(_h(":path", "/jobs.v1.Jobs/Submit"))
    hs.append(_h(":authority", "localhost"))
    hs.append(_h("content-type", GRPC_CT))
    hs.append(_h("te", "trailers"))
    hs.append(_h("authorization", "Bearer t0k3n"))
    hs.append(_h("x-tenant", "first"))
    hs.append(_h("user-agent", "probe/1"))
    hs.append(_h("x-tenant", "second"))
    return hs^


def _bytes(values: List[Int]) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(len(values)):
        out.append(UInt8(values[i]))
    return out^


def _text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _status_job_exists() -> List[UInt8]:
    """google.rpc.Status{code: 6, message: "job exists"} by hand: field 1
    varint (08 06), field 2 length-delimited (12 0a) + the 10 message bytes.
    14 bytes, so its padded base64 ends in one `=`."""
    var out = _bytes([0x08, 0x06, 0x12, 0x0A])
    var m = _text("job exists")
    for i in range(len(m)):
        out.append(m[i])
    return out^


@fieldwise_init
struct _Frame(Copyable, Movable):
    var kind: UInt8
    var flags: UInt8
    var payload: List[UInt8]


def _frames(raw: List[UInt8]) raises -> List[_Frame]:
    var out = List[_Frame]()
    var cursor = 0
    while cursor < len(raw):
        var res = decode_frame(Span(raw)[cursor:], 16384)
        assert_equal(Int(res.status), 0, "a queued frame does not decode")
        cursor += res.consumed
        out.append(
            _Frame(
                res.frame.header.kind,
                res.frame.header.flags,
                res.frame.payload.copy(),
            )
        )
    return out^


def _open_stream(sid: UInt32) -> H2ConnectionState:
    var h2 = H2ConnectionState()
    _ = h2.get_or_create_stream(sid)
    h2.streams[h2.find_stream_idx(sid)].state = STREAM_STATE_OPEN
    return h2^


def _response(
    grpc_status: UInt8,
    message: String,
    var details: Optional[List[UInt8]],
    emit_trailer: Bool = True,
) -> GrpcResponse:
    """A unary answer with an empty body, as an erroring handler returns."""
    return GrpcResponse(
        List[UInt8](),
        UInt16(200),
        grpc_status,
        message,
        String(GRPC_CT),
        emit_trailer,
        grpc_status_details=details^,
    )


def _trailer(var resp: GrpcResponse) raises -> List[HpackHeader]:
    """Emit `resp` on stream 1 and return its trailing HEADERS block, after
    checking the frame sequence: HEADERS (no END_STREAM), then the trailer
    (END_HEADERS | END_STREAM), and nothing after it."""
    var h2 = _open_stream(UInt32(1))
    var reqs = Int64(0)
    var sent = Int64(0)
    assert_true(emit_grpc_response(h2, UInt32(1), resp^, reqs, sent))
    var fs = _frames(h2.take_out_bytes())
    assert_equal(len(fs), 2, "HEADERS and the trailer: an empty body has no DATA")
    assert_equal(Int(fs[0].kind), Int(FRAME_HEADERS))
    assert_equal(Int(fs[0].flags), Int(FLAG_END_HEADERS))
    assert_equal(Int(fs[1].kind), Int(FRAME_HEADERS))
    assert_equal(Int(fs[1].flags), Int(FLAG_END_HEADERS | FLAG_END_STREAM))
    assert_equal(Int(reqs), 1)
    var dec = HpackDecoder()
    _ = dec.decode_block(Span(fs[0].payload))
    return dec.decode_block(Span(fs[1].payload))


def _names(hs: List[HpackHeader]) -> String:
    var s = String()
    for i in range(len(hs)):
        if i > 0:
            s += ","
        s += hs[i].name
    return s^


def _details_value(var details: List[UInt8]) raises -> String:
    """The `grpc-status-details-bin` value sent for a status-6 answer carrying
    `details`; the trailer must hold exactly the three fields."""
    var t = _trailer(_response(UInt8(6), "job exists", details^))
    assert_equal(
        _names(t), "grpc-status,grpc-message,grpc-status-details-bin"
    )
    assert_equal(t[0].value, "6")
    assert_equal(t[1].value, "job exists")
    return t[2].value


# -----------------------------------------------------------------------------
# GrpcMetadata
# -----------------------------------------------------------------------------


def test_metadata_leaves_out_pseudo_headers_and_keeps_order() raises:
    var md = GrpcMetadata.from_request_headers(_request_headers())
    assert_equal(len(md), 6, "the six regular headers, no pseudo header")
    assert_false(Bool(md.get(":path")), ":path is not metadata")
    assert_false(Bool(md.get(":method")), ":method is not metadata")
    assert_false(Bool(md.get(":authority")), ":authority is not metadata")
    assert_false(Bool(md.get(":scheme")), ":scheme is not metadata")
    assert_equal(md.get("authorization").value(), "Bearer t0k3n")
    assert_equal(md.get("content-type").value(), GRPC_CT)
    assert_equal(md.get("te").value(), "trailers")
    assert_equal(md.get("user-agent").value(), "probe/1")


def test_metadata_get_answers_the_first_value_get_all_every_value() raises:
    var md = GrpcMetadata.from_request_headers(_request_headers())
    assert_equal(md.get("x-tenant").value(), "first")
    var all = md.get_all("x-tenant")
    assert_equal(len(all), 2)
    assert_equal(all[0], "first")
    assert_equal(all[1], "second")
    var one = md.get_all("authorization")
    assert_equal(len(one), 1)
    assert_equal(one[0], "Bearer t0k3n")


def test_metadata_lookup_ignores_the_case_of_the_name() raises:
    var md = GrpcMetadata.from_request_headers(_request_headers())
    assert_equal(md.get("Authorization").value(), "Bearer t0k3n")
    assert_equal(len(md.get_all("X-Tenant")), 2)


def test_metadata_absent_name_and_empty_metadata() raises:
    var md = GrpcMetadata.from_request_headers(_request_headers())
    assert_false(Bool(md.get("cookie")))
    assert_equal(len(md.get_all("cookie")), 0)
    var empty = GrpcMetadata()
    assert_equal(len(empty), 0)
    assert_false(Bool(empty.get("authorization")))
    assert_equal(len(empty.get_all("authorization")), 0)
    var only_pseudo = List[HpackHeader]()
    only_pseudo.append(_h(":method", "POST"))
    only_pseudo.append(_h(":path", "/a.B/C"))
    assert_equal(len(GrpcMetadata.from_request_headers(only_pseudo)), 0)


def test_metadata_empty_value_and_bin_field_read_as_sent() raises:
    """A field sent with an empty value is present (Some("")), not absent;
    a `-bin` field's value is the client's base64 text, not decoded."""
    var hs = List[HpackHeader]()
    hs.append(_h(":path", "/a.B/C"))
    hs.append(_h("x-empty", ""))
    hs.append(_h("trace-bin", "AAEC"))
    var md = GrpcMetadata.from_request_headers(hs)
    assert_equal(len(md), 2)
    assert_true(Bool(md.get("x-empty")), "an empty value is still a field")
    assert_equal(md.get("x-empty").value(), "")
    assert_equal(md.get("trace-bin").value(), "AAEC")


def test_metadata_copy_is_independent_of_its_source() raises:
    """A handler may keep the metadata past the call (to record who called):
    the copy holds the values, not a view into the request's header list."""
    var hs = _request_headers()
    var md = GrpcMetadata.from_request_headers(hs)
    var kept = md.copy()
    hs[6].value = String("Bearer changed")
    _ = md^
    assert_equal(kept.get("authorization").value(), "Bearer t0k3n")


# -----------------------------------------------------------------------------
# grpc-status-details-bin
# -----------------------------------------------------------------------------


def test_details_are_unpadded_standard_base64() raises:
    # 14 bytes: padded base64 would end in one `=`.
    assert_equal(_details_value(_status_job_exists()), "CAYSCmpvYiBleGlzdHM")
    # 9 bytes: a multiple of 3, no padding either way.
    var hello = _bytes([0x08, 0x06, 0x12, 0x05])
    var h = _text("hello")
    for i in range(len(h)):
        hello.append(h[i])
    assert_equal(_details_value(hello^), "CAYSBWhlbGxv")
    # 1 byte: padded base64 would end in `==`.
    assert_equal(_details_value(_bytes([0x00])), "AA")
    # The standard alphabet's 62 and 63 are `+` and `/` (url-safe: `-`, `_`).
    assert_equal(_details_value(_bytes([0xFB, 0xEF, 0xBE])), "++++")
    assert_equal(_details_value(_bytes([0xFB, 0xFF])), "+/8")


def test_details_on_a_success_answer() raises:
    """Details ride the trailer whatever the status; an OK answer has no
    grpc-message, so the trailer holds status and details only."""
    var t = _trailer(_response(UInt8(0), "", _bytes([0x00])))
    assert_equal(_names(t), "grpc-status,grpc-status-details-bin")
    assert_equal(t[1].value, "AA")


def test_empty_details_are_sent_as_an_empty_value() raises:
    """An all-default google.rpc.Status serializes to zero bytes; present but
    empty is still sent."""
    var t = _trailer(_response(UInt8(6), "job exists", List[UInt8]()))
    assert_equal(
        _names(t), "grpc-status,grpc-message,grpc-status-details-bin"
    )
    assert_equal(t[2].value, "")


def test_no_details_leave_the_trailer_as_it_was() raises:
    var err = _trailer(_response(UInt8(3), "bad wall time", None))
    assert_equal(_names(err), "grpc-status,grpc-message")
    assert_equal(err[0].value, "3")
    assert_equal(err[1].value, "bad wall time")
    var ok = _trailer(_response(UInt8(0), "", None))
    assert_equal(_names(ok), "grpc-status")
    # The six-argument constructor every existing service calls: no details.
    var legacy = GrpcResponse(
        List[UInt8](), UInt16(200), UInt8(5), "nope", String(GRPC_CT), True
    )
    assert_false(Bool(legacy.grpc_status_details))
    assert_equal(_names(_trailer(legacy^)), "grpc-status,grpc-message")


def test_details_are_not_written_without_a_trailer() raises:
    """A response that closes without a gRPC trailer (`emit_trailer` False,
    Connect-JSON) has nowhere to carry them: HEADERS and DATA only, and no
    field names the details."""
    var h2 = _open_stream(UInt32(1))
    var reqs = Int64(0)
    var sent = Int64(0)
    var resp = GrpcResponse(
        _text("{}"),
        UInt16(200),
        UInt8(6),
        "",
        String("application/json"),
        False,
        grpc_status_details=_bytes([0x00]),
    )
    assert_true(emit_grpc_response(h2, UInt32(1), resp^, reqs, sent))
    var fs = _frames(h2.take_out_bytes())
    assert_equal(len(fs), 2)
    assert_equal(Int(fs[0].kind), Int(FRAME_HEADERS))
    assert_equal(Int(fs[1].kind), Int(FRAME_DATA))
    assert_equal(Int(fs[1].flags), Int(FLAG_END_STREAM))
    var dec = HpackDecoder()
    var head = dec.decode_block(Span(fs[0].payload))
    assert_equal(_names(head), ":status,content-type,content-length")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()

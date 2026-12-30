# =============================================================================
# src/http_core/tests/test_cov_grpc_emit.mojo
# =============================================================================
#
# The gRPC response emitters of transport/grpc_emit.mojo and
# transport/grpc_timeout.mojo, held here in the package that ships them: each
# emitter writes into an H2ConnectionState and the test decodes the frames it
# queued (no socket, no connect or grpc package).
#
#   * content-type detection: gRPC, gRPC-Web and Connect types match, with or
#     without parameters; anything else does not;
#   * the default dispatch: UNIMPLEMENTED for unary and streaming, unary kind,
#     and a clock that never runs backwards;
#   * emit_grpc_response: HEADERS, DATA, trailer for a success; no DATA for an
#     empty body; grpc-message in the trailer; the non-trailer close;
#   * emit_grpc_stream_response: one DATA frame per message, a close with
#     nothing to send, a message past the frame size or the window deferred
#     with the trailer, and a stream that is not in the table;
#   * the trailers-only closes: plain, with a message, deadline exceeded and a
#     malformed grpc-timeout.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from http_core.codec.h2.connection_state import H2ConnectionState
from http_core.codec.h2.frame import (
    FLAG_END_STREAM,
    FRAME_DATA,
    FRAME_HEADERS,
    decode_frame,
)
from http_core.codec.h2.hpack import HpackDecoder, HpackHeader
from http_core.transport.grpc_emit import (
    GRPC_KIND_UNARY,
    GrpcResponse,
    GrpcStreamResponse,
    NoopGrpcDispatch,
    emit_grpc_response,
    emit_grpc_stream_response,
    emit_grpc_trailers_only,
    is_grpc_content_type,
)
from http_core.transport.grpc_metadata import GrpcMetadata
from http_core.transport.grpc_timeout import (
    emit_grpc_deadline_exceeded,
    emit_grpc_malformed_timeout,
)


@fieldwise_init
struct _Frame(Movable, Deinitable):
    var kind: UInt8
    var flags: UInt8
    var payload: List[UInt8]


def _frame(raw: List[UInt8], target: Int) raises -> _Frame:
    var cursor = 0
    var idx = 0
    while cursor < len(raw):
        var res = decode_frame(Span(raw)[cursor:], 16384)
        if res.status != UInt8(0):
            raise Error("decode_frame failed at " + String(cursor))
        if idx == target:
            var p = List[UInt8]()
            for i in range(len(res.frame.payload)):
                p.append(res.frame.payload[i])
            return _Frame(res.frame.header.kind, res.frame.header.flags, p^)
        cursor = cursor + res.consumed
        idx = idx + 1
    raise Error("frame index " + String(target) + " out of range")


def _count(raw: List[UInt8]) raises -> Int:
    var cursor = 0
    var n = 0
    while cursor < len(raw):
        var res = decode_frame(Span(raw)[cursor:], 16384)
        if res.status != UInt8(0):
            raise Error("decode_frame failed at " + String(cursor))
        cursor = cursor + res.consumed
        n = n + 1
    return n


def _value(headers: List[HpackHeader], name: String) -> String:
    for i in range(len(headers)):
        if String(headers[i].name) == name:
            return String(headers[i].value)
    return String("<absent>")


def _decode(mut dec: HpackDecoder, f: _Frame) raises -> List[HpackHeader]:
    return dec.decode_block(Span(f.payload))


def _conn(stream_id: UInt32) -> H2ConnectionState:
    var h2 = H2ConnectionState()
    _ = h2.get_or_create_stream(stream_id)
    var idx = h2.find_stream_idx(stream_id)
    h2.streams[idx].state = UInt8(3)  # STREAM_STATE_OPEN
    return h2^


def _bytes(n: Int, fill: UInt8) -> List[UInt8]:
    return List[UInt8](length=n, fill=fill)


def _response(
    var body: List[UInt8], status: UInt8, var message: String, trailer: Bool
) -> GrpcResponse:
    return GrpcResponse(
        body^,
        UInt16(200),
        status,
        message^,
        String("application/grpc+proto"),
        trailer,
    )


def test_content_types_of_grpc_and_connect_are_recognised() raises:
    assert_true(is_grpc_content_type(String("application/grpc")))
    assert_true(is_grpc_content_type(String("application/grpc+proto")))
    assert_true(is_grpc_content_type(String("application/grpc-web")))
    assert_true(is_grpc_content_type(String("application/grpc-web+proto")))
    assert_true(is_grpc_content_type(String("application/json")))
    assert_true(is_grpc_content_type(String("application/proto")))
    assert_true(is_grpc_content_type(String("application/connect+json")))
    assert_true(is_grpc_content_type(String("application/connect+proto")))
    assert_true(
        is_grpc_content_type(String("application/grpc; charset=utf-8"))
    )
    assert_false(is_grpc_content_type(String("text/html")))
    assert_false(is_grpc_content_type(String("application/grpcx")))
    assert_false(is_grpc_content_type(String("")))


def test_default_dispatch_answers_unimplemented() raises:
    var d = NoopGrpcDispatch()
    var unary = d.dispatch_grpc(
        String("/p/M"),
        String("application/grpc"),
        GrpcMetadata(),
        List[UInt8](),
    )
    assert_equal(Int(unary.http_status), 200)
    assert_equal(Int(unary.grpc_status), 12)
    assert_equal(unary.grpc_message, String("grpc dispatch not configured"))
    assert_equal(unary.content_type, String("application/grpc+proto"))
    assert_equal(len(unary.body), 0)
    assert_true(unary.emit_trailer)

    var stream = d.dispatch_grpc_stream(
        String("/p/M"),
        String("application/grpc"),
        UInt8(1),
        GrpcMetadata(),
        List[UInt8](),
    )
    assert_equal(Int(stream.http_status), 200)
    assert_equal(Int(stream.grpc_status), 12)
    assert_equal(
        stream.grpc_message, String("grpc stream dispatch not configured")
    )
    assert_equal(stream.content_type, String("application/grpc+proto"))
    assert_equal(len(stream.messages), 0)
    assert_equal(Int(d.grpc_stream_kind(String("/p/M"))), Int(GRPC_KIND_UNARY))


def test_default_clock_never_runs_backwards() raises:
    var d = NoopGrpcDispatch()
    var a = d.grpc_now_ns()
    var b = d.grpc_now_ns()
    assert_true(a > UInt64(0))
    assert_true(b >= a)


def test_unary_success_is_headers_data_trailer() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    var sent = Int64(0)
    var ok = emit_grpc_response(
        h2,
        UInt32(1),
        _response(_bytes(7, UInt8(9)), UInt8(0), String(""), True),
        reqs,
        sent,
    )
    assert_true(ok)
    assert_equal(Int(reqs), 1)
    assert_equal(Int(sent), 7)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 3)
    var dec = HpackDecoder()
    var f0 = _frame(raw, 0)
    assert_equal(Int(f0.kind), Int(FRAME_HEADERS))
    assert_equal(Int(f0.flags & FLAG_END_STREAM), 0)
    var h0 = _decode(dec, f0)
    assert_equal(_value(h0, String(":status")), String("200"))
    assert_equal(
        _value(h0, String("content-type")), String("application/grpc+proto")
    )
    var f1 = _frame(raw, 1)
    assert_equal(Int(f1.kind), Int(FRAME_DATA))
    assert_equal(Int(f1.flags & FLAG_END_STREAM), 0)
    assert_equal(len(f1.payload), 7)
    var f2 = _frame(raw, 2)
    assert_equal(Int(f2.kind), Int(FRAME_HEADERS))
    assert_true((f2.flags & FLAG_END_STREAM) != UInt8(0))
    var t = _decode(dec, f2)
    assert_equal(_value(t, String("grpc-status")), String("0"))
    assert_equal(_value(t, String("grpc-message")), String("<absent>"))


def test_unary_error_has_no_data_and_carries_the_message() raises:
    var h2 = _conn(UInt32(3))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_response(
        h2,
        UInt32(3),
        _response(List[UInt8](), UInt8(5), String("no%20such%20method"), True),
        reqs,
        sent,
    )
    assert_equal(Int(sent), 0)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 2)
    var dec = HpackDecoder()
    _ = _decode(dec, _frame(raw, 0))
    var f1 = _frame(raw, 1)
    assert_equal(Int(f1.kind), Int(FRAME_HEADERS))
    assert_true((f1.flags & FLAG_END_STREAM) != UInt8(0))
    var t = _decode(dec, f1)
    assert_equal(_value(t, String("grpc-status")), String("5"))
    assert_equal(
        _value(t, String("grpc-message")), String("no%20such%20method")
    )


def test_non_trailer_close_with_body_ends_the_stream_on_data() raises:
    var h2 = _conn(UInt32(5))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_response(
        h2,
        UInt32(5),
        _response(_bytes(4, UInt8(1)), UInt8(0), String(""), False),
        reqs,
        sent,
    )
    assert_equal(Int(reqs), 1)
    assert_equal(Int(sent), 4)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 2)
    var dec = HpackDecoder()
    var f0 = _frame(raw, 0)
    assert_equal(Int(f0.flags & FLAG_END_STREAM), 0)
    var h0 = _decode(dec, f0)
    assert_equal(_value(h0, String("content-length")), String("4"))
    assert_equal(_value(h0, String("grpc-status")), String("<absent>"))
    var f1 = _frame(raw, 1)
    assert_equal(Int(f1.kind), Int(FRAME_DATA))
    assert_true((f1.flags & FLAG_END_STREAM) != UInt8(0))
    assert_equal(len(f1.payload), 4)


def test_non_trailer_close_without_body_ends_the_stream_on_headers() raises:
    var h2 = _conn(UInt32(7))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_response(
        h2,
        UInt32(7),
        _response(List[UInt8](), UInt8(0), String(""), False),
        reqs,
        sent,
    )
    assert_equal(Int(sent), 0)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 1)
    var f0 = _frame(raw, 0)
    assert_true((f0.flags & FLAG_END_STREAM) != UInt8(0))
    var dec = HpackDecoder()
    assert_equal(
        _value(_decode(dec, f0), String("content-length")), String("0")
    )


def test_stream_response_sends_one_data_frame_per_message() raises:
    var h2 = _conn(UInt32(1))
    var msgs = List[List[UInt8]]()
    msgs.append(_bytes(3, UInt8(1)))
    msgs.append(_bytes(5, UInt8(2)))
    var reqs = Int64(0)
    var sent = Int64(0)
    var ok = emit_grpc_stream_response(
        h2,
        UInt32(1),
        GrpcStreamResponse(
            msgs^,
            UInt16(200),
            UInt8(0),
            String(""),
            String("application/grpc+proto"),
        ),
        reqs,
        sent,
    )
    assert_true(ok)
    assert_equal(Int(sent), 8)
    assert_equal(Int(reqs), 1)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 4)
    var f1 = _frame(raw, 1)
    assert_equal(Int(f1.kind), Int(FRAME_DATA))
    assert_equal(len(f1.payload), 3)
    var f2 = _frame(raw, 2)
    assert_equal(len(f2.payload), 5)
    assert_equal(Int(f2.flags & FLAG_END_STREAM), 0)
    var dec = HpackDecoder()
    _ = _decode(dec, _frame(raw, 0))
    var t = _decode(dec, _frame(raw, 3))
    assert_equal(_value(t, String("grpc-status")), String("0"))
    assert_equal(h2.streams[h2.find_stream_idx(UInt32(1))].send_window, Int32(65527))


def test_stream_response_with_no_messages_closes_with_the_trailer() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_stream_response(
        h2,
        UInt32(1),
        GrpcStreamResponse(
            List[List[UInt8]](),
            UInt16(200),
            UInt8(12),
            String("nothing%20here"),
            String("application/grpc+proto"),
        ),
        reqs,
        sent,
    )
    assert_equal(Int(sent), 0)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 2)
    var dec = HpackDecoder()
    _ = _decode(dec, _frame(raw, 0))
    var t = _decode(dec, _frame(raw, 1))
    assert_equal(_value(t, String("grpc-status")), String("12"))
    assert_equal(_value(t, String("grpc-message")), String("nothing%20here"))


def test_stream_response_past_the_frame_size_is_deferred_with_its_trailer() raises:
    var h2 = _conn(UInt32(1))
    var msgs = List[List[UInt8]]()
    msgs.append(_bytes(2, UInt8(1)))
    msgs.append(_bytes(h2.max_frame_size_peer + 1, UInt8(2)))
    msgs.append(_bytes(4, UInt8(3)))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_stream_response(
        h2,
        UInt32(1),
        GrpcStreamResponse(
            msgs^,
            UInt16(200),
            UInt8(8),
            String("later"),
            String("application/grpc+proto"),
        ),
        reqs,
        sent,
    )
    # Only the first message went out; no trailer yet, the rest is parked.
    assert_equal(Int(sent), 2)
    assert_equal(Int(reqs), 0)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 2)
    assert_equal(Int(_frame(raw, 1).kind), Int(FRAME_DATA))
    assert_equal(Int(h2.deferred_response_grpc_trailer_status(UInt32(1))), 8)
    assert_equal(
        h2.deferred_response_grpc_trailer_message(UInt32(1)), String("later")
    )
    assert_true(h2.streams[h2.find_stream_idx(UInt32(1))].has_deferred_response_body)


def test_stream_response_past_the_send_window_is_deferred() raises:
    var h2 = _conn(UInt32(1))
    h2.streams[h2.find_stream_idx(UInt32(1))].send_window = Int32(5)
    var msgs = List[List[UInt8]]()
    msgs.append(_bytes(6, UInt8(1)))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_stream_response(
        h2,
        UInt32(1),
        GrpcStreamResponse(
            msgs^,
            UInt16(200),
            UInt8(0),
            String(""),
            String("application/grpc+proto"),
        ),
        reqs,
        sent,
    )
    assert_equal(Int(sent), 0)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 1)
    assert_equal(Int(h2.deferred_response_grpc_trailer_status(UInt32(1))), 0)


def test_stream_response_on_an_unknown_stream_is_deferred_whole() raises:
    # A stream missing from the table has no send window, so nothing fits.
    var h2 = H2ConnectionState()
    var msgs = List[List[UInt8]]()
    msgs.append(_bytes(2, UInt8(1)))
    var reqs = Int64(0)
    var sent = Int64(0)
    _ = emit_grpc_stream_response(
        h2,
        UInt32(9),
        GrpcStreamResponse(
            msgs^,
            UInt16(200),
            UInt8(4),
            String(""),
            String("application/grpc+proto"),
        ),
        reqs,
        sent,
    )
    assert_equal(Int(sent), 0)
    assert_equal(Int(reqs), 0)
    assert_equal(_count(h2.take_out_bytes()), 1)
    assert_equal(Int(h2.deferred_response_grpc_trailer_status(UInt32(9))), 4)


def test_trailers_only_carries_status_and_message_in_one_headers_frame() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    assert_true(
        emit_grpc_trailers_only(
            h2,
            UInt32(1),
            UInt16(200),
            String("application/grpc"),
            UInt8(3),
            String("bad%20input"),
            reqs,
        )
    )
    assert_equal(Int(reqs), 1)
    var raw = h2.take_out_bytes()
    assert_equal(_count(raw), 1)
    var f = _frame(raw, 0)
    assert_true((f.flags & FLAG_END_STREAM) != UInt8(0))
    var dec = HpackDecoder()
    var h = _decode(dec, f)
    assert_equal(_value(h, String(":status")), String("200"))
    assert_equal(_value(h, String("content-type")), String("application/grpc"))
    assert_equal(_value(h, String("grpc-status")), String("3"))
    assert_equal(_value(h, String("grpc-message")), String("bad%20input"))


def test_trailers_only_without_a_message_omits_grpc_message() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    _ = emit_grpc_trailers_only(
        h2,
        UInt32(1),
        UInt16(200),
        String("application/grpc"),
        UInt8(0),
        String(""),
        reqs,
    )
    var dec = HpackDecoder()
    var h = _decode(dec, _frame(h2.take_out_bytes(), 0))
    assert_equal(_value(h, String("grpc-status")), String("0"))
    assert_equal(_value(h, String("grpc-message")), String("<absent>"))


def test_deadline_exceeded_is_status_4_with_the_fixed_message() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    assert_true(
        emit_grpc_deadline_exceeded(
            h2, UInt32(1), String("application/grpc+proto; x=y"), reqs
        )
    )
    assert_equal(Int(reqs), 1)
    var dec = HpackDecoder()
    var h = _decode(dec, _frame(h2.take_out_bytes(), 0))
    assert_equal(_value(h, String(":status")), String("200"))
    assert_equal(
        _value(h, String("content-type")), String("application/grpc+proto")
    )
    assert_equal(_value(h, String("grpc-status")), String("4"))
    assert_equal(
        _value(h, String("grpc-message")), String("context deadline exceeded")
    )


def test_malformed_timeout_is_status_13_with_the_reason() raises:
    var h2 = _conn(UInt32(1))
    var reqs = Int64(0)
    assert_true(
        emit_grpc_malformed_timeout(
            h2, UInt32(1), String("application/grpc"), String("too short"), reqs
        )
    )
    var dec = HpackDecoder()
    var h = _decode(dec, _frame(h2.take_out_bytes(), 0))
    assert_equal(_value(h, String(":status")), String("400"))
    assert_equal(_value(h, String("grpc-status")), String("13"))
    assert_equal(
        _value(h, String("grpc-message")),
        String("malformed grpc-timeout: too short"),
    )


def main() raises:
    test_content_types_of_grpc_and_connect_are_recognised()
    test_default_dispatch_answers_unimplemented()
    test_default_clock_never_runs_backwards()
    test_unary_success_is_headers_data_trailer()
    test_unary_error_has_no_data_and_carries_the_message()
    test_non_trailer_close_with_body_ends_the_stream_on_data()
    test_non_trailer_close_without_body_ends_the_stream_on_headers()
    test_stream_response_sends_one_data_frame_per_message()
    test_stream_response_with_no_messages_closes_with_the_trailer()
    test_stream_response_past_the_frame_size_is_deferred_with_its_trailer()
    test_stream_response_past_the_send_window_is_deferred()
    test_stream_response_on_an_unknown_stream_is_deferred_whole()
    test_trailers_only_carries_status_and_message_in_one_headers_frame()
    test_trailers_only_without_a_message_omits_grpc_message()
    test_deadline_exceeded_is_status_4_with_the_fixed_message()
    test_malformed_timeout_is_status_13_with_the_reason()

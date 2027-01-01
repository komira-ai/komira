# =============================================================================
# aws_core/tests/test_aws_streaming.mojo
# =============================================================================
#
# The streaming transport (aws_stream.mojo) end to end over http_client and
# a scripted connector (http_core's ScriptedConnector): no socket, no
# network. Each request is signed at a fixed clock and sent once, on the
# reactor of a `BlockingRuntime` the test builds as its caller.
#
# Rows: a response body larger than the client's response cap passes whole
# in pieces of the window's size, while the buffered transport refuses the
# same answer; at most N pieces are held at once, and one more is refused
# by name without losing a byte; a request body larger than the cap goes out
# in pieces, with the Content-Length and payload hash it was given; an
# error answer is read whole up to the cap, and refused past it; and the
# refusals: a streamed body signed `.hashed()`, a body of unknown length,
# and a request that carries bytes of its own beside the streamed body; and
# an S3 Express session's token sent as `x-amz-s3session-token`, an STS
# token as `X-Amz-Security-Token`.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_raises, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AwsConnectorTransport,
    AwsCredential,
    AwsEndpoint,
    AwsPayloadSigning,
    AwsStreamingResponse,
    AwsStreamingTransport,
    CredentialHttpRequest,
    FixedClock,
    Header,
    aws_response_error_code,
    send_sigv4_signed_streaming_request,
)
from http_client.body import EmptyBody, RequestBody
from http_client.body_pieces import BodyPieceWindow
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime _RT = BlockingRuntime[NoopSink]
"""The runtime of each test: a synchronous caller's."""
comptime _T0 = 1_790_000_000  # 2026-09-21T14:13:20Z
comptime _CAP = 64 * 1024
"""The response cap of every client here: smaller than each body that
passes in pieces."""
comptime _SHA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"


struct Source(RequestBody, Movable, Deinitable):
    """A request body served in pieces from `data`; each piece's size is
    added to `drawn`. `known` False answers an unknown length."""

    var data: List[UInt8]
    var at: Int
    var known: Bool
    var drawn: ArcPointer[List[Int]]

    def __init__(
        out self, var data: List[UInt8], known: Bool, drawn: ArcPointer[List[Int]]
    ):
        self.data = data^
        self.at = 0
        self.known = known
        self.drawn = drawn

    def content_length(self) -> Int:
        return len(self.data) if self.known else -1

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) -> Int:
        var n = min(len(dst), len(self.data) - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        if n > 0:
            self.drawn[].append(n)
        return n

    def replayable(self) -> Bool:
        return False

    def rewind(mut self) raises:
        raise Error("a test source is read once")


def _runtime() raises -> _RT:
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _pattern(n: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 13 + i // 509) % 256))
    return out^


def _answer(status: Int, reason: String, body: List[UInt8]) -> List[UInt8]:
    var out = _bytes(
        String("HTTP/1.1 ")
        + String(status)
        + " "
        + reason
        + "\r\nContent-Length: "
        + String(len(body))
        + "\r\nConnection: close\r\n\r\n"
    )
    out.extend(Span(body))
    return out^


def _config() -> HttpClientConfig:
    var c = HttpClientConfig.defaults()
    c.max_response_body_bytes = _CAP
    return c


def _transport(
    var wire: List[UInt8],
) raises -> AwsStreamingTransport[ScriptedConnector]:
    return AwsStreamingTransport[ScriptedConnector](
        _config(),
        ScriptedConnector.with_stream(ScriptedStream.from_read_script(wire^)),
    )


def _cred() -> AwsCredential:
    return AwsCredential(
        String("AKIDEXAMPLE"),
        String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
        String(""),
    )


def _endpoint() raises -> AwsEndpoint:
    return AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("test"))


def _get(
    mut t: AwsStreamingTransport[ScriptedConnector],
    mut reactor: Reactor[NoopSink],
) raises -> AwsStreamingResponse[ScriptedStream]:
    var clock = FixedClock(_T0)
    return send_sigv4_signed_streaming_request[_RT](
        t,
        clock,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/key"),
        String(""),
        EmptyBody.new(),
        List[Header](),
        AwsPayloadSigning.hashed(),
        reactor,
    )


def _read_all(
    mut t: AwsStreamingTransport[ScriptedConnector],
    mut reactor: Reactor[NoopSink],
    mut resp: AwsStreamingResponse[ScriptedStream],
    mut window: BodyPieceWindow,
    mut sizes: List[Int],
) raises -> List[UInt8]:
    var out = List[UInt8]()
    while True:
        var got = t.next_piece[_RT](resp, window, reactor)
        if not got:
            break
        var piece = got.take()
        assert_true(window.held() <= window.pieces())
        sizes.append(len(piece))
        out.extend(piece.bytes())
        window.give_back(piece^)
    return out^


def test_a_response_body_larger_than_the_cap_passes_in_pieces() raises:
    var rt = _runtime()
    var data = _pattern(300_000)
    # The cap is real: the buffered transport refuses the same answer.
    var buffered = AwsConnectorTransport[ScriptedConnector](
        _config(),
        ScriptedConnector.with_stream(
            ScriptedStream.from_read_script(_answer(200, "OK", data))
        ),
    )
    var req = CredentialHttpRequest(
        String("GET"), String("http"), String("127.0.0.1"), 9000, String("/k")
    )
    with assert_raises(contains="BODY_TOO_LARGE"):
        _ = buffered.send[_RT](req, rt.reactor())

    var t = _transport(_answer(200, "OK", data))
    var resp = _get(t, rt.reactor())
    assert_equal(resp.status, 200)
    assert_false(resp.is_error())
    assert_equal(resp.header(String("content-length")), String("300000"))
    var window = BodyPieceWindow(pieces=4, piece_bytes=32_768)
    var sizes = List[Int]()
    assert_true(_read_all(t, rt.reactor(), resp, window, sizes) == data)
    assert_equal(resp.delivered_bytes(), 300_000)
    # Nine full pieces of 32 KiB, then the last 5,088 bytes.
    assert_equal(len(sizes), 10)
    for i in range(9):
        assert_equal(sizes[i], 32_768)
    assert_equal(sizes[9], 300_000 - 9 * 32_768)
    assert_equal(window.held(), 0)


def test_at_most_n_pieces_are_held_at_once() raises:
    var rt = _runtime()
    var data = _pattern(200_000)
    var t = _transport(_answer(200, "OK", data))
    var resp = _get(t, rt.reactor())
    var window = BodyPieceWindow(pieces=2, piece_bytes=50_000)
    var p1_got = t.next_piece[_RT](resp, window, rt.reactor())
    var p1 = p1_got.take()
    var p2_got = t.next_piece[_RT](resp, window, rt.reactor())
    var p2 = p2_got.take()
    assert_equal(window.held(), 2)
    with assert_raises(
        contains=(
            "all 2 pieces of the body window are held: give one back"
            " before reading the next"
        )
    ):
        _ = t.next_piece[_RT](resp, window, rt.reactor())
    assert_equal(window.held(), 2)
    assert_equal(resp.delivered_bytes(), 100_000)
    var out = List[UInt8]()
    out.extend(p1.bytes())
    out.extend(p2.bytes())
    window.give_back(p1^)
    var sizes = List[Int]()
    out.extend(_read_all(t, rt.reactor(), resp, window, sizes))
    window.give_back(p2^)
    assert_equal(window.held(), 0)
    assert_true(out == data)
    assert_equal(len(sizes), 2)


def test_a_request_body_larger_than_the_cap_goes_out_in_pieces() raises:
    var rt = _runtime()
    var data = _pattern(200_000)
    var drawn = ArcPointer(List[Int]())
    var wire = ArcPointer(List[UInt8]())
    var t = AwsStreamingTransport[ScriptedConnector](
        _config(),
        ScriptedConnector.with_stream(
            ScriptedStream.from_read_script_with_capture(
                _answer(200, "OK", List[UInt8]()), wire
            )
        ),
    )
    var clock = FixedClock(_T0)
    var resp = send_sigv4_signed_streaming_request[_RT](
        t,
        clock,
        String("PUT"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/key"),
        String("application/octet-stream"),
        Source(data.copy(), True, drawn),
        List[Header](),
        AwsPayloadSigning.precomputed(String(_SHA)),
        rt.reactor(),
    )
    assert_equal(resp.status, 200)
    # Drawn in pieces, never whole.
    assert_true(len(drawn[]) > 1)
    var total = 0
    for i in range(len(drawn[])):
        assert_true(drawn[][i] < len(data))
        total += drawn[][i]
    assert_equal(total, 200_000)
    # On the wire: one Content-Length, the length of the body; the hash
    # it was signed with; then the body, byte for byte.
    var sent = wire[].copy()
    var head_end = -1
    for i in range(len(sent) - 3):
        if (
            sent[i] == 13
            and sent[i + 1] == 10
            and sent[i + 2] == 13
            and sent[i + 3] == 10
        ):
            head_end = i + 4
            break
    assert_true(head_end > 0)
    var head = String(unsafe_from_utf8=Span(sent)[0:head_end]).lower()
    assert_true(head.startswith("put /bucket/key http/1.1\r\n"))
    assert_equal(head.count("content-length:"), 1)
    assert_true("content-length: 200000\r\n" in head)
    assert_true(("x-amz-content-sha256: " + String(_SHA) + "\r\n") in head)
    assert_true("authorization: aws4-hmac-sha256 credential=akidexample/" in head)
    assert_equal(len(sent) - head_end, 200_000)
    var body = List[UInt8]()
    body.extend(Span(sent)[head_end:])
    assert_true(body == data)
    # An answer with no body gives no piece.
    var window = BodyPieceWindow(pieces=1, piece_bytes=16)
    assert_false(t.next_piece[_RT](resp, window, rt.reactor()))


def _signed_head(s3express_session: Bool) raises -> String:
    """The head of a GET sent with a credential that carries a token,
    lower-cased."""
    var rt = _runtime()
    var wire = ArcPointer(List[UInt8]())
    var t = AwsStreamingTransport[ScriptedConnector](
        _config(),
        ScriptedConnector.with_stream(
            ScriptedStream.from_read_script_with_capture(
                _answer(200, "OK", List[UInt8]()), wire
            )
        ),
    )
    var clock = FixedClock(_T0)
    _ = send_sigv4_signed_streaming_request[_RT](
        t,
        clock,
        String("GET"),
        AwsCredential(
            String("AKIDEXAMPLE"),
            String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            String("TOKEN"),
        ),
        String("us-east-1"),
        String("s3express"),
        _endpoint(),
        String("/bucket/key"),
        String(""),
        EmptyBody.new(),
        List[Header](),
        AwsPayloadSigning.hashed(),
        rt.reactor(),
        s3express_session=s3express_session,
    )
    return String(unsafe_from_utf8=Span(wire[])).lower()


def test_a_session_token_is_sent_as_the_s3express_header() raises:
    var session = _signed_head(True)
    assert_true("x-amz-s3session-token: token\r\n" in session, session)
    assert_false("x-amz-security-token" in session, session)
    var sts = _signed_head(False)
    assert_true("x-amz-security-token: token\r\n" in sts, sts)
    assert_false("x-amz-s3session-token" in sts, sts)


def test_an_error_answer_is_read_whole_up_to_the_cap() raises:
    var rt = _runtime()
    var xml = _bytes(
        "<Error><Code>AccessDenied</Code><Message>no</Message></Error>"
    )
    var t = _transport(_answer(403, "Forbidden", xml))
    var resp = _get(t, rt.reactor())
    assert_true(resp.is_error())
    var res = resp.error_result()
    assert_equal(res.status, 403)
    assert_true(res.body == xml)
    assert_equal(aws_response_error_code(res), String("AccessDenied"))
    # Its body was read whole: there is no piece to read.
    var window = BodyPieceWindow(pieces=1, piece_bytes=16)
    assert_false(t.next_piece[_RT](resp, window, rt.reactor()))
    assert_equal(window.held(), 0)

    # An error body past the cap is refused, not read.
    var big = _transport(_answer(500, "Internal Server Error", _pattern(_CAP + 1)))
    with assert_raises(contains="BODY_TOO_LARGE"):
        _ = _get(big, rt.reactor())


def test_a_success_has_no_error_result() raises:
    var rt = _runtime()
    var t = _transport(_answer(200, "OK", _bytes("ok")))
    var resp = _get(t, rt.reactor())
    with assert_raises(contains="a 200 answer is not an error"):
        _ = resp.error_result()


def test_the_refusals() raises:
    var rt = _runtime()
    var clock = FixedClock(_T0)
    var drawn = ArcPointer(List[Int]())
    # A streamed body cannot be hashed by a builder that never holds it.
    var t1 = _transport(_answer(200, "OK", List[UInt8]()))
    with assert_raises(
        contains=(
            "a streamed request body is signed .unsigned() or .precomputed(),"
            " never .hashed()"
        )
    ):
        _ = send_sigv4_signed_streaming_request[_RT](
            t1,
            clock,
            String("PUT"),
            _cred(),
            String("us-east-1"),
            String("s3"),
            _endpoint(),
            String("/bucket/key"),
            String(""),
            Source(_pattern(10), True, drawn),
            List[Header](),
            AwsPayloadSigning.hashed(),
            rt.reactor(),
        )
    # A body of unknown length: S3 takes no chunked PUT.
    var t2 = _transport(_answer(200, "OK", List[UInt8]()))
    with assert_raises(
        contains="a streamed request body states its length; this one does not"
    ):
        _ = send_sigv4_signed_streaming_request[_RT](
            t2,
            clock,
            String("PUT"),
            _cred(),
            String("us-east-1"),
            String("s3"),
            _endpoint(),
            String("/bucket/key"),
            String(""),
            Source(_pattern(10), False, drawn),
            List[Header](),
            AwsPayloadSigning.unsigned(),
            rt.reactor(),
        )
    # A request that carries bytes of its own beside the streamed body.
    var t3 = _transport(_answer(200, "OK", List[UInt8]()))
    var req = CredentialHttpRequest(
        String("PUT"), String("http"), String("127.0.0.1"), 9000, String("/k")
    )
    req.body = _bytes("abc")
    with assert_raises(
        contains="a streamed request carries its body in the stream, not in the request"
    ):
        _ = t3.send[_RT](req, EmptyBody.new(), rt.reactor())
    # Nothing was drawn from a refused body.
    assert_equal(len(drawn[]), 0)


def main() raises:
    test_a_response_body_larger_than_the_cap_passes_in_pieces()
    test_at_most_n_pieces_are_held_at_once()
    test_a_request_body_larger_than_the_cap_goes_out_in_pieces()
    test_a_session_token_is_sent_as_the_s3express_header()
    test_an_error_answer_is_read_whole_up_to_the_cap()
    test_a_success_has_no_error_result()
    test_the_refusals()

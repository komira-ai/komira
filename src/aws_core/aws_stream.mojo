# =============================================================================
# aws_core/aws_stream.mojo -- the streaming transport
# =============================================================================
#
# `AwsConnectorTransport` (aws_send.mojo) reads every response body whole, up
# to the caller's `HttpClientConfig.max_response_body_bytes`, and takes the
# request body as bytes. `AwsStreamingTransport` is the same transport for a
# body of any size: the request body is a http_client `RequestBody` the HTTP
# client draws from in pieces as it writes the wire, and the response body is
# read in the pieces of a caller's `BodyPieceWindow` (http_client's
# body_pieces.mojo), at most `window.pieces()` of them held at once.
#
# A request body states its length (`content_length() >= 0`): S3 takes no
# chunked upload. The length is the request's one Content-Length; the
# request's own bytes are empty, and a request that carries some is refused.
#
# AN ANSWER THAT IS NOT A 2XX IS READ WHOLE, up to the caller's cap, so its
# error document can be read (`error_result()`, `aws_response_error_code`);
# past the cap it is refused with `HttpError[BODY_TOO_LARGE]`. A 2XX is not
# capped: its body passes in pieces, whatever its size. The connection is the
# response's: it closes when the response is dropped.
#
# `send_sigv4_signed_streaming_request` signs one request and sends it. The
# builder signs the payload hash it is given and never sees the body, so a
# streamed body is signed `.unsigned()` or `.precomputed(hex)`; `.hashed()`
# is refused for a body that is not empty (it would sign the hash of no
# bytes).
#
# NO ATTEMPT IS RETRIED HERE. A streamed request body is drawn as it is sent
# and is not there to send twice, and a response body handed out in pieces
# cannot be taken back; so the caller, which can open its body again, decides
# whether to send again (the retry classifier and loop of aws_retry.mojo and
# retry take an `AwsAttempt` read from `error_result()`).
#
# WHOSE REACTOR. `send`, `next_piece` and `send_sigv4_signed_streaming_request`
# each have a form that takes `[RT: Runtime]` and `mut reactor:
# Reactor[RT.Sink]`, the caller's, and starts no runtime; the form without a
# reactor runs on a `BlockingRuntime` the transport builds at its first such
# send (aws_send.mojo's module header). A body is read on the reactor its
# send ran on: `next_piece` without a reactor refuses a body whose send ran
# on the caller's (`AWS_STREAM_READ_ON_ITS_REACTOR`). Each call blocks its
# thread until its bytes arrive. The request deadline of the caller's config
# (`request_timeout_us`) bounds the whole exchange, the last piece of the body
# included.
# =============================================================================

from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_client.body import RequestBody
from http_client.body_pieces import (
    BODY_PIECES_NO_TOTAL_CAP,
    BodyPiece,
    BodyPieceReader,
    BodyPieceWindow,
)
from http_client.client import (
    HttpClient,
    HttpClientConfig,
    build_streaming_request,
)
from http_client.error import HTTP_ERROR_NONE
from http_client.header_map import HeaderMap
from http_client.response_body import RecvRingBody, collect_body
from http_core.transport.io_stream import Connector, IoStream
from std.builtin.swap import swap
from std.memory import ArcPointer

from .aws_codec import aws_is_error_status
from .aws_request import HttpResult
from .aws_send import _http_method, _url_of
from .credential import AwsCredential
from .credential_transport import CredentialHttpRequest
from .endpoint import AwsEndpoint
from .signed_request import AwsPayloadSigning, build_sigv4_signed_request
from .sigv4 import Header
from .sources import AwsClock


comptime AWS_STREAM_READ_ON_ITS_REACTOR = (
    "a streamed body is read on the reactor its send ran on: this one's send"
    " ran on the caller's reactor, so read it with next_piece[RT](resp,"
    " window, reactor)"
)
"""What `AwsStreamingTransport.next_piece` without a reactor raises for a
body whose send ran on the caller's reactor."""


struct AwsStreamingResponse[S: IoStream](Movable, Deinitable):
    """One answer of `AwsStreamingTransport.send`: its status and headers,
    and either its body to read in pieces (a 2xx) or its error body, read
    whole (any other status)."""

    var status: Int
    var _head: HttpResult
    var _reader: Optional[BodyPieceReader[Self.S]]
    # Whether the send ran on the caller's reactor (`send[RT]`), not the
    # transport's own runtime: `next_piece` without a reactor refuses it.
    var _on_callers_reactor: Bool

    def __init__(
        out self,
        var head: HttpResult,
        var reader: Optional[BodyPieceReader[Self.S]],
    ):
        self.status = head.status
        self._head = head^
        self._reader = reader^
        self._on_callers_reactor = False

    def header(self, name: String) -> String:
        """The first value of `name` (case-insensitive), "" when absent."""
        return self._head.header(name)

    def is_error(self) -> Bool:
        """Whether the status is not a 2xx."""
        return aws_is_error_status(self.status)

    def error_result(self) raises -> HttpResult:
        """The failed answer, its error body read whole, as the buffered
        transport returns it. Refuses a 2xx, whose body is read in pieces."""
        if not self.is_error():
            raise Error(
                String("a ")
                + String(self.status)
                + " answer is not an error: read its body in pieces"
            )
        return self._head.copy()

    def delivered_bytes(self) -> Int:
        """The body bytes handed out in pieces so far."""
        if self._reader:
            return self._reader.value().delivered_bytes()
        return 0


struct AwsStreamingTransport[C: Connector](Movable, Deinitable):
    """The streaming transport over http_client: one `HttpClient` on the
    connector it is given, on the caller's reactor or, for the forms without
    one, on a `BlockingRuntime` of its own built at its first such send
    (module header). Building the transport starts no runtime."""

    var _client: HttpClient[Self.C]
    # The runtime of the forms without a reactor: None until the first
    # `send` without one.
    var _rt: Optional[BlockingRuntime[NoopSink]]
    var _error_cap: Int
    var _outcome: UInt8

    def __init__(out self, config: HttpClientConfig, var connector: Self.C) raises:
        """A client from the caller's `config`, whose response cap bounds
        an error body; a 2xx body passes in pieces, uncapped."""
        self._error_cap = config.max_response_body_bytes
        var streaming = config
        streaming.max_response_body_bytes = BODY_PIECES_NO_TOTAL_CAP
        self._client = HttpClient[Self.C](streaming, connector^)
        self._rt = None
        self._outcome = HTTP_ERROR_NONE

    def set_test_clock(mut self, clock_cell: ArcPointer[Int]):
        """Drive this transport's request deadline from `clock_cell`
        (microseconds) instead of the system clock; see
        `HttpClient.set_test_clock`. Production code never calls this."""
        self._client.set_test_clock(clock_cell)

    def last_outcome(self) -> UInt8:
        """How the last `send` failed, as the `HttpError` kind its client
        recorded (`HttpClient.last_send_outcome`): CONNECT_FAILED or
        URL_INVALID when the request never left, STALLED when it was sent
        and no byte of an answer arrived before the deadline. NONE when the
        send succeeded, was refused before the client sent it, or failed
        any other way, an error answer cut short included."""
        return self._outcome

    def send[B: RequestBody](
        mut self, req: CredentialHttpRequest, var body: B
    ) raises -> AwsStreamingResponse[Self.C.Stream]:
        """`send[RT]` on a `BlockingRuntime` of this transport's own, built
        at the first call; the build raises `NestedRuntimeError` on a thread
        that drives a runtime. Read the body with `next_piece` without a
        reactor."""
        if not self._rt:
            self._rt = BlockingRuntime[NoopSink].new(
                NoopSink(_placeholder=UInt8(0))
            )
        var rt = self._rt.take()
        try:
            var resp = self.send[BlockingRuntime[NoopSink]](
                req, body^, rt.reactor()
            )
            resp._on_callers_reactor = False
            self._rt = rt^
            return resp^
        except e:
            self._rt = rt^
            raise e^

    def send[
        B: RequestBody, //, RT: Runtime
    ](
        mut self,
        req: CredentialHttpRequest,
        var body: B,
        mut reactor: Reactor[RT.Sink],
    ) raises -> AwsStreamingResponse[Self.C.Stream]:
        """Send `req` on `reactor`, the reactor of the caller's runtime `RT`,
        its body drawn from `body` in pieces, and return the answer once its
        head arrives (module header). Read the body with `next_piece[RT]` on
        the same reactor. Refuses a request that carries bytes of its own
        and a body of unknown length. Raises when no answer arrives
        (`last_outcome` says how)."""
        self._outcome = HTTP_ERROR_NONE
        if len(req.body) > 0:
            raise Error(
                "a streamed request carries its body in the stream, not in"
                " the request"
            )
        if body.content_length() < 0:
            raise Error(
                "a streamed request body states its length; this one does not"
            )
        var headers = HeaderMap()
        for i in range(len(req.headers)):
            # The body states the one Content-Length the head carries.
            if req.headers[i].name.lower() == "content-length":
                continue
            headers.append(req.headers[i].name.copy(), req.headers[i].value.copy())
        var creq = build_streaming_request[B](
            _http_method(req.method), _url_of(req), headers^, body^
        )
        var answered = False
        try:
            var resp = self._client.send[RT, B](creq^, reactor)
            answered = True
            var status = Int(resp.status)
            var entries = resp.headers.entries()
            var reader = Optional[BodyPieceReader[Self.C.Stream]]()
            var error_body = List[UInt8]()
            if aws_is_error_status(status):
                resp.body.set_max_body_bytes(self._error_cap)
                var tok = CancellationToken.never()
                error_body = collect_body[RT, Self.C.Stream](
                    resp.body, reactor, tok
                )
            else:
                # The body leaves the response by a swap with an empty one.
                var body = RecvRingBody[Self.C.Stream].from_buffered_bytes(
                    List[UInt8]()
                )
                swap(body, resp.body)
                reader = BodyPieceReader[Self.C.Stream](body^)
            var head = HttpResult(status, error_body^)
            for i in range(len(entries)):
                head.add_header(entries[i].name.copy(), entries[i].value.copy())
            var out = AwsStreamingResponse[Self.C.Stream](head^, reader^)
            out._on_callers_reactor = True
            return out^
        except e:
            if not answered:
                self._outcome = self._client.last_send_outcome()
            raise e^

    def next_piece(
        mut self,
        mut resp: AwsStreamingResponse[Self.C.Stream],
        mut window: BodyPieceWindow,
    ) raises -> Optional[BodyPiece]:
        """`next_piece[RT]` on this transport's own `BlockingRuntime`, the
        one `send` without a reactor ran on: None at once for an error
        answer, whose body was read whole. Refuses, reading nothing, a body
        whose send ran on the caller's reactor
        (`AWS_STREAM_READ_ON_ITS_REACTOR`)."""
        if not resp._reader:
            return None
        if resp._on_callers_reactor or not self._rt:
            raise Error(AWS_STREAM_READ_ON_ITS_REACTOR)
        var rt = self._rt.take()
        try:
            var piece = self.next_piece[BlockingRuntime[NoopSink]](
                resp, window, rt.reactor()
            )
            self._rt = rt^
            return piece^
        except e:
            self._rt = rt^
            raise e^

    def next_piece[
        RT: Runtime
    ](
        mut self,
        mut resp: AwsStreamingResponse[Self.C.Stream],
        mut window: BodyPieceWindow,
        mut reactor: Reactor[RT.Sink],
    ) raises -> Optional[BodyPiece]:
        """The next piece of `resp`'s body, lent from `window`, read on
        `reactor`, the reactor its send ran on, or None at its end (and at
        once for an error answer, whose body was read whole). Raises,
        reading nothing, when every piece of `window` is held; raises the
        body's error when a read fails."""
        if not resp._reader:
            return None
        var tok = CancellationToken.never()
        return resp._reader.value().next_piece[RT](window, reactor, tok)


def send_sigv4_signed_streaming_request[
    C: Connector, K: AwsClock, B: RequestBody
](
    mut transport: AwsStreamingTransport[C],
    mut clock: K,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    var body: B,
    extra: List[Header],
    payload: AwsPayloadSigning,
    s3express_session: Bool = False,
) raises -> AwsStreamingResponse[C.Stream]:
    """Sign `method uri` for (`region`, `service`) with `cred` at `clock`'s
    time, with `payload` as its payload hash, and send it once through
    `transport`, its body drawn from `body` (module header).
    `s3express_session` states that `cred` is an S3 Express One Zone
    session, whose token is sent as `x-amz-s3session-token` rather than
    `X-Amz-Security-Token`, as `build_sigv4_signed_request` signs it. Refuses
    `.hashed()` for a body that is not empty, and what
    `AwsStreamingTransport.send` refuses."""
    var req = _streaming_request(
        clock,
        method,
        cred,
        region,
        service,
        endpoint,
        uri,
        content_type,
        body.content_length(),
        extra,
        payload,
        s3express_session,
    )
    return transport.send(req, body^)


def send_sigv4_signed_streaming_request[
    C: Connector, K: AwsClock, B: RequestBody, //, RT: Runtime
](
    mut transport: AwsStreamingTransport[C],
    mut clock: K,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    var body: B,
    extra: List[Header],
    payload: AwsPayloadSigning,
    mut reactor: Reactor[RT.Sink],
    s3express_session: Bool = False,
) raises -> AwsStreamingResponse[C.Stream]:
    """`send_sigv4_signed_streaming_request` sent on `reactor`, the reactor
    of the caller's runtime `RT` (`AwsStreamingTransport.send[RT]`); read
    the body with `next_piece[RT]` on the same reactor. It starts no
    runtime. Signed and refused exactly as the form without a reactor is."""
    var req = _streaming_request(
        clock,
        method,
        cred,
        region,
        service,
        endpoint,
        uri,
        content_type,
        body.content_length(),
        extra,
        payload,
        s3express_session,
    )
    return transport.send[RT](req, body^, reactor)


def _streaming_request[K: AwsClock](
    mut clock: K,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body_length: Int,
    extra: List[Header],
    payload: AwsPayloadSigning,
    s3express_session: Bool,
) raises -> CredentialHttpRequest:
    """The signed head of a streamed request whose body is `body_length`
    bytes, its payload hash `payload`. Refuses `.hashed()` for a body that
    is not empty."""
    if payload.is_hashed() and body_length != 0:
        raise Error(
            "a streamed request body is signed .unsigned() or .precomputed(),"
            " never .hashed(): the request builder never holds its bytes"
        )
    var none = List[UInt8]()
    return build_sigv4_signed_request(
        method,
        cred,
        region,
        service,
        endpoint,
        uri,
        content_type,
        Span(none),
        extra,
        clock,
        payload,
        s3express_session,
    )

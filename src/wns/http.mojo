# =============================================================================
# wns/http.mojo -- `WnsHttpTransport`: the wakes and the token requests
#   over http_client.
# =============================================================================
#
# One type is both transports a `WnsProvider` takes: a `WnsTransport`
# (`post_wake`, the raw notification of request.mojo) and oauth's
# `TokenEndpointTransport` (`post_form`, the token request). A caller makes
# two, one for the token source and one for the provider, each over its own
# `HttpClient`.
#
#   post_wake:  POST <channel URI>, with `Authorization: Bearer <token>`,
#               `Content-Type: application/octet-stream`, `X-WNS-Type:
#               wns/raw`, `X-WNS-Cache-Policy: cache`, `X-WNS-TTL: 3600`
#               and the body; it answers the status.
#   post_form:  POST <token endpoint>, with `Content-Type:
#               application/x-www-form-urlencoded`, `Accept:
#               application/json` and the form; it answers the status and
#               the body, which must be UTF-8 text.
#
# Each raises only when no answer came: http_client's own error (a refused
# connection, a deadline, a URL it refuses), or, for `post_form`, a body
# that is not UTF-8 text. A refusal is an answer. The deadline of a call is
# the `HttpClient`'s, which the caller configures; a send past it raises, and
# the provider counts it TRANSIENT. The connector follows the scheme: WNS and
# its token endpoints are https, so production passes a TLS connector
# (http_client refuses an https URL over a plaintext connector).
#
# The channel URI is sent as given: `WnsProvider` has already held it to
# `wns_channel_refusal` (channel.mojo), which this transport does not repeat.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.body import BytesBody
from http_client.client import HttpClient, build_request_with_body
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import Connector
from oauth import TokenEndpointReply, TokenEndpointTransport

from .request import (
    WNS_CACHE_POLICY,
    WNS_CONTENT_TYPE,
    WNS_TTL_S,
    WNS_TYPE_RAW,
    WnsRequest,
    WnsTransport,
)


comptime FORM_CONTENT_TYPE: String = "application/x-www-form-urlencoded"


struct WnsHttpTransport[C: Connector](
    Movable, TokenEndpointTransport, WnsTransport
):
    """The wakes and the token requests over http_client (see the file
    header). `C` is the connector the `HttpClient` dials."""

    var _http: HttpClient[Self.C]
    var _rt: BlockingRuntime[NoopSink]

    def __init__(out self, var http: HttpClient[Self.C]) raises:
        """A transport over `http`. Raises when the blocking runtime it
        drives the client with cannot start."""
        self._http = http^
        self._rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))

    def post_wake(mut self, request: WnsRequest) raises -> Int:
        """POST the wake (see the file header) and answer the status."""
        var headers = HeaderMap()
        headers.append(String("Authorization"), String("Bearer ") + request.access_token)
        headers.append(String("Content-Type"), String(WNS_CONTENT_TYPE))
        headers.append(String("X-WNS-Type"), String(WNS_TYPE_RAW))
        headers.append(String("X-WNS-Cache-Policy"), String(WNS_CACHE_POLICY))
        headers.append(String("X-WNS-TTL"), String(WNS_TTL_S))
        var req = build_request_with_body[BytesBody](
            HttpMethod.post(),
            Url.parse(request.channel_uri),
            headers^,
            BytesBody.from_str(request.body),
        )
        ref reactor = self._rt.reactor()
        var resp = self._http.send_buffered[BlockingRuntime[NoopSink], BytesBody](req^, reactor)
        return Int(resp.status)

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        """POST the token request (see the file header) and answer the
        status and the body."""
        var headers = HeaderMap()
        headers.append(String("Content-Type"), String(FORM_CONTENT_TYPE))
        headers.append(String("Accept"), String("application/json"))
        var req = build_request_with_body[BytesBody](
            HttpMethod.post(), Url.parse(url), headers^, BytesBody.from_str(form)
        )
        ref reactor = self._rt.reactor()
        var resp = self._http.send_buffered[BlockingRuntime[NoopSink], BytesBody](req^, reactor)
        var status = Int(resp.status)
        var bytes = resp.body.take_bytes()
        var text: String
        try:
            text = String(from_utf8=Span(bytes))
        except:
            raise Error("wns: the token endpoint's body is not UTF-8 text")
        return TokenEndpointReply(status, text^)

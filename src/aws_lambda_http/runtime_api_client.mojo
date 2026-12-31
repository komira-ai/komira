# =============================================================================
# runtime_api_client.mojo — a client of the AWS Lambda Runtime API.
# =============================================================================
# The Runtime API is plain HTTP/1.1 on an address the Lambda platform gives the
# process. This client takes that address as a value
# (`LambdaRuntimeApiAddress`) and reads no environment: the program that calls
# it decides where the address comes from.
#
# It conforms to `LambdaInvocationTransport`, so it is what the invoke loops in
# `pump.mojo` poll and post through:
#
#   next_invocation    GET  /2018-06-01/runtime/invocation/next
#   respond_ok         POST /2018-06-01/runtime/invocation/<id>/response
#   report_error       POST /2018-06-01/runtime/invocation/<id>/error
#   report_init_error  POST /2018-06-01/runtime/init/error
#
# (`2018-06-01` is the API's own version path, part of every URL it serves.)
#
# ONE CONNECTION PER CALL, CLOSED BY THE API. Every request carries
# `Connection: close` and the answer is read to the end of the connection, then
# framed by its Content-Length, by chunked coding, or by the close itself. The
# poll is a long poll: the read waits without a limit, because the platform
# freezes the process inside it between invocations and no deadline measured
# across a freeze means anything.
#
# THE I/O WAITS ON A REACTOR OF ITS OWN. The client's sockets are non-blocking
# `TcpStream`s parked on a `Reactor[NoopSink]` the client owns. It cannot use
# the reactor of the `AwsLambdaRuntime` the entry serves on: the pump holds the
# transport and that reactor as two `mut` borrows at once.
#
# EVERY FAILURE RAISES, NAMING THE REQUEST: a refused connection, an answer
# that is not HTTP or is cut short, a status outside 2xx (with the answer's
# body), an invocation id that is not an id. The pump treats a failed poll as
# the end of the runtime, and the platform replaces an exited runtime.
#
# ENCAPSULATION: no pointer in any signature; each connection is a `TcpStream`
# that closes its fd when it is dropped.
# =============================================================================

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.tcp_stream import TcpStream
from http_client.response_parser import ResponseParseLimits, parse_response_head
from json import JsonValue
from host_resolve import resolve_host_be

from .pump import LambdaInvocationTransport, LambdaInvokeEvent


comptime _API_ROOT = "/2018-06-01/runtime"
comptime _REQUEST_ID_HEADER = "lambda-runtime-aws-request-id"
comptime _INVOCATION_ERROR_TYPE = "Runtime.HandlerError"
comptime _INIT_ERROR_TYPE = "Runtime.InitError"
comptime _READ_CHUNK_BYTES = 65536


struct LambdaRuntimeApiAddress(Copyable, Movable, Deinitable):
    """Where the Lambda Runtime API listens: `host:port`, the form the Lambda
    platform gives a runtime (for example `127.0.0.1:9001`).

    The constructor refuses, naming the value, anything that is not a
    non-empty host, a colon, and a decimal port from 1 to 65535. The host is
    resolved when the client connects: an IPv4 literal or `localhost` needs no
    lookup."""

    var host: String
    var port: UInt16

    def __init__(out self, value: String) raises:
        var b = value.as_bytes()
        var n = len(b)
        var colon = -1
        for i in range(n):
            if b[i] == UInt8(ord(":")):
                colon = i
        var ok = colon > 0 and n - colon - 1 >= 1 and n - colon - 1 <= 5
        var port = 0
        if ok:
            for i in range(colon + 1, n):
                var digit = Int(b[i]) - ord("0")
                ok = ok and digit >= 0 and digit <= 9
                port = port * 10 + digit
        if not ok or port < 1 or port > 65535:
            raise Error(
                String('lambda runtime api address "')
                + value
                + String('" is not host:port with a port from 1 to 65535')
            )
        self.host = String(unsafe_from_utf8=b[0:colon])
        self.port = UInt16(port)

    def authority(self) -> String:
        """`host:port`, as the Host header and error messages spell it."""
        return self.host + String(":") + String(Int(self.port))


struct _Answer(Movable):
    """One answer of the Runtime API: its status, its invocation id header
    (empty when absent) and its body."""

    var status: Int
    var request_id: String
    var body: String

    def __init__(out self, status: Int, var request_id: String, var body: String):
        self.status = status
        self.request_id = request_id^
        self.body = body^


struct LambdaRuntimeApiClient(LambdaInvocationTransport, Movable, Deinitable):
    """The Lambda Runtime API at one address, as a `LambdaInvocationTransport`.

    `next_invocation` waits without a limit for the next event; the three
    posts send JSON. Each call opens one connection, sends one request with
    `Connection: close`, and reads the answer to the close. Any failure
    raises an error that names the method, the URL and what went wrong."""

    var _address: LambdaRuntimeApiAddress
    var _reactor: Reactor[NoopSink]

    def __init__(out self, var address: LambdaRuntimeApiAddress) raises:
        self._address = address^
        self._reactor = _client_reactor()

    def next_invocation(mut self) raises -> LambdaInvokeEvent:
        """GET the next invocation: its id (the
        `Lambda-Runtime-Aws-Request-Id` header) and its event (the body).
        Raises on any failure, and on an id that is missing or not an id."""
        var answer = self._call(
            String("GET"), String("/invocation/next"), String(""), String("")
        )
        _check_request_id(answer.request_id)
        return LambdaInvokeEvent(answer.request_id.copy(), answer.body.copy())

    def respond_ok(mut self, request_id: String, payload: String) raises:
        """POST `payload` as the result of invocation `request_id`."""
        _check_request_id(request_id)
        _ = self._call(
            String("POST"),
            String("/invocation/") + request_id + String("/response"),
            String(""),
            payload,
        )

    def report_error(mut self, request_id: String, message: String) raises:
        """POST `message` as the failure of invocation `request_id`, with the
        error type `Runtime.HandlerError`."""
        _check_request_id(request_id)
        _ = self._call(
            String("POST"),
            String("/invocation/") + request_id + String("/error"),
            _error_type_header(_INVOCATION_ERROR_TYPE),
            _error_json(message, _INVOCATION_ERROR_TYPE),
        )

    def report_init_error(mut self, message: String) raises:
        """POST `message` as a failure before the first poll, with the error
        type `Runtime.InitError`."""
        _ = self._call(
            String("POST"),
            String("/init/error"),
            _error_type_header(_INIT_ERROR_TYPE),
            _error_json(message, _INIT_ERROR_TYPE),
        )

    def _call(
        mut self, method: String, path: String, extra_headers: String, body: String
    ) raises -> _Answer:
        """Send one request and return its answer, which must be 2xx."""
        var authority = self._address.authority()
        var where = (
            String("lambda runtime api ")
            + method
            + String(" http://")
            + authority
            + _API_ROOT
            + path
        )
        var text = (
            method
            + String(" ")
            + _API_ROOT
            + path
            + String(" HTTP/1.1\r\nHost: ")
            + authority
            + String("\r\nConnection: close\r\n")
            + extra_headers
        )
        if method == "POST":
            text += (
                String("Content-Type: application/json\r\nContent-Length: ")
                + String(body.byte_length())
                + String("\r\n")
            )
        text += String("\r\n") + body
        var answer: _Answer
        try:
            answer = self._exchange(text)
        except e:
            raise Error(where + String(": ") + String(e))
        if answer.status < 200 or answer.status > 299:
            raise Error(
                where
                + String(" answered ")
                + String(answer.status)
                + String(": ")
                + answer.body
            )
        return answer^

    def _exchange(mut self, request: String) raises -> _Answer:
        """Connect, write `request`, read to the close, and frame the answer."""
        var ip_be = resolve_host_be(self._address.host, self._address.port)
        var stream = TcpStream.connect[NoopSink](
            self._reactor, ip_be, self._address.port
        )
        var out = List[UInt8]()
        out.extend(Span(request.as_bytes()))
        var off = 0
        while off < len(out):
            off += Int(
                stream.write[NoopSink](self._reactor, Span(out)[off : len(out)])
            )
        var raw = List[UInt8]()
        var chunk = List[UInt8](length=_READ_CHUNK_BYTES, fill=UInt8(0))
        while True:
            var n = Int(stream.read[NoopSink](self._reactor, Span(chunk)))
            if n == 0:
                break
            raw.extend(Span(chunk)[0:n])
        return _frame_answer(raw)


def _client_reactor() raises -> Reactor[NoopSink]:
    """The reactor the client's sockets wait on, on the backend the host has."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _frame_answer(raw: List[UInt8]) raises -> _Answer:
    """The answer in `raw`, the whole of what the connection carried."""
    var head = parse_response_head(Span(raw), ResponseParseLimits.defaults())
    if not head.is_ok():
        raise Error(
            String("no complete HTTP response before the connection closed (")
            + String(len(raw))
            + String(" bytes)")
        )
    var start = head.headers_end_off
    var body = List[UInt8]()
    if head.is_chunked:
        body = _dechunk(raw, start)
    elif head.content_length >= 0:
        if len(raw) - start < head.content_length:
            raise Error(
                String("the body is cut short: Content-Length ")
                + String(head.content_length)
                + String(", ")
                + String(len(raw) - start)
                + String(" bytes before the connection closed")
            )
        body.extend(Span(raw)[start : start + head.content_length])
    else:
        body.extend(Span(raw)[start : len(raw)])
    var request_id = String("")
    var header = head.headers.get(String(_REQUEST_ID_HEADER))
    if header:
        request_id = header.value().copy()
    return _Answer(Int(head.status), request_id^, String(from_utf8=Span(body)))


def _hex_value(b: UInt8) -> Int:
    """The value of a hex digit, or -1."""
    if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
        return Int(b) - ord("0")
    if b >= UInt8(ord("a")) and b <= UInt8(ord("f")):
        return Int(b) - ord("a") + 10
    if b >= UInt8(ord("A")) and b <= UInt8(ord("F")):
        return Int(b) - ord("A") + 10
    return -1


def _crlf_at_or_after(raw: List[UInt8], start: Int) -> Int:
    """The offset of the first CRLF at or after `start`, or -1."""
    for i in range(start, len(raw) - 1):
        if raw[i] == UInt8(13) and raw[i + 1] == UInt8(10):
            return i
    return -1


def _dechunk(raw: List[UInt8], start: Int) raises -> List[UInt8]:
    """The body of a chunked answer that starts at `start`. A chunk extension
    is skipped; what follows the last chunk (trailers) is ignored, since the
    connection is closed after it."""
    var out = List[UInt8]()
    var i = start
    while True:
        var size = 0
        var digits = 0
        while i < len(raw) and _hex_value(raw[i]) >= 0 and digits < 16:
            size = size * 16 + _hex_value(raw[i])
            digits += 1
            i += 1
        var eol = _crlf_at_or_after(raw, i)
        if digits == 0 or digits > 15 or eol < 0:
            raise Error(
                "a chunked body with a malformed or unterminated chunk-size line"
            )
        i = eol + 2
        if size == 0:
            return out^
        if (
            i + size + 2 > len(raw)
            or raw[i + size] != UInt8(13)
            or raw[i + size + 1] != UInt8(10)
        ):
            raise Error("a chunked body cut short, or a chunk not followed by CRLF")
        out.extend(Span(raw)[i : i + size])
        i += size + 2


def _check_request_id(request_id: String) raises:
    """Refuse an invocation id that is empty or holds a byte other than an
    ASCII letter, a digit, `-` or `_`. The id goes into the path of every
    post, so an id that is not an id could change which URL is posted to."""
    var b = request_id.as_bytes()
    var ok = len(b) > 0
    for i in range(len(b)):
        var c = b[i]
        ok = ok and (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("-"))
            or c == UInt8(ord("_"))
        )
    if not ok:
        raise Error(
            String('lambda runtime api: the invocation id "')
            + request_id
            + String(
                '" is empty or holds a byte other than a letter, a digit,'
                ' "-" or "_"'
            )
        )


def _error_type_header(error_type: String) -> String:
    return String("Lambda-Runtime-Function-Error-Type: ") + error_type + String("\r\n")


def _error_json(message: String, error_type: String) raises -> String:
    """`{"errorMessage": message, "errorType": error_type}`, compact."""
    var v = JsonValue.empty_object()
    v.set_member(String("errorMessage"), JsonValue.from_string(message.copy()))
    v.set_member(String("errorType"), JsonValue.from_string(error_type.copy()))
    return v.serialize()

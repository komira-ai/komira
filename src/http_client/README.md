# http_client

An HTTP/1.1 and HTTP/2 client on `async_rt`'s reactor. `HttpClient`
sends a `ClientRequest` over plain TCP or TLS (`TlsConnector`, s2n-tls, ALPN
picks h2 or http/1.1), with connection pools per host (`PoolKey`,
`H2ClientPool`), TLS session resumption, response size and header limits,
and a deadline on every phase. What it offers:

- requests: `Url.parse`, `HeaderMap` (case-insensitive, ordered, repeatable
  names), `build_get_request` / `build_request_with_body` /
  `build_streaming_request`, request bodies (`BytesBody`, `EmptyBody`,
  `StreamingBody`);
- responses: `parse_response_head` with `ResponseParseLimits`, buffered and
  streamed bodies (`collect_body`, `BodyFrame`), trailers; a body of any
  size read in fixed pieces (`BodyPieceReader` into a `BodyPieceWindow` of
  a fixed number of fixed-size pieces, at most that many held at once);
- composable layers on `HttpService`: `RetryLayer` (only idempotent methods
  unless the caller opts in), `RedirectLayer`, `TimeoutLayer`, bearer-token
  auth (`AuthProvider`);
- typed failures (`HttpError`, the `HTTP_ERROR_*` kinds), and an outbound
  time budget (`outbound_budget_us`);
- `TlsConnector.upgrade`: STARTTLS, a TLS client handshake over an
  already-connected plaintext stream; it refuses a stream that still holds
  bytes the peer sent before the handshake;
- ranged answers: `parse_content_range` reads a 206's `Content-Range`
  (`ContentRange`; a total of `*` is -1) and `check_partial` holds it
  against the closed range asked for and the body's length, for any server;
- `ObjectStoreHttp`: ranged GETs over an object store's HTTP API, with a
  scripted double for tests;
- `Clock` / `Rng` seams (`MockClock`, `DeterministicRng`) so retry timing is
  testable.

Host names are resolved by `net`. It has no cookie jar, no HTTP/3
and no proxy (`CONNECT`) support.

## Examples

Parse a URL and write the request head the client sends. `Host`,
`User-Agent` and `Content-Length` are added unless the caller set them, and
header names go out lowercase:

<!-- mojo-hidden from std.testing import assert_equal, assert_raises, assert_true -->
```mojo
from http_client import HeaderMap, Url, method_get, serialize_request_head

var url = Url.parse("https://api.example.com:8443/v1/items?limit=10")
assert_true(url.is_https())
assert_equal(url.host, "api.example.com")
assert_equal(Int(url.effective_port()), 8443)
assert_equal(url.request_target(), "/v1/items?limit=10")
assert_equal(Url.parse("http://example.com/").authority(), "example.com")

var headers = HeaderMap()
headers.append("Accept", "application/json")
assert_equal(headers.get("accept").value(), "application/json")  # any case

var head = List[UInt8]()
serialize_request_head(method_get(), url, headers, 0, head)
var text = String()
for i in range(len(head)):
    text += chr(Int(head[i]))
assert_equal(
    text,
    "GET /v1/items?limit=10 HTTP/1.1\r\n"
    + "Host: api.example.com:8443\r\n"
    + "User-Agent: komira-http/1.0\r\n"
    + "Content-Length: 0\r\n"
    + "accept: application/json\r\n\r\n",
)

with assert_raises():
    _ = Url.parse("not a url")
```

Parse a response head as it arrives, and the retry rule for methods:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from http_client import ResponseParseLimits, parse_response_head
from http_client import is_idempotent_method, method_get, method_post, method_put

def wire(text: String) -> List[UInt8]:
    var bytes = text.as_bytes()
    var out = List[UInt8]()
    for i in range(len(bytes)):
        out.append(bytes[i])
    return out^

var partial = wire("HTTP/1.1 200 OK\r\nContent-Ty")
assert_true(parse_response_head(Span(partial), ResponseParseLimits.defaults()).is_need_more())

var full = wire("HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 9\r\n\r\nnot found")
var response = parse_response_head(Span(full), ResponseParseLimits.defaults())
assert_true(response.is_ok())
assert_equal(Int(response.status), 404)
assert_equal(response.reason, "Not Found")
assert_equal(response.content_length, 9)
assert_false(response.is_chunked)
assert_equal(response.headers.get("content-type").value(), "text/plain")
assert_equal(len(full) - response.headers_end_off, 9)  # the body

assert_true(is_idempotent_method(method_get()))
assert_true(is_idempotent_method(method_put()))
assert_false(is_idempotent_method(method_post()))
```

Read a 206's `Content-Range` and check it against the range that was asked
for. Each malformed form is refused with a message that names what is wrong:

<!-- mojo-hidden from std.testing import assert_equal, assert_raises -->
```mojo
from http_client import check_partial, parse_content_range

var answered = parse_content_range("bytes 10-13/100")
assert_equal(answered.first, 10)
assert_equal(answered.last, 13)
assert_equal(answered.total, 100)
assert_equal(parse_content_range("bytes 0-0/*").total, -1)  # length unknown

check_partial(10, 13, answered, 4)  # asked `bytes=10-13`, four bytes came
check_partial(10, 13, parse_content_range("bytes 10-11/12"), 2)  # the file ended first
with assert_raises(contains="starts at byte 9, not the 10 asked for"):
    check_partial(10, 13, parse_content_range("bytes 9-12/100"), 4)
with assert_raises(contains="has no '/length'"):
    _ = parse_content_range("bytes 0-1")
```

A body read in pieces. The window is made once, with a fixed number of
fixed-size pieces; a piece is lent out and given back, and with every piece
lent out the next read is refused until one comes back. The body here is
hand-built over a scripted stream, with the deadline the client stamps on
every body it builds; a real one comes from `HttpClient.send`:

<!-- mojo-hidden
from std.testing import assert_equal, assert_false, assert_raises
from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from clock import now_ns
from http_core.transport.scripted import ScriptedStream
-->
```mojo
from http_client import BodyPieceReader, BodyPieceWindow, RecvRingBody

var wire = List[UInt8]()
for i in range(2500):
    wire.append(UInt8(i % 256))
var body = RecvRingBody[ScriptedStream].new_content_length(
    ScriptedStream.from_read_script(wire^),
    cl_total=2500,
    pre_body_bytes=List[UInt8](),
    max_body_bytes=1024,  # smaller than the body: pieces need no cap
)
body.set_deadline_us(Int(now_ns() // 1000) + 60_000_000)
var reader = BodyPieceReader(body^)
var window = BodyPieceWindow(pieces=2, piece_bytes=1000)
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var token = CancellationToken.never()

var first_got = reader.next_piece[BlockingRuntime[NoopSink]](window, reactor, token)
var first = first_got.take()
var second_got = reader.next_piece[BlockingRuntime[NoopSink]](window, reactor, token)
var second = second_got.take()
assert_equal(window.held(), 2)
with assert_raises(contains="give one back"):
    _ = reader.next_piece[BlockingRuntime[NoopSink]](window, reactor, token)
assert_equal(len(first), 1000)
assert_equal(first.bytes()[999], UInt8(999 % 256))
window.give_back(first^)
window.give_back(second^)
var last_got = reader.next_piece[BlockingRuntime[NoopSink]](window, reactor, token)
var last = last_got.take()
assert_equal(len(last), 500)
window.give_back(last^)
assert_false(reader.next_piece[BlockingRuntime[NoopSink]](window, reactor, token))
assert_equal(reader.delivered_bytes(), 2500)
```

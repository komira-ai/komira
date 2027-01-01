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
- how far the last `send` or `send_buffered` got
  (`HttpClient.last_send_outcome`), recorded where it failed and never read
  from an error's text: `HTTP_ERROR_CONNECT_FAILED` (the name lookup, the
  connect or the TLS handshake raised), `HTTP_ERROR_URL_INVALID` (the
  scheme did not match the connector), `HTTP_ERROR_STALLED` (sent, and no
  byte of an answer before the request deadline), else `HTTP_ERROR_NONE`;
- `TlsConnector.upgrade`: STARTTLS, a TLS client handshake over an
  already-connected plaintext stream; it refuses a stream that still holds
  bytes the peer sent before the handshake;
- `ClientTlsConnector`: TLS that trusts one given CA file
  (`TlsTrust.from_pem_file`) or komira's bundled roots (`TlsTrust.bundled`),
  never the host's trust store, and presents a client certificate
  (`ClientIdentity`) read again from its files before each request: a
  replaced pair is presented by the next handshake, and a pair that cannot be
  read or does not go together keeps the one in use;
- `JudgedAddressConnector`: dial an address the caller already judged, with
  no lookup, while SNI and the certificate check use the URL's host;
- `AddressGuard`: refuse an address class (`classify_address`,
  `AddressClass`: loopback, private, cloud metadata and the rest of the
  registry rule) before `connect` runs, with per-host exemptions for the
  private and loopback classes;
- `UnixConnector`: HTTP over a Unix-domain socket path;
- `retry_after_seconds`: a response's `Retry-After` in whole seconds; the
  date form reads as absent;
- `SharedPool`: an h1 connection pool for tasks that move between threads,
  as on `WorkStealingRuntime`. Its clones share one pool under a lock, so a
  connection checked out on one thread may be checked in on another. It
  holds `max_hosts` hosts, each sized by `PoolSizingKnobs`, all fixed when
  it is made; a new host past them raises `PoolHostLimitError`. A checkout
  told to dial (NEEDS_DIAL) reserves its place at once, so tasks that ask
  at the same time are never told to dial more than `max_conns_per_host`
  connections of a host; the caller gives the place to `insert_dialed`
  when the dial succeeds and back with `cancel_dial` when it fails. A client on
  a runtime of the work-stealing model counts its h1 dials in the pool
  `share_h1_pool` gave it (or one of its own), on any other model in its
  `PerCorePool`;
- ranged answers: `parse_content_range` reads a 206's `Content-Range`
  (`ContentRange`; a total of `*` is -1) and `check_partial` holds it
  against the closed range asked for and the body's length, for any server;
- `ObjectStoreHttp`: ranged GETs over an object store's HTTP API, with a
  scripted double for tests;
- `Clock` / `Rng` seams (`MockClock`, `DeterministicRng`) so retry timing is
  testable.

Host names are resolved by `host_resolve`, and addresses are `ip_addr`'s. It
has no cookie jar, no HTTP/3 and no proxy (`CONNECT`) support.

## Examples

Parse a URL and write the request head the client sends. `Host`,
`User-Agent` and `Content-Length` are added unless the caller set them (the
`User-Agent` value is the writer's `default_user_agent`), and
header names go out lowercase:

```mojo module
from std.testing import assert_equal, assert_raises, assert_true
from http_client import HeaderMap, Url, method_get, serialize_request_head


def main() raises:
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

The User-Agent written when a request sets none comes from the config the
request is built with: `HttpClientConfig.default_user_agent`, `komira-http/1.0`
by default (`HttpClientConfig.defaults()`, and the builders when given no
config). Set it to another value to write that, or to `None` to write no
User-Agent line at all, for a caller that must send a bare request. A
User-Agent the request sets itself is written instead, under every config. Pass
the sending client's `config()` to the builder:

```mojo module
from std.testing import assert_equal
from http_client import (
    BytesBody,
    HeaderMap,
    HttpClientConfig,
    Url,
    build_request_with_body,
    method_post,
)


def main() raises:
    var config = HttpClientConfig.defaults()
    config.default_user_agent = None
    var req = build_request_with_body(
        method_post(),
        Url.parse("http://example.com/hook"),
        HeaderMap(),
        BytesBody.from_str("{}"),
        config,
    )
    var text = String()
    for i in range(len(req.request_bytes)):
        text += chr(Int(req.request_bytes[i]))
    assert_equal(
        text,
        "POST /hook HTTP/1.1\r\n"
        + "Host: example.com\r\n"
        + "Content-Length: 2\r\n\r\n{}",
    )
```

Parse a response head as it arrives, and the retry rule for methods:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from http_client import ResponseParseLimits, parse_response_head
from http_client import is_idempotent_method, method_get, method_post, method_put


def main() raises:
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

```mojo module
from std.testing import assert_equal, assert_raises
from http_client import check_partial, parse_content_range


def main() raises:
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

```mojo module
from std.testing import assert_equal, assert_false, assert_raises
from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from clock import now_ns
from http_core.transport.scripted import ScriptedStream
from http_client import BodyPieceReader, BodyPieceWindow, RecvRingBody


def main() raises:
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

How far a send got, recorded where it failed: a dial that raises (here a
scripted connector with nothing armed) records `HTTP_ERROR_CONNECT_FAILED`,
whatever the dial's error says:

<!-- mojo-hidden
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_core.transport.scripted import ScriptedConnector
-->
```mojo
from http_client import HTTP_ERROR_CONNECT_FAILED, HTTP_ERROR_NONE, HeaderMap, HttpClient, Url, build_get_request

var client = HttpClient[ScriptedConnector].with_defaults(ScriptedConnector())
assert_equal(client.last_send_outcome(), HTTP_ERROR_NONE)
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
try:
    _ = client.send_buffered[BlockingRuntime[NoopSink]](
        build_get_request(Url.parse(String("http://127.0.0.1:8080/k")), HeaderMap())^, reactor
    )
except:
    pass
assert_equal(client.last_send_outcome(), HTTP_ERROR_CONNECT_FAILED)
```

The `HttpTransport` seam (`http_client.http_transport`): one request with
one auth header and a string body, on the reactor of the caller's runtime.
No conformer starts a runtime; a synchronous program passes the reactor of
the `BlockingRuntime` it built. `ScriptedTransport` answers from canned rows
and records each call:

<!-- mojo-hidden
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
-->
```mojo
from http_client.http_transport import PM_METHOD_GET, ScriptedTransport

var transport = ScriptedTransport()
transport.add(String("/v1/items"), 200, String('{"items":[]}'))
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var resp = transport.request[BlockingRuntime[NoopSink]](
    PM_METHOD_GET,
    String("https://api.example.com/v1/items"),
    String("Authorization"),
    String("Bearer t-1"),
    String(""),
    reactor,
)
assert_equal(resp.status, 200)
assert_equal(resp.body, '{"items":[]}')
assert_equal(transport.calls[0].header_value, "Bearer t-1")
```

`TlsHttpTransport` is the production conformer: public-CA TLS, a connector
dialled per request, on the reactor of the caller's runtime `RT`. A library
that sends through the seam stays generic over `RT` and passes its caller's
reactor through, and a test drives the same code with
`SharedScriptedTransport`, whose `share()` handle reads the recording after
the transport was moved into the code under test:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_client.http_transport import (
    HttpTransport,
    PM_METHOD_POST,
    SharedScriptedTransport,
    TlsHttpTransport,
)


def create_item[
    T: HttpTransport, //, RT: Runtime
](mut transport: T, token: String, mut reactor: Reactor[RT.Sink]) raises -> Int:
    """POST one item; the status the API answered."""
    var resp = transport.request[RT](
        PM_METHOD_POST,
        String("https://api.example.com/v1/items"),
        String("Authorization"),
        String("Bearer ") + token,
        String('{"name":"a"}'),
        reactor,
    )
    return resp.status


def create_item_over_tls[
    RT: Runtime
](token: String, mut reactor: Reactor[RT.Sink]) raises -> Int:
    """The production composition: the same call over public-CA TLS."""
    var transport = TlsHttpTransport.with_request_timeout(30_000_000)
    return create_item[RT](transport, token, reactor)


def main() raises:
    var spy = SharedScriptedTransport()
    spy.add(String("/v1/items"), 201, String('{"id":7}'))
    var transport = spy.share()
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    assert_equal(create_item[BlockingRuntime[NoopSink]](transport, String("t-2"), reactor), 201)
    assert_equal(spy.call_count(), 1)
    assert_equal(spy.header_value_at(0), "Bearer t-2")
    assert_true(spy.sent_header_value(String("Bearer t-2")))
```

A `SharedPool` that the clients of many tasks share. Each task's client is
given a clone of the program's pool; a send on the work-stealing runtime
counts its dial there:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask, TaskStep
from http_client import (
    HeaderMap,
    HttpClient,
    PoolKey,
    PoolSizingKnobs,
    SharedPool,
    Url,
    build_get_request,
)
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from std.sys import CompilationTarget

comptime Pool = SharedPool[ScriptedStream]


struct Fetch(StealableTask):
    comptime Output = Int
    var pool: Pool

    def __init__(out self, pool: Pool):
        self.pool = pool.clone()

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        try:
            var answer = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
            var bytes = answer.as_bytes()
            var script = List[UInt8]()
            for i in range(len(bytes)):
                script.append(bytes[i])
            var client = HttpClient[ScriptedConnector].with_defaults(
                ScriptedConnector.with_stream(ScriptedStream.from_read_script(script^))
            )
            client.share_h1_pool(self.pool.clone())
            var backend = BACKEND_EPOLL if CompilationTarget.is_linux() else BACKEND_KQUEUE
            var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)
            var resp = client.send_buffered[WorkStealingRuntime[Fetch]](
                build_get_request(Url.parse(String("http://127.0.0.1:8080/k")), HeaderMap()), reactor
            )
            return TaskStep[Int].done(Int(resp.status))
        except e:
            return TaskStep[Int].error(String(e))


def main() raises:
    var pool = Pool(PoolSizingKnobs.defaults(), max_hosts=16)
    assert_equal(pool.total_for(PoolKey.http(String("127.0.0.1"), UInt16(8080))), 0)
    var rt = WorkStealingRuntime[Fetch](
        WorkStealingConfig(
            blocking_queue=1, blocking_threads=1, max_registrations=8, max_tasks=4
        )
    )
    var first = rt.spawn(Fetch(pool))
    var second = rt.spawn(Fetch(pool))
    var first_outcome = first^.join()
    var second_outcome = second^.join()
    assert_equal(first_outcome.take_value(), 200)
    assert_equal(second_outcome.take_value(), 200)
    assert_equal(pool.dials_total(), 2)  # both tasks counted in one pool

    var refused = String()
    try:
        _ = Pool(PoolSizingKnobs.defaults(), max_hosts=0)
    except e:
        refused = String(e)
    assert_equal(refused, "http_client: SharedPool max_hosts must be at least 1 (max_hosts=0)")
    _ = rt^  # keep the runtime alive until the joins have returned

    # A client holds a shared pool once it is given one.
    var client = HttpClient[ScriptedConnector].with_defaults(ScriptedConnector())
    assert_true(not client.h1_shared_pool_is_init())
    client.share_h1_pool(pool.clone())
    assert_true(client.h1_shared_pool_is_init())
```

A connection's way through a `SharedPool`, by hand: a checkout told to dial
reserves the host's place, so a second one is at capacity; a dial that
fails gives the place back with `cancel_dial`; a dial that succeeds is
counted in use, the connection is checked in idle, checked out again, and
dropped once it has been idle longer than the eviction threshold. Time is a
number the caller passes, in microseconds:

```mojo module
from std.memory import OwnedPointer
from std.testing import assert_equal, assert_true
from http_client import PoolKey, PoolSizingKnobs, SharedPool
from http_client.pool import ClientConn
from http_core.transport.scripted import ScriptedStream


def main() raises:
    var sizing = PoolSizingKnobs.defaults()
    sizing.max_conns_per_host = 1
    var pool = SharedPool[ScriptedStream](sizing, max_hosts=4)
    var key = PoolKey.http(String("api.example.com"), UInt16(80))

    assert_true(pool.try_checkout(key, 0).is_needs_dial())  # place reserved
    assert_true(pool.try_checkout(key, 0).is_at_capacity())  # one per host
    try:
        raise Error("connect refused")  # the caller's dial fails
    except:
        pool.cancel_dial(key)  # so its place is given back
    assert_equal(pool.total_for(key), 0)

    assert_true(pool.try_checkout(key, 0).is_needs_dial())
    pool.insert_dialed(key)  # the caller dialed one; it is in use
    assert_equal(pool.in_use_for(key), 1)
    assert_true(pool.try_checkout(key, 0).is_at_capacity())  # one per host

    var stream = ScriptedStream.from_read_script(List[UInt8]())
    pool.checkin(OwnedPointer(ClientConn[ScriptedStream].new(stream^, key, 0)), 100)
    assert_equal(pool.idle_count_for(key), 1)
    var again = pool.try_checkout(key, 200)
    assert_true(again.is_ready())  # the idle connection, not a dial
    pool.checkin(again.take_conn(), 200)

    assert_equal(pool.evict_idle(1_000, 1_000), 0)  # idle 800 us: kept
    assert_equal(pool.evict_idle(1_201, 1_000), 1)  # idle 1001 us: dropped
    assert_equal(pool.total_for(key), 0)
    assert_equal(pool.hosts_held(), 0)  # its place is free for another host
```

The connectors that pick where a request goes. `AddressGuard` refuses a
private address before its inner connector is asked to connect;
`allow_private` lets one host and port through. `JudgedAddressConnector`
dials the address it was given whatever the URL's host is, and asks the client
for no lookup; `UnixConnector` dials a socket path, and its streams are
`UnixIoStream`s. `ClientTlsConnector` is made with what it trusts (and, for a client
certificate, a `ClientIdentity` naming its files). `Retry-After` is read in
whole seconds:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_core.tls import tls_init
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from ip_addr import IpAddr
from http_client import AddressClass, AddressGuard, ClientIdentity
from http_client import ClientTlsConnector, HeaderMap, JudgedAddressConnector
from http_client import TlsTrust, UnixConnector, classify_address
from http_client import parse_retry_after_seconds, retry_after_seconds


def main() raises:
    var private = IpAddr(family=Int32(2), v4_be=UInt32(0x0100000A))  # in 10/8
    assert_true(classify_address(private) == AddressClass.PRIVATE)

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var `guard` = AddressGuard[ScriptedConnector](ScriptedConnector())
    `guard`.set_dial_host("registry.example")
    with assert_raises(contains="a private address"):
        _ = `guard`.connect[BlockingRuntime[NoopSink]](reactor, private.v4_be, 443)
    assert_equal(`guard`.inner().connect_call_count(), 0)
    `guard`.allow_private("registry.example", 443)  # an operator's own registry
    `guard`.inner().arm(ScriptedStream())
    var stream = `guard`.connect[BlockingRuntime[NoopSink]](reactor, private.v4_be, 443)
    _ = stream^
    assert_equal(`guard`.inner().connect_call_count(), 1)

    var judged = JudgedAddressConnector[ScriptedConnector](ScriptedConnector(), private)
    assert_true(judged.ignores_dial_address())
    assert_equal(judged.judged_address().v4_be, private.v4_be)

    var unix = UnixConnector("/run/provider.sock")
    assert_false(unix.is_tls())

    tls_init()
    var tls = ClientTlsConnector[ScriptedConnector](
        ScriptedConnector(), TlsTrust.bundled()
    )
    assert_true(tls.is_tls())
    with assert_raises(contains="TlsTrust: no_such_ca.pem cannot be read"):
        _ = TlsTrust.from_pem_file("no_such_ca.pem")
    var identity = ClientIdentity(cert_path="no_such_cert.pem", key_path="no_such_key.pem")
    with assert_raises(contains="ClientIdentity: no_such_cert.pem cannot be read"):
        _ = ClientTlsConnector[ScriptedConnector](
            ScriptedConnector(), TlsTrust.bundled(), Optional[ClientIdentity](identity^)
        )

    var headers = HeaderMap()
    headers.append("Retry-After", "120")
    assert_equal(retry_after_seconds(headers).value(), UInt64(120))
    headers = HeaderMap()
    headers.append("Retry-After", "Wed, 21 Oct 2026 07:28:00 GMT")
    assert_false(Bool(retry_after_seconds(headers)))
    assert_equal(parse_retry_after_seconds(" 30 ").value(), UInt64(30))
```

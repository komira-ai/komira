# http_server

An HTTP server on `async_rt`'s reactor, over `http_core`'s codecs:
HTTP/1.1 (keep-alive, pipelining, chunked request bodies, `100-continue`),
HTTP/2 and TLS. The pieces:

- `HttpServer` with `HttpServerConfig`: binds, accepts and drives
  connections, handing each parsed `HttpRequest` to a dispatcher (the
  `RequestDispatcher` trait, or one of its context-carrying, suspendable or
  type-erased variants) and writing its `HttpResponse`.
- `HttpTask` (`task_server.mojo`): HTTP/1.1 on `WorkStealingRuntime`'s
  shared reactor, one task per connection, beside `HttpServer`.
  `HttpTask.acceptor(listener)` parks until clients connect and finishes
  with its `TaskListener` and up to `ACCEPT_BATCH_MAX` accepted sockets;
  the program spawns `HttpTask.connection(fd, reactor, dispatcher, config)`
  for each and the next acceptor. An acceptor whose accept fails (EMFILE
  when the process is out of descriptors, for one) ends with no socket and
  `accept_errno()` set: the program reads it and decides, and does not
  spawn the next acceptor straight away, which would fail again at once and
  spin. A connection makes its socket non-blocking and parks on its reads
  and writes, so it may resume on any worker. It answers keep-alive and
  pipelined requests in order with a `TaskDispatcher`, and `100-continue`.
  It refuses with the parser's status and closes (400, 413, 431, ...), and
  with 501 for a chunked body and 500 when the dispatcher raises. It has no
  TLS, HTTP/2, streamed bodies, middleware or time limits.
- Streamed request bodies (`dispatch_streamed.mojo`): a
  `StreamedRequestDispatcher` is called with the request head as soon as it
  is parsed, and pulls the body through a `RequestBodyReader`
  (`request_body.mojo`) one buffer at a time; the server reads the socket
  only when the handler pulls. `max_body_bytes` does not apply to these
  bodies. Drive it with `serve_one_iteration_streamed`.
- Two answers of a streamed handler that go beyond a buffered body:
  - A body read from a file (`file_body.mojo`): `FileBody.open(path)`, then
    `answer(req, etag, content_type)` makes the head from the request's
    `Range` and `If-Range`: 200 with the whole file, 206 with one range
    (`bytes=<first>-<last>`, `bytes=<first>-` or `bytes=-<count>`), or 416
    for a range with no byte in the file. The handler returns that head and
    hands the body over from `take_file_body`; the server sends the file a
    piece at a time (at most `FILE_BODY_CHUNK_BYTES`) as the socket takes
    it, and sends none to a HEAD request.
  - A connection upgrade (`upgrade.mojo`): a `101` to a request that offers
    an upgrade (an `Upgrade` header on HTTP/1.1) is sent, and the
    connection is then the handler's: its `upgraded` gets an
    `UpgradedConnection`, which reads the client's bytes (those sent behind
    the request head first) and writes back, and closes when dropped. A
    `101` to a request that offers none, or before the body was read to its
    end, is answered 500.
- `UnixSocketHttpServer` (`unix_listener.mojo`): an `HttpServer` that
  listens on an AF_UNIX socket path; every serve loop runs on it.
- Connection limits (`conn_limits.mojo`): `HttpServerConfig.limits`, a
  `ConnectionLimits`, caps the connections open at once (at the cap the
  server stops accepting and the kernel queues the rest), the answers one
  HTTP/1.1 connection may have (it closes after the last, which says
  `Connection: close` unless it is the fixed canned answer), and the time
  a request head, a TLS handshake, a stalled read or a stalled write may
  take; each serve iteration cuts what ran past its limit, without an
  answer. No time limit runs while a suspended handler holds a request,
  and a connection handed to a handler after `101` has left the server,
  its limits and its drain with it.
  `HttpServer`'s `C: Clock` parameter is where it reads the time: a test
  hands in a `ManualClock` and moves it. `begin_drain()` stops accepting,
  closes idle connections, gives busy ones their last answer, tells HTTP/2
  clients GOAWAY and closes them, and cuts what is left at
  `drain_timeout_ns`; serve until `is_drained()`.
- HTTP/1.1 and HTTP/2 on one plaintext port: with
  `HttpServerConfig.h2_prior_knowledge`, a connection whose first bytes are
  the HTTP/2 client preface is served as h2 (its requests go to the router
  and the gRPC service), any other as HTTP/1.1. The `serve_one_iteration`,
  `serve_one_iteration_dispatch` and `serve_one_iteration_dispatch_chained`
  loops serve it; the suspendable, erased and streamed loops serve
  HTTP/1.1 only. The `(config, router, *, grpc, clock, tls_config)`
  constructor serves a gRPC service on a plaintext port.
- `http_server.routing`: `Router` maps a method and a path pattern
  (`/users/:id` binds `id`; a trailing `/*` matches any suffix) to a handler
  id, tells a wrong method (405, with the path's methods for its `Allow`
  header) from an unknown path (404), and refuses a duplicate or malformed
  pattern when the route is added. `ComposedRoutes[*Services]` serves several
  `RoutedDispatcher`s (a dispatcher that can say which routes it has, such as
  a generated `<Service>Routes`) from one server: the first with a route for
  the request dispatches it, else 405 when any has the path, else 404.
- `http_server.middleware`: the `Middleware` trait (`before`, which takes
  the serve round's reactor, may answer early, `after` sees every response),
  a `MiddlewareChain`, and built-ins for CORS, error mapping, request logging, tracing headers and metrics, plus
  fault reporting with an incident id. `Principal` carries who a request
  was authenticated as: its scheme (`jwt` or `session`; the constructor
  refuses any other), a subject, a `Claims` map the library never
  interprets, and optionally the `PresentedCredential`, which is not
  printable (`redacted()` to log, `expose()` to forward).
- `http_server.serving`: `ServerlessEntry`, the trait for a serving
  driver that runs one router on a platform's runtime (one conformer today,
  `GcpServerlessEntry`, for Google Cloud Run), and `parse_serve_port`.
- gRPC on HTTP/2: `HttpServer[G]` hands each gRPC call to its service `G`
  (`GrpcDispatch` for unary methods, `GrpcStreamDispatch` for streaming
  ones, both in `http_core.transport`) with the call's path, content type,
  body and metadata. The metadata, a `GrpcMetadata`, is every request header
  field except the pseudo headers (`:method`, `:path`, ...), in the order
  sent: `get` gives a field's first value, `get_all` every value. The
  transport's own fields (`content-type`, `te`, `grpc-timeout`) are in it as
  sent, and a `-bin` field is the client's base64 text. A unary answer, a
  `GrpcResponse`, sets the status and message of the call's trailer and may
  set `grpc_status_details` (the serialized `google.rpc.Status`), sent as the
  `grpc-status-details-bin` trailer field in unpadded base64; an answer
  without them sends no such field. A streaming answer carries no details.
  The middleware chain does not run on HTTP/2: a gRPC service checks the
  caller's credentials from the metadata and refuses with a gRPC status
  such as `UNAUTHENTICATED` (16).

It does not authenticate requests (an embedder's middleware does on
HTTP/1.1, a gRPC service from its metadata), map request paths to files (a handler
opens the `FileBody` it answers with) or compress responses, and it serves
TLS on TCP only.

## Examples

A server on the work-stealing runtime: an acceptor task, then one task for
the connection it accepted, answered by a `TaskDispatcher`:

```mojo module
from std.testing import assert_equal
from async_rt.reactor.socket_io import try_io_connect, try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
)
from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.work_stealing.runtime import WorkStealingConfig, WorkStealingRuntime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.server_config import HttpServerConfig
from http_server.task_server import HttpTask, TaskDispatcher, TaskListener
from libc.owned_fd import OwnedFd


struct Hello(TaskDispatcher):
    def __init__(out self):
        pass

    def dispatch(mut self, var req: HttpRequest) raises -> HttpResponse:
        var resp = HttpResponse(Int32(200))
        var text = "hello " + req.path
        for i in range(len(text.as_bytes())):
            resp.body.append(text.as_bytes()[i])
        return resp^


def main() raises:
    var rt = WorkStealingRuntime[HttpTask[Hello]](
        WorkStealingConfig(
            blocking_queue=1, blocking_threads=1, max_registrations=64, max_tasks=64
        )
    )
    var reactor = rt.reactor()
    var listener = TaskListener.bind(reactor, inet_loopback_be(), UInt16(0), Int32(16))
    var port = listener.local_port()
    var acceptor = rt.spawn(HttpTask[Hello].acceptor(listener^))

    # A client connects and sends one request.
    var client = OwnedFd(socket_tcp_nonblocking())
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    _ = try_io_connect(client.raw(), Span[UInt8](addr))

    # The program spawns a connection task for each socket the acceptor took
    # (a server would also spawn the next acceptor with `take_listener()`).
    var acceptor_outcome = acceptor^.join()
    var accepted = acceptor_outcome.take_value()
    var fds = accepted.take_accepted()
    var conn = rt.spawn(
        HttpTask[Hello].connection(
            fds.take_at(0), reactor, Hello(), HttpServerConfig.default_ephemeral()
        )
    )

    var request = "GET /world HTTP/1.1\r\nhost: example\r\nconnection: close\r\n\r\n"
    var sent = 0
    while sent < len(request.as_bytes()):
        var w = try_io_write(client.raw(), request.as_bytes()[sent:])
        if w.is_ready():
            sent += Int(w.value())
        else:
            cpu_pause()  # the connect has not finished yet
    var answer = String()
    var buf = List[UInt8](length=512, fill=UInt8(0))
    while True:
        var r = try_io_read(client.raw(), Span(buf))
        if r.is_would_block():
            cpu_pause()
            continue
        if not r.is_ready() or r.value() == 0:
            break  # the task closed the connection after its answer
        for i in range(Int(r.value())):
            answer += chr(Int(buf[i]))
    assert_equal(
        answer,
        "HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: 12\r\n\r\nhello /world",
    )
    var conn_outcome = conn^.join()
    assert_equal(conn_outcome.take_value().requests(), 1)
    _ = rt^  # keep the runtime alive until the joins have returned
```

Routing, with path parameters, a wildcard, and the 404 / 405 distinction:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from std.collections.dict import Dict
from http_core.codec import HttpMethod
from http_server.routing import Router

comptime GET_ORDER = 1
comptime CREATE_ORDER = 2
comptime STATIC = 3


def main() raises:
    var router = Router()
    router.add(HttpMethod.get(), "/orders/:id", GET_ORDER)
    router.add(HttpMethod.post(), "/orders", CREATE_ORDER)
    router.add(HttpMethod.get(), "/static/*", STATIC)
    assert_equal(router.len(), 3)

    var params = Dict[String, String]()
    var hit = router.match_route(HttpMethod.get(), "/orders/42", params)
    assert_equal(hit.value(), GET_ORDER)
    assert_equal(params["id"], "42")
    assert_equal(router.match_route(HttpMethod.get(), "/static/css/site.css", params).value(), STATIC)

    # DELETE /orders/42: the path exists, the method does not -> 405, not 404.
    assert_false(router.match_route(HttpMethod.delete(), "/orders/42", params).__bool__())
    assert_true(router.has_path_match("/orders/42"))
    assert_false(router.has_path_match("/invoices/1"))  # -> 404
    assert_equal(len(router.allowed_methods("/orders/42")), 1)  # Allow: GET

    with assert_raises():
        router.add(HttpMethod.get(), "/orders/:id", 9)  # already registered
```

The CORS middleware answers a preflight itself and decorates ordinary
responses:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_server.middleware import CorsMiddleware, RequestContext


def main() raises:
    var cors = CorsMiddleware.permissive()
    var ctx = RequestContext.new()

    var preflight = HttpRequest(HttpMethod.options(), "/api/items")
    preflight.headers["origin"] = "https://app.example.com"
    preflight.headers["access-control-request-method"] = "POST"
    var early = cors.before(preflight, ctx)
    assert_true(Bool(early))
    assert_equal(Int(early.value().status), 204)
    assert_equal(early.value().headers["access-control-allow-origin"], "*")

    var get = HttpRequest(HttpMethod.get(), "/api/items")
    get.headers["origin"] = "https://app.example.com"
    assert_false(Bool(cors.before(get, ctx)))  # not a preflight: the handler runs
    var response = HttpResponse(status=Int32(200))
    cors.after(get, response, ctx)
    assert_equal(response.headers["access-control-allow-origin"], "*")
```

A handler that pulls each request body in pieces, on a server listening on
a Unix socket path. The body is five times `max_body_bytes`, which caps
only the buffered rounds:

```mojo module
from std.os import chdir, remove, rmdir
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.unix_stream import UnixStream
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_one_iteration_streamed,
)
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServerConfig
from http_server.unix_listener import UnixSocketHttpServer


struct CountUpload(StreamedRequestDispatcher):
    """Reads each body through one 1 KiB buffer; answers with its size."""

    var pieces: Int

    def __init__(out self):
        self.pieces = 0

    def dispatch_streamed[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        # The head is here before any body byte: refuse from it, or go on.
        var buf = List[UInt8](length=1024, fill=0)
        var total = 0
        while True:
            var n = body.read(Span(buf))  # the next piece; 0 at the end
            if n == 0:
                break
            self.pieces += 1
            total += n
        return HttpResponse.ok(String(total))


def main() raises:
    # A short relative path: an AF_UNIX address holds at most 107 bytes.
    var scratch = mkdtemp()
    chdir(scratch)
    var config = HttpServerConfig.default_ephemeral()
    config.max_body_bytes = 1000
    var unix = UnixSocketHttpServer.bind("upload.sock", config, Router())
    assert_equal(unix.path(), "upload.sock")
    var client = UnixStream.connect("upload.sock")

    var request = String(
        "PUT /blob HTTP/1.1\r\nHost: local\r\nContent-Length: 5000\r\n\r\n"
    )
    var wire = List[UInt8](request.as_bytes())
    wire.extend(List[UInt8](length=5000, fill=UInt8(ord("x"))))
    var sent = try_io_write(client.fd(), Span(wire))
    assert_equal(Int(sent.value()), len(wire))

    var handler = CountUpload()
    var answer = String()
    var buf = List[UInt8](length=4096, fill=0)
    for _ in range(200):  # one poll of the server's reactor at a time
        if answer.endswith("5000"):
            break
        _ = serve_one_iteration_streamed[
            CountUpload, BlockingRuntime[NoopSink]
        ](
            unix.server(),
            handler,
            timeout_us=Int32(20_000),
            body_idle_timeout_ms=1000,
        )
        var got = try_io_read(client.fd(), Span(buf))
        if got.is_ready():
            for i in range(Int(got.value())):
                answer += chr(Int(buf[i]))
    assert_true(answer.startswith("HTTP/1.1 200 OK\r\n"))
    assert_true(answer.endswith("\r\n\r\n5000"))
    assert_true(handler.pieces >= 5)  # 5,000 bytes through a 1,024-byte buffer
    _ = client^
    _ = unix^
    remove("upload.sock")  # the socket file stays until its owner removes it
    rmdir(scratch)
```

Limits on what one client may hold open, HTTP/1.1 and HTTP/2 on one port,
and a drain, on a server that reads the time from a clock the example moves:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from clock import ManualClock
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.conn_limits import ConnectionLimits
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig

comptime SECOND: UInt64 = 1_000_000_000


def main() raises:
    var config = HttpServerConfig.default_ephemeral()
    config.h2_prior_knowledge = True  # an HTTP/2 preface is served as h2
    config.limits.max_connections = 256  # the 257th waits in the kernel's queue
    config.limits.max_requests = 100  # the 100th answer says Connection: close
    config.limits.header_timeout_ns = 10 * SECOND
    config.limits.handshake_timeout_ns = 10 * SECOND
    config.limits.read_timeout_ns = 30 * SECOND
    config.limits.write_timeout_ns = 10 * SECOND
    config.limits.drain_timeout_ns = 10 * SECOND
    assert_equal(ConnectionLimits.none().max_connections, 0)  # 0: no limit

    var clock = ManualClock()
    var server = HttpServer[NoopGrpcDispatch, ManualClock](
        config=config, router=Router(), grpc=NoopGrpcDispatch(), clock=clock.copy()
    )
    assert_false(server.is_drained())  # no drain has begun
    _ = server.serve_one_iteration(Int32(1_000))
    clock.advance_ns(60 * SECOND)  # every limit runs on this clock
    server.begin_drain()  # accept nothing more; end what is open
    _ = server.serve_one_iteration(Int32(1_000))
    assert_true(server.is_drained())  # nothing was open
```

A gRPC service that checks the caller's bearer token from the call's
metadata, records who called, and refuses a duplicate job with status
details, called here as the serve loop calls it:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from http_core.codec.h2.hpack import HpackHeader
from http_core.transport.grpc_emit import (
    GRPC_KIND_UNARY,
    GrpcDispatch,
    GrpcResponse,
    GrpcStreamDispatch,
    GrpcStreamResponse,
)
from http_core.transport.grpc_metadata import GrpcMetadata

comptime CT = "application/grpc+proto"
comptime ALREADY_EXISTS: UInt8 = 6
comptime UNAUTHENTICATED: UInt8 = 16


def _answer(status: UInt8, message: String) -> GrpcResponse:
    return GrpcResponse(List[UInt8](), UInt16(200), status, message, CT, True)


struct Jobs(GrpcDispatch, GrpcStreamDispatch):
    var token: String
    var last_caller: String

    def __init__(out self, var token: String):
        self.token = token^
        self.last_caller = String("")

    def dispatch_grpc(
        mut self,
        path: String,
        content_type: String,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcResponse:
        var auth = metadata.get("authorization")
        if not auth or auth.value() != String("Bearer ") + self.token:
            return _answer(UNAUTHENTICATED, "missing or wrong bearer token")
        var agent = metadata.get("user-agent")
        if agent:
            self.last_caller = agent.value()
        # google.rpc.Status{code: 6} serialized: sent as
        # grpc-status-details-bin, base64.
        var details: List[UInt8] = [UInt8(0x08), UInt8(0x06)]
        var refused = _answer(ALREADY_EXISTS, "job exists")
        refused.grpc_status_details = details^
        return refused^

    def dispatch_grpc_stream(
        mut self,
        path: String,
        content_type: String,
        kind: UInt8,
        metadata: GrpcMetadata,
        request_body: List[UInt8],
    ) -> GrpcStreamResponse:
        return GrpcStreamResponse.unimplemented()

    def grpc_stream_kind(self, path: String) -> UInt8:
        return GRPC_KIND_UNARY


def main() raises:
    var jobs = Jobs("s3cret")
    var none = jobs.dispatch_grpc("/jobs.v1.Jobs/Submit", CT, GrpcMetadata(), List[UInt8]())
    assert_equal(Int(none.grpc_status), 16)  # no authorization: refused
    assert_false(Bool(none.grpc_status_details))

    # The serve loop builds the metadata from the call's header block.
    var headers = List[HpackHeader]()
    headers.append(HpackHeader(":method", "POST"))
    headers.append(HpackHeader(":path", "/jobs.v1.Jobs/Submit"))
    headers.append(HpackHeader("content-type", CT))
    headers.append(HpackHeader("authorization", "Bearer s3cret"))
    headers.append(HpackHeader("user-agent", "jobctl/2"))
    var metadata = GrpcMetadata.from_request_headers(headers)
    assert_equal(len(metadata), 3)  # no pseudo header
    assert_false(Bool(metadata.get(":path")))
    var answer = jobs.dispatch_grpc("/jobs.v1.Jobs/Submit", CT, metadata, List[UInt8]())
    assert_equal(Int(answer.grpc_status), 6)
    assert_true(Bool(answer.grpc_status_details))
    assert_equal(jobs.last_caller, "jobctl/2")
```

Serving it is `HttpServer[Jobs](config=..., router=..., tls_config=..., grpc=Jobs(...))`
over TLS, or the `(config, router, *, grpc, clock, tls_config)` constructor
with `h2_prior_knowledge` on a plaintext port, as in the example above.

A handler that answers a range of a file, and takes over a connection
after `101`, on a server listening on a Unix socket path:

```mojo module
from std.os import chdir, remove, rmdir
from std.pathlib import Path
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.unix_stream import UnixStream
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch_streamed import (
    StreamedRequestDispatcher,
    serve_one_iteration_streamed,
)
from http_server.file_body import FILE_BODY_CHUNK_BYTES, FileBody
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServerConfig
from http_server.unix_listener import UnixSocketHttpServer
from http_server.upgrade import UpgradedConnection


struct Archive(StreamedRequestDispatcher):
    """Answers `/archive` from a file, a range of it when asked, and hands
    `/live` over to its own protocol after `101`."""

    var path: String
    var body: Optional[FileBody]
    var live: Optional[UpgradedConnection]

    def __init__(out self, path: String):
        self.path = path
        self.body = None
        self.live = None

    def dispatch_streamed[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        mut body: RequestBodyReader,
    ) raises -> HttpResponse:
        if req.path == "/live":
            var switching = HttpResponse(status=Int32(101))
            switching.headers["upgrade"] = "demo"
            switching.headers["connection"] = "Upgrade"
            return switching^
        var file = FileBody.open(self.path)
        var head = file.answer(
            req, etag='"v1"', content_type="application/octet-stream"
        )
        # The head promises `remaining()` of the file's `size()` bytes.
        assert_true(file.remaining() <= file.size())
        self.body = file^  # the server takes it next, from take_file_body
        return head^

    def take_file_body(mut self) -> Optional[FileBody]:
        var out = Optional[FileBody]()
        swap(out, self.body)
        return out^

    def upgraded(mut self, var conn: UpgradedConnection) raises:
        self.live = conn^  # ours now; dropping it closes it


def serve_until(
    mut unix: UnixSocketHttpServer,
    mut handler: Archive,
    client: UnixStream,
    mut answer: String,
    end: String,
) raises:
    var buf = List[UInt8](length=4096, fill=0)
    for _ in range(200):  # one poll of the server's reactor at a time
        if answer.endswith(end):
            return
        _ = serve_one_iteration_streamed[
            Archive, BlockingRuntime[NoopSink]
        ](
            unix.server(),
            handler,
            timeout_us=Int32(20_000),
            body_idle_timeout_ms=1000,
        )
        var got = try_io_read(client.fd(), Span(buf))
        if got.is_ready():
            for i in range(Int(got.value())):
                answer += chr(Int(buf[i]))


def main() raises:
    var scratch = mkdtemp()
    chdir(scratch)  # a short socket path: an AF_UNIX address holds 107 bytes
    Path("archive.bin").write_text("0123456789")
    var unix = UnixSocketHttpServer.bind(
        "archive.sock", HttpServerConfig.default_ephemeral(), Router()
    )
    var client = UnixStream.connect("archive.sock")
    var handler = Archive("archive.bin")

    # A range of the file: 206 with exactly the asked bytes.
    var ask = String(
        "GET /archive HTTP/1.1\r\nHost: local\r\nRange: bytes=2-5\r\n\r\n"
    )
    _ = try_io_write(client.fd(), ask.as_bytes())
    var answer = String()
    serve_until(unix, handler, client, answer, "2345")
    assert_true(answer.startswith("HTTP/1.1 206 Partial Content\r\n"))
    assert_true(answer.find("content-range: bytes 2-5/10\r\n").or_else(-1) > 0)
    assert_true(FILE_BODY_CHUNK_BYTES >= 4)  # larger files go out in pieces

    # An upgrade: the bytes behind the head are the new protocol's first.
    var offer = String(
        "GET /live HTTP/1.1\r\nHost: local\r\nUpgrade: demo\r\n"
        "Connection: Upgrade\r\n\r\nhello"
    )
    _ = try_io_write(client.fd(), offer.as_bytes())
    var switched = String()
    serve_until(unix, handler, client, switched, "Upgrade\r\n\r\n")
    assert_true(switched.startswith("HTTP/1.1 101 Switching Protocols\r\n"))
    var conn = handler.live.take()  # the server no longer reads it
    assert_equal(unix.server().live_conn_count(), 0)
    assert_true(conn.fd() >= 0)  # to register with the handler's own reactor
    var buf = List[UInt8](length=16, fill=0)
    var n = conn.read(Span(buf), 1000)  # waits at most 1,000 ms
    var first = String()
    for i in range(n):
        first += chr(Int(buf[i]))
    assert_equal(first, "hello")
    var reply = String("bye")
    assert_equal(conn.write(reply.as_bytes()), 3)
    var back = List[UInt8](length=16, fill=0)
    var m = try_io_read(client.fd(), Span(back))
    assert_equal(Int(m.value()), 3)
    _ = conn^  # closes the connection
    _ = client^
    _ = unix^
    remove("archive.sock")
    remove("archive.bin")
    rmdir(scratch)
```

The listen port from a port flag's value:

```mojo module
from std.testing import assert_equal
from http_server.serving import DEFAULT_SERVE_PORT, parse_serve_port


def main() raises:
    assert_equal(parse_serve_port("9090"), 9090)
    assert_equal(parse_serve_port("0"), 0)  # the kernel picks a port
    assert_equal(parse_serve_port(""), DEFAULT_SERVE_PORT)
    assert_equal(parse_serve_port("70000"), DEFAULT_SERVE_PORT)  # out of range
    assert_equal(DEFAULT_SERVE_PORT, 8080)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/http_server`, version 0.1.0 (`mopm.toml`). The library is `src/http_server/`, its tests are `tests/`. It depends on async_rt, clock, containers, http_core, libc and log, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.clock >=0.1,<0.2`, `mojo-komira-ai.containers >=0.1,<0.2`, `mojo-komira-ai.http_core >=0.1,<0.2`, `mojo-komira-ai.libc >=0.1,<0.2` and `mojo-komira-ai.log >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `http_server` installs them with it. Its tests also use atomic_alias, runtime_paths and uuid (`[dev-dependencies]`), which the package does not record. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/http_server:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

The tests and the examples above bind Unix sockets below their directory. A macOS job of the farm may do that only when it asks, so the package's `mojo_package` and its `mojo_adopted_library` both say `access = ["loopback"]`: built for macOS, the test runs, `:lib` and the README's examples run on a Mac job that may bind them. Built for Linux nothing changes.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.http_server-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:http_server` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.

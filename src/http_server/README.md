# http_server

An HTTP server on `async_rt`'s reactor, over `http_core`'s codecs:
HTTP/1.1 (keep-alive, pipelining, chunked request bodies, `100-continue`),
HTTP/2 and TLS. The pieces:

- `HttpServer` with `HttpServerConfig`: binds, accepts and drives
  connections, handing each parsed `HttpRequest` to a dispatcher (the
  `RequestDispatcher` trait, or one of its context-carrying, suspendable or
  type-erased variants) and writing its `HttpResponse`.
- Streamed request bodies (`dispatch_streamed.mojo`): a
  `StreamedRequestDispatcher` is called with the request head as soon as it
  is parsed, and pulls the body through a `RequestBodyReader`
  (`request_body.mojo`) one buffer at a time; the server reads the socket
  only when the handler pulls. `max_body_bytes` does not apply to these
  bodies. Drive it with `serve_one_iteration_streamed`.
- `UnixSocketHttpServer` (`unix_listener.mojo`): an `HttpServer` that
  listens on an AF_UNIX socket path; every serve loop runs on it.
- `http_server.routing`: `Router` maps a method and a path pattern
  (`/users/:id` binds `id`; a trailing `/*` matches any suffix) to a handler
  id, tells a wrong method (405, with the path's methods for its `Allow`
  header) from an unknown path (404), and refuses a duplicate or malformed
  pattern when the route is added. `ComposedRoutes[*Services]` serves several
  `RoutedDispatcher`s (a dispatcher that can say which routes it has, such as
  a generated `<Service>Routes`) from one server: the first with a route for
  the request dispatches it, else 405 when any has the path, else 404.
- `http_server.middleware`: the `Middleware` trait (`before` may answer
  early, `after` sees every response), a `MiddlewareChain`, and built-ins for
  CORS, error mapping, request logging, tracing headers and metrics, plus
  fault reporting with an incident id. `Principal` carries who a request
  was authenticated as: its scheme (`jwt` or `session`; the constructor
  refuses any other), a subject, a `Claims` map the library never
  interprets, and optionally the `PresentedCredential`, which is not
  printable (`redacted()` to log, `expose()` to forward).
- `http_server.serving`: `ServerlessEntry`, the trait for a serving
  driver that runs one router on a platform's runtime (one conformer today,
  `GcpServerlessEntry`, for Google Cloud Run), and `parse_serve_port`.

It does not authenticate requests, serve static files or compress
responses, and it serves TLS on TCP only.

## Examples

Routing, with path parameters, a wildcard, and the 404 / 405 distinction:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_raises, assert_true -->
```mojo
from std.collections.dict import Dict
from http_core.codec import HttpMethod
from http_server.routing import Router

comptime GET_ORDER = 1
comptime CREATE_ORDER = 2
comptime STATIC = 3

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

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_server.middleware import CorsMiddleware, RequestContext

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

The listen port from a port flag's value:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from http_server.serving import DEFAULT_SERVE_PORT, parse_serve_port

assert_equal(parse_serve_port("9090"), 9090)
assert_equal(parse_serve_port("0"), 0)  # the kernel picks a port
assert_equal(parse_serve_port(""), DEFAULT_SERVE_PORT)
assert_equal(parse_serve_port("70000"), DEFAULT_SERVE_PORT)  # out of range
assert_equal(DEFAULT_SERVE_PORT, 8080)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/http_server`, version 0.1.0 (`mopm.toml`). The library is `src/http_server/`, its tests are `tests/`. It depends on async_rt, clock, containers, http_core and log, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2`, `mojo-komira-ai.clock >=0.1,<0.2`, `mojo-komira-ai.containers >=0.1,<0.2`, `mojo-komira-ai.http_core >=0.1,<0.2` and `mojo-komira-ai.log >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `http_server` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/http_server:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.http_server-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:http_server` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.

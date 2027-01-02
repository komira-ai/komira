# =============================================================================
# src/http_server/src/http_server/server_config.mojo — HttpServer's config and its builders
# =============================================================================
#
# `HttpServerConfig` (what a server listens on, its parser limits and its
# connection limits), `HttpServerStats`, the platform's reactor backend and
# the canned health response. server.mojo, which holds `HttpServer`, imports
# them, so `from http_server.server import HttpServerConfig` keeps working.
# =============================================================================

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_setup import inet_any_be, inet_loopback_be
from http_core.codec.h1.limits import (
    DEFAULT_MAX_BODY_BYTES,
    DEFAULT_MAX_HEADERS,
    DEFAULT_MAX_HEADER_BYTES,
    DEFAULT_MAX_REQUEST_LINE_BYTES,
    DEFAULT_MAX_TOTAL_HEADER_BYTES,
    ParseLimits,
)
from http_server.conn_limits import ConnectionLimits
from http_server.connection import RESP_BUF_CAP


# =============================================================================
# §1 — Server config.
# =============================================================================


@fieldwise_init
struct HttpServerStats(Copyable, Movable, Deinitable):
    """Cumulative request + byte counters from a `serve_for_iterations`
    invocation. Used by tests to assert progress."""
    var reqs_handled: Int64
    var bytes_sent: Int64


@fieldwise_init
struct HttpServerConfig(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """Server config.

    Fields:
      port    — listen port; 0 == ephemeral (kernel picks).
      backlog — listen() backlog. 4096.

    Fields (bind address):
      bind_addr_be — IPv4 bind address in network byte order. Defaults
                     to `inet_loopback_be()` (127.0.0.1) so all existing
                     test/bench behavior is preserved. A container/k8s
                     deployment must set this to `inet_any_be()` (0.0.0.0)
                     so the listener is reachable from outside the pod's
                     own netns (readiness probe + Service/NodePort).

    Fields (parser hardening — defaults match
    `ParseLimits.defaults()`):
      max_headers              — max # of header lines per request.
      max_header_bytes         — max bytes per header line.
      max_total_header_bytes   — max aggregate header section size.
      max_body_bytes           — max body bytes (Content-Length cap +
                                  chunked decoder accumulator cap).
      max_request_line_bytes   — max request-line bytes; overflow → 414.
      enable_expect_continue   — accept Expect: 100-continue.
                                  When False, all Expect headers are
                                  rejected with 417.

    Fields (connections):
      h2_prior_knowledge — on a plaintext listener, serve a connection
                           whose first bytes are the HTTP/2 client preface
                           as h2 (RFC 9113 §3.3), and any other as
                           HTTP/1.1: one port for both, as a gRPC and JSON
                           service needs. False (the default) serves every
                           plaintext connection as HTTP/1.1. The
                           `serve_one_iteration`, `_dispatch` and
                           `_dispatch_chained` loops serve it; h2 requests
                           go to the router and the gRPC service, not to a
                           dispatcher or middleware.
      limits             — what one client may hold open: a connection
                           cap, time limits, answers per connection, the
                           drain's time (`ConnectionLimits`). The default,
                           `ConnectionLimits.none()`, limits nothing.

    Fields (logging):
      trace_project — the cloud project id that fault and error-response log
                      lines on the dispatch path qualify their trace with
                      (`projects/<id>/traces/<trace>`). Empty (the default)
                      omits that field; the plain `trace_id` is still written.
                      The chained path takes it from the chain instead
                      (`MiddlewareChain.with_trace_project`).
    """
    var port: UInt16
    var backlog: Int32
    # IPv4 bind address in network byte order. Default loopback (set in the
    # factories below) preserves existing behavior; servers facing a
    # container network set this to inet_any_be() (0.0.0.0).
    var bind_addr_be: UInt32
    var max_headers: Int
    var max_header_bytes: Int
    var max_total_header_bytes: Int
    var max_body_bytes: Int
    var max_request_line_bytes: Int
    var enable_expect_continue: Bool
    var h2_prior_knowledge: Bool
    var limits: ConnectionLimits
    var trace_project: String

    @staticmethod
    def default_ephemeral() -> HttpServerConfig:
        return HttpServerConfig(
            port=UInt16(0),
            backlog=Int32(4096),
            bind_addr_be=inet_loopback_be(),
            max_headers=DEFAULT_MAX_HEADERS,
            max_header_bytes=DEFAULT_MAX_HEADER_BYTES,
            max_total_header_bytes=DEFAULT_MAX_TOTAL_HEADER_BYTES,
            max_body_bytes=DEFAULT_MAX_BODY_BYTES,
            max_request_line_bytes=DEFAULT_MAX_REQUEST_LINE_BYTES,
            enable_expect_continue=True,
            h2_prior_knowledge=False,
            limits=ConnectionLimits.none(),
            trace_project=String(""),
        )

    @staticmethod
    def with_port(port: UInt16) -> HttpServerConfig:
        var c = HttpServerConfig.default_ephemeral()
        c.port = port
        return c^

    @staticmethod
    def with_port_bind_any(port: UInt16) -> HttpServerConfig:
        """Like `with_port`, but binds the listener on INADDR_ANY (0.0.0.0) so it
        is reachable from OUTSIDE the pod's own container netns. Container / k8s /
        Cloud Run serving paths MUST use this (a 127.0.0.1-bound listener is
        unreachable by a Service / NodePort / Cloud Run startup-probe — the
        loopback default exists only to preserve test/bench behavior). The
        deployment serve path is the one site that opts into the all-interfaces
        bind explicitly."""
        var c = HttpServerConfig.default_ephemeral()
        c.port = port
        c.bind_addr_be = inet_any_be()
        return c^

    def to_parse_limits(self) -> ParseLimits:
        """Materialize a ParseLimits view of the parser-relevant fields.

        The transport layer threads this into `parse_request_head` per
        request. Pure read-only projection.
        """
        return ParseLimits(
            max_headers=self.max_headers,
            max_header_bytes=self.max_header_bytes,
            max_total_header_bytes=self.max_total_header_bytes,
            max_body_bytes=self.max_body_bytes,
            max_request_line_bytes=self.max_request_line_bytes,
        )


# =============================================================================
# §2 — Comptime-selected reactor backend.
# =============================================================================


def _build_reactor() raises -> Reactor[NoopSink]:
    """Build a Reactor[NoopSink] with the platform's native backend."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](
            NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE,
        )
    else:
        return Reactor[NoopSink](
            NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL,
        )


# =============================================================================
# §3 — Pre-built canned response (the default dispatch is "always 200
#       hello" through serve_read_round; the real handler invocation
#       runs through Router).
# =============================================================================
# This response is the baseline that lets `serve_read_round` plumb
# bytes end-to-end. The functional e2e test asserts 200 status. Real
# Router/Handler dispatch (request-parse + route-match + handler-invoke +
# response-build) goes through `serve_read_round_dispatch`.


def _build_default_health_response_bytes(
    mut out: Array[UInt8, RESP_BUF_CAP],
) -> Int:
    """Fill `out` with a canned 200 OK response. Returns response length.

    RESP_BUF_CAP-SITE AUDIT: this is the FIXED canned health
    response (~92 bytes). It is NOT the large-handler path — real handler
    responses go through `serve_read_round_dispatch` which serializes its
    own growable `List[UInt8]` and writes via `_write_all_or_buffer` (no
    cap). The `i < RESP_BUF_CAP` guard below only bounds this small static
    string into its fixed `_resp_buf` Array; the canned string is
    a compile-time constant well under 1024 bytes, so no truncation can
    occur. If this canned response ever grows past RESP_BUF_CAP, the
    constant string would need to grow `_resp_buf` too — but that path is
    unrelated to the large dynamic-response flush this module otherwise
    handles via the pending-write List.
    """
    var body = String(
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        "Content-Length: 13\r\nConnection: keep-alive\r\n\r\n"
        "Hello, World!"
    )
    var body_bytes = body.as_bytes()
    var n = len(body_bytes)
    var i = 0
    while i < n and i < RESP_BUF_CAP:
        out[i] = body_bytes[i]
        i = i + 1
    return n

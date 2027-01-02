# =============================================================================
# src/http_server/src/http_server/server.mojo — public HttpServer surface
# =============================================================================
#
# The public HTTP server: ties the L0 transport
# (accept loop / connection state machine / reactor) to L4 routing
# (Router). This version is single-threaded; a multi-pthread SO_REUSEPORT
# variant is a separate concern.
#
# Single-threaded design:
#   * Functional bring-up test only needs ONE pthread + ONE listener +
#     ONE accept loop. Multi-pthread parity is a perf concern, not a
#     correctness concern.
#   * A macOS listener-fd born-blocking issue with several pthreads
#     accepting on one port is sidestepped by single-threaded operation;
#     multi-pthread SO_REUSEPORT testing belongs to that variant.
#   * The reactor + accept_loop primitives in transport/ are MULTI-pthread
#     ready — `HttpServerMultiWorker` (a follow-on shape) just spawns N
#     of these in pthreads. Not adding parallel API; the single-pthread
#     shape composes into multi-pthread via the same primitives.
# =============================================================================

from std.collections.dict import Dict

from async_rt.reactor.completion_queue import (
    Completion,
    INTEREST_READ,
    INTEREST_WRITE,
)
from clock import Clock, MonotonicClock
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.tcp_stream import TcpListener
from async_rt.runtime.runtime_trait import Runtime
from async_rt.ops.waker_sink import NoopSink
from containers.slab import Slab

from http_core.codec import (
    HttpMethod,
    HttpRequest,
    HttpResponse,
    status_text,
)
from http_core.codec.h2 import H2ConnectionState
from http_server.middleware.chain import MiddlewareChain
from http_server.routing import Router
from http_core.tls.conn import (
    CONN_STATE_CLOSED as TLS_CONN_STATE_CLOSED,
    TlsStream,
)
from http_core.tls.handshake_state import (
    CONN_STATE_TLS_HANDSHAKE_IN,
    CONN_STATE_TLS_HANDSHAKE_OUT,
    is_tls_handshake_state,
)
from http_core.tls.s2n_shim import (
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
)
from http_server.accept_loop import (
    accept_one_and_register,
    accept_one_and_register_tls,
    close_and_remove,
    drive_tls_handshake,
    resume_pending_write,
    serve_read_round,
    serve_read_round_chained,
    serve_read_round_tls,
)
from http_server.connection import (
    CONN_STATE_H2_ACTIVE,
    CONN_STATE_H2_PREFACE_WAIT,
    CONN_STATE_READING,
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
    REQ_BUF_BYTES,
    RESP_BUF_CAP,
    is_h2_state,
)
from http_server.middleware.middleware import Middleware
from http_server.conn_limits import (
    _enforce_limits,
    _note_progress,
)
from http_server.h2_io import _SNIFF_ENDED, _SNIFF_H1, _SNIFF_WAIT, _sniff_preface
from http_server.server_config import (
    HttpServerConfig,
    HttpServerStats,
    _build_default_health_response_bytes,
    _build_reactor,
)
from http_server.dispatch import (
    CtxRequestDispatcher,
    ErasedDispatcher,
    RequestDispatcher,
    SuspendableDispatcher,
    serve_read_round_dispatch,
    serve_read_round_dispatch_chained,
    serve_read_round_erased,
    serve_read_round_suspendable,
    write_delivered_to_conn,
)

from async_rt.runtime.shared_erasure import ErasedHandlerDriver
from async_rt.runtime.suspendable_handler import (
    HANDLER_OP_ID_BIAS,
    SuspendableHandlerDriver,
)
from http_server.serve_h2 import serve_read_round_h2
from http_core.transport.grpc_emit import (
    GrpcDispatch,
    GrpcStreamDispatch,
    NoopGrpcDispatch,
)


# =============================================================================
# §4 — HttpServer.
# =============================================================================


struct HttpServer[
    G: GrpcDispatch & GrpcStreamDispatch = NoopGrpcDispatch,
    C: Clock = MonotonicClock,
](
    Movable, Deinitable
):
    """HTTP/1.1 plaintext server. Single-threaded accept loop.

    parameterized over `G: GrpcDispatch`
    (default `NoopGrpcDispatch`). The default keeps ALL existing
    non-gRPC call sites unchanged: `HttpServer(config, router)` /
    `HttpServer(config, router, tls_config)` resolve to
    `HttpServer[NoopGrpcDispatch]`, whose gRPC requests answer
    `grpc-status: 12` (UNIMPLEMENTED) — the server still speaks valid
    gRPC even with no service wired. To serve a real gRPC service
    (e.g. `connect.ConnectService`, which conforms to
    `GrpcDispatch`), use the `(config, router, tls_config, grpc)`
    constructor; the live h2 serve loop then routes gRPC requests to
    `grpc.dispatch_grpc(...)` and emits HEADERS+DATA+grpc-status-trailer.

    `C: Clock` (default `MonotonicClock`) is where the connection limits
    (`HttpServerConfig.limits`) read the time; the `(config, router, *,
    grpc, clock, tls_config)` constructor sets it, so a test moves the
    time with a `ManualClock`.

    Movable but NOT Copyable — owns the listener fd + reactor + the
    per-pthread connection state (conn slab + fd→idx Dict + IO buffers).

    Lifecycle:
      1. `HttpServer(config, router)` — binds listener, builds reactor,
         initializes per-pthread conn state. Does NOT start accepting
         yet; caller queries `local_port()` if port==0 was requested.
      2. `serve_for_iterations(...)` — drives a bounded number of poll
         cycles. State (conn slab, fd→idx, accumulators) persists
         across calls so a test can step the loop in slices.
      3. `begin_drain()` then serving until `is_drained()` — the
         connections finish (or are cut at the drain's time limit).
      4. `__del__` — closes the listener + reactor; outstanding conns
         are RAII-closed by the slab teardown.

    Failure modes:
      - `bind()` raises on bind/listen errors (port in use, etc.).
      - Per-conn errors are isolated to the conn (close + remove).
    """

    var _reactor: Reactor[NoopSink]
    var _listener: TcpListener
    var _router: Router
    var _config: HttpServerConfig
    var _listen_fd: Int32
    # Per-pthread state. Lives on the server so it survives across
    # multiple `serve_for_iterations` calls in a test — dropping it
    # between iterations would close all accepted conn fds.
    var _conns: Slab[ConnEntry]
    var _fd_to_idx: Dict[Int, Int]
    var _io_buf: Array[UInt8, REQ_BUF_BYTES]
    var _resp_buf: Array[UInt8, RESP_BUF_CAP]
    var _resp_len: Int
    var _reqs_handled: Int64
    var _bytes_sent: Int64
    # optional middleware chain. When None, the canned-bytes
    # path runs (serve_read_round). When Some, the chain-integration
    # path runs (serve_read_round_chained) which threads parsed requests
    # through the chain + serializes the response back to bytes.
    var _chain: Optional[MiddlewareChain]
    # Optional TLS config. When Some, the accept
    # loop wraps each accepted fd in a TlsStream and drives the s2n-tls
    # handshake before the HTTP/1.1 parser sees any bytes. When None
    # (the default), the plaintext path runs unchanged.
    #
    # Stored on HttpServer (not on the Copyable HttpServerConfig)
    # because TlsConfig is Movable-not-Copyable: it owns an
    # OwnedPointer-of-handle that would double-free on copy. The slot
    # brief said "HttpServerConfig gains tls_config" but TlsConfig's
    # non-copyability forces this minor variance — the practical UX
    # (one new field on the server-builder) is identical.
    var _tls_config: Optional[TlsConfig]
    # the gRPC dispatch seam. For the default
    # `G = NoopGrpcDispatch` this answers every gRPC request with
    # UNIMPLEMENTED; a gRPC service (ConnectService) is installed via the
    # `(config, router, tls_config, grpc)` constructor.
    var _grpc: Self.G
    # The time of the connection limits (`HttpServerConfig.limits`):
    # `MonotonicClock` unless a test hands in a `ManualClock`.
    var _clock: Self.C
    # `begin_drain` was called, and when.
    var _draining: Bool
    var _drain_started_ns: UInt64
    # The connection cap stopped an accept with the listener's queue maybe
    # not empty: its readiness is edge-triggered, so the next accept is
    # tried once a connection ends (`_after_events`).
    var _backlogged: Bool

    def __init__(
        out self: HttpServer[NoopGrpcDispatch],
        config: HttpServerConfig,
        var router: Router,
    ) raises:
        """Construct a plaintext HTTP/1.1 server.

        Resolves to `HttpServer[NoopGrpcDispatch]` — gRPC requests answer
        UNIMPLEMENTED. Use the 4-arg constructor to wire a real gRPC
        service."""
        self = HttpServer[NoopGrpcDispatch](
            config,
            router^,
            TcpListener.bind_reuseport(
                config.bind_addr_be, config.port, config.backlog,
            ),
            Optional[TlsConfig](),
            NoopGrpcDispatch(),
            MonotonicClock(),
        )

    @staticmethod
    def from_listening_fd(
        config: HttpServerConfig,
        var router: Router,
        listen_fd: Int32,
    ) raises -> HttpServer[NoopGrpcDispatch]:
        """Construct a plaintext HTTP/1.1 server over a PRE-BOUND, externally
        owned shared listening fd — the macOS shared-accept (prefork) path.

        Call as `HttpServer.from_listening_fd(config=..., router=...,
        listen_fd=...)`. Delegates to the `(config, router, listen_fd: Int32)`
        `__init__` overload below (Int32 vs TlsConfig disambiguates it from the
        3-arg TLS constructor). It is byte-identical to the 2-arg `__init__`
        EXCEPT it wraps the supplied `listen_fd` (already
        `socket`+`bind`+`listen`-ed by the prefork master) via
        `TcpListener.from_listening_fd(listen_fd, owns_fd=False)` instead of
        `TcpListener.bind_reuseport(...)`. Each of N workers calls this with the
        SAME shared fd; each registers it for READ on its OWN reactor and
        `try_accept()`s on it, so the kernel's single accept queue load-balances
        new connections across whichever worker is ready (the classic POSIX
        prefork model, which works on macOS where SO_REUSEPORT does NOT
        load-balance).

        The listener does NOT own the fd (`owns_fd=False`) — the master closes
        it exactly once after joining all workers (search_server_main.main()).
        The serve loop (`serve_one_iteration_dispatch[D, RT]`) is fully
        fd-agnostic — it polls `self._reactor`, sees the shared `self._listen_fd`
        become READ-ready, and calls `accept_one_and_register(self._listener,
        ...)` (non-blocking accept) — no assumption that the listener bound its
        own socket.

        A shared listener lets several servers in one process accept from
        one socket.
        """
        return HttpServer[NoopGrpcDispatch](config, router^, listen_fd)

    def __init__(
        out self: HttpServer[NoopGrpcDispatch],
        config: HttpServerConfig,
        var router: Router,
        listen_fd: Int32,
    ) raises:
        """MacOS shared-accept out-init body (see `from_listening_fd`).
        The same as the 2-arg `__init__` EXCEPT the listener wraps the
        borrowed shared fd (owns_fd=False) instead of binding a new socket.
        Each worker registers the SHARED fd for READ on its OWN reactor; that
        registration is torn down by its reactor's __del__ (and deregistered
        by the borrowed listener's __del__ on drop). Disambiguated from the
        3-arg TLS `__init__` by `listen_fd: Int32` vs `tls_config:
        TlsConfig`."""
        self = HttpServer[NoopGrpcDispatch](
            config,
            router^,
            TcpListener.from_listening_fd(listen_fd, owns_fd=False),
            Optional[TlsConfig](),
            NoopGrpcDispatch(),
            MonotonicClock(),
        )

    def __init__(
        out self: HttpServer[NoopGrpcDispatch],
        config: HttpServerConfig,
        var router: Router,
        var tls_config: TlsConfig,
    ) raises:
        """Construct a TLS-enabled HTTPS/1.1 server.

        The TlsConfig is owned by the server for its entire lifetime
        (each accepted TlsStream holds a non-owning ref into it; per
        the config's stable address inside the server's
        Optional[TlsConfig] satisfies the lifetime contract).

        Accepted conns drive the s2n handshake before the HTTP/1.1
        parser sees any bytes; once the handshake completes the
        conn-level state machine transitions to CONN_STATE_READING and
        the parser runs against decrypted plaintext.

        The accept path sets each
        new fd non-blocking before the TlsStream wraps it.
        """
        self = HttpServer[NoopGrpcDispatch](
            config,
            router^,
            TcpListener.bind_reuseport(
                config.bind_addr_be, config.port, config.backlog,
            ),
            Optional[TlsConfig](tls_config^),
            NoopGrpcDispatch(),
            MonotonicClock(),
        )

    def __init__(
        out self: HttpServer[Self.G, MonotonicClock],
        config: HttpServerConfig,
        var router: Router,
        var tls_config: TlsConfig,
        var grpc: Self.G,
    ) raises:
        """Construct a TLS-enabled HTTPS server with a gRPC
        service wired into the h2 serve loop.

        Identical to the 3-arg TLS constructor, but installs `grpc` (a
        `GrpcDispatch` conformer — canonically a
        `connect.ConnectService`) as the live gRPC dispatch seam.
        gRPC requests over the h2/ALPN path are routed to
        `grpc.dispatch_grpc(path, content_type, metadata, body)` and
        answered with a HEADERS+DATA+grpc-status-trailer response. The
        service is owned by
        the server for its entire lifetime; the per-connection serve loop
        borrows it by `mut` ref each round (`serve_read_round_h2[G]`), so
        there is NO lifetime hazard between the registry and the loop — the
        registry outlives every per-connection dispatch by construction.
        """
        self = HttpServer[Self.G, MonotonicClock](
            config,
            router^,
            TcpListener.bind_reuseport(
                config.bind_addr_be, config.port, config.backlog,
            ),
            Optional[TlsConfig](tls_config^),
            grpc^,
            MonotonicClock(),
        )

    def __init__(
        out self,
        config: HttpServerConfig,
        var router: Router,
        *,
        var grpc: Self.G,
        var clock: Self.C,
        var tls_config: Optional[TlsConfig] = None,
    ) raises:
        """Construct a server that serves `grpc` on its h2 connections and
        reads the time of its connection limits from `clock`
        (`HttpServerConfig.limits`): `MonotonicClock` in production, a
        `ManualClock` the test moves in a test. Plaintext, unless
        `tls_config` is given; on a plaintext port with
        `HttpServerConfig.h2_prior_knowledge` set, a client that starts with
        the HTTP/2 preface is served as h2, so one port serves HTTP/1.1 and
        gRPC."""
        self = Self(
            config,
            router^,
            TcpListener.bind_reuseport(
                config.bind_addr_be, config.port, config.backlog,
            ),
            tls_config^,
            grpc^,
            clock^,
        )

    def __init__(
        out self,
        config: HttpServerConfig,
        var router: Router,
        var listener: TcpListener,
        var tls_config: Optional[TlsConfig],
        var grpc: Self.G,
        var clock: Self.C,
    ) raises:
        """Every constructor ends here, with its bound `listener`. Registers
        the listener for READ (accept-ready) so the reactor surfaces it in
        poll_completions, and starts with an empty connection table.

        The registration handle is dropped on purpose: a long-lived
        registration on an fd the server holds until it drops ends with the
        multiplexer fd, which the reactor's __del__ closes (the usual
        `_ = listen_reg` pattern)."""
        self._reactor = _build_reactor()
        self._listener = listener^
        self._listen_fd = self._listener.fd()
        self._router = router^
        self._config = config
        var _reg = self._reactor.register_long_lived(
            self._listen_fd, INTEREST_READ,
        )
        _ = _reg
        # Per-pthread state.
        self._conns = Slab[ConnEntry]()
        self._fd_to_idx = Dict[Int, Int]()
        self._io_buf = Array[UInt8, REQ_BUF_BYTES](fill=UInt8(0))
        self._resp_buf = Array[UInt8, RESP_BUF_CAP](fill=UInt8(0))
        self._resp_len = _build_default_health_response_bytes(self._resp_buf)
        self._reqs_handled = Int64(0)
        self._bytes_sent = Int64(0)
        self._chain = Optional[MiddlewareChain]()
        self._tls_config = tls_config^
        self._grpc = grpc^
        self._clock = clock^
        self._draining = False
        self._drain_started_ns = 0
        self._backlogged = False

    def install_middleware(mut self, var chain: MiddlewareChain):
        """Install a MiddlewareChain. Once installed, the server's
        serve_one_iteration routes requests through the chain instead
        of the canned-bytes shortcut.

        The chain is owned by the server for the rest of its life.
        Subsequent calls REPLACE the chain (the old one is dropped).
        """
        self._chain = Optional[MiddlewareChain](chain^)

    def has_middleware(self) -> Bool:
        """True iff a MiddlewareChain has been installed."""
        return Bool(self._chain)

    def middleware_chain_ref(
        ref self,
    ) -> ref [self._chain] Optional[MiddlewareChain]:
        """Borrow the optional middleware chain (test diagnostic)."""
        return self._chain

    def local_port(self) raises -> UInt16:
        """Return the kernel-assigned ephemeral port (when port=0 was
        passed). For non-zero ports, returns the configured value."""
        return self._listener.local_port()

    def listen_fd(self) -> Int32:
        """Return the listener fd (test diagnostic)."""
        return self._listen_fd

    def live_conn_count(self) -> Int:
        """Return the number of live (accepted, not-yet-closed) connections in
        the conn slab (diagnostic — an fd-leak / conn-leak shows up here as a
        monotonically growing count)."""
        return self._conns.len()

    def router(ref self) -> ref [self._router] Router:
        """Borrow the router (test diagnostic)."""
        return self._router

    def is_tls_enabled(self) -> Bool:
        """True iff this server was constructed with a TlsConfig (the
        `with_tls` ctor variant). Surfaced for tests + diagnostics."""
        return Bool(self._tls_config)

    def begin_drain(mut self):
        """Start a drain: from the next serve iteration on, no connection is
        accepted, an idle HTTP/1.1 connection is closed, a busy one closes
        after its answer (`Connection: close`), an h2 one is told GOAWAY and
        closed, and once `HttpServerConfig.limits.drain_timeout_ns` has
        passed every connection still open is cut (http_server.conn_limits).
        Serve on until `is_drained()`. A second call changes nothing."""
        if self._draining:
            return
        self._draining = True
        self._drain_started_ns = self._clock.now_ns()

    def is_drained(self) -> Bool:
        """True once a drain has begun and no connection is left."""
        return self._draining and self._conns.len() == 0

    def _accept_room(self) -> Int:
        """How many more connections may be accepted now: none while the
        server drains, all it is offered with no connection cap."""
        if self._draining:
            return 0
        var cap = self._config.limits.max_connections
        if cap <= 0:
            return Int.MAX
        return cap - self._conns.len()

    def _accept_new(mut self) raises:
        """Accept what the listener holds, as far as `_accept_room` allows,
        each connection's clocks starting now. When the cap stops the
        accepting, the rest waits in the kernel's queue and `_after_events`
        accepts it once a connection ends. Raises when registering an
        accepted connection with the reactor fails."""
        var room = self._accept_room()
        var accepted = 0
        if room > 0:
            var now = self._clock.now_ns()
            var cap = self._config.limits.max_requests
            if self._tls_config:
                ref tls_cfg = self._tls_config.value()
                accepted = accept_one_and_register_tls(
                    self._listener,
                    self._reactor,
                    self._conns,
                    self._fd_to_idx,
                    tls_cfg,
                    room,
                    now,
                    cap,
                )
            else:
                accepted = accept_one_and_register(
                    self._listener,
                    self._reactor,
                    self._conns,
                    self._fd_to_idx,
                    room,
                    now,
                    cap,
                )
        self._backlogged = not self._draining and accepted >= room

    def _after_events(mut self, completions: List[Completion]) raises:
        """The end of every serve iteration: the connections the poll
        reported made progress, the time limits and the drain are applied
        (`_enforce_limits`), and a listener queue the cap left waiting is
        accepted from when a connection has ended."""
        var now = self._clock.now_ns()
        _note_progress(self._conns, self._fd_to_idx, completions, now)
        _enforce_limits(
            self._conns,
            self._fd_to_idx,
            self._config.limits,
            now,
            self._draining,
            self._drain_started_ns,
            self._bytes_sent,
        )
        if self._backlogged and self._accept_room() > 0:
            self._accept_new()

    def _serve_h2_or_sniff(mut self, idx: Int) raises -> Bool:
        """Serve the event of plaintext connection `idx` when it speaks h2,
        or when it has not yet shown which protocol it speaks
        (`HttpServerConfig.h2_prior_knowledge`). True when the event was
        served here; False when it is the HTTP/1.1 round's (a TLS
        connection is always the caller's)."""
        if self._conns[idx].is_tls():
            return False
        if not self._conns[idx].is_h2():
            if not self._config.h2_prior_knowledge or self._conns[idx]._sniffed:
                return False
            var seen = _sniff_preface(self._conns[idx], self._io_buf)
            if seen == _SNIFF_H1:
                return False
            if seen == _SNIFF_ENDED:
                close_and_remove(self._conns, self._fd_to_idx, idx)
                return True
            if seen == _SNIFF_WAIT:
                return True
        var keep_alive = serve_read_round_h2(
            self._conns[idx],
            self._router,
            self._grpc,
            self._reqs_handled,
            self._bytes_sent,
        )
        if not keep_alive:
            close_and_remove(self._conns, self._fd_to_idx, idx)
        return True

    def serve_one_iteration(
        mut self,
        timeout_us: Int32,
    ) raises -> Int:
        """Drive ONE poll_completions cycle. Returns the number of events
        processed (accept events + read/write events combined).

        Operates on the server's persistent state (`self._conns`,
        `self._fd_to_idx`, etc.) so multiple invocations compose
        cleanly — the test driver can step the loop in slices without
        losing accepted conns between calls.

        TLS-enabled servers (when self._tls_config is Some) route accept
        and per-conn events through the TLS path: handshake-driver while
        mid-handshake, plaintext-codec via TlsStream.read_app/write_app
        once the handshake completes.
        """
        var completions = self._reactor.poll_completions(timeout_us)
        var n_events = len(completions)
        var i = 0
        while i < n_events:
            var c = completions[i]
            var ev_fd = Int32(c.op_id)
            if ev_fd == self._listen_fd:
                # New conn(s) waiting in the accept queue.
                try:
                    self._accept_new()
                except e:
                    _ = e  # cov: unreachable accept_one_and_register raises only if registering a just-accepted fd fails
                i = i + 1
                continue

            var maybe_idx = self._fd_to_idx.find(Int(ev_fd))
            if not maybe_idx:
                # Stale event for a conn we already dropped. Benign.
                i = i + 1
                continue
            var idx = maybe_idx.value()

            # TLS-aware dispatch.
            # If this conn is mid-handshake, drive one handshake step.
            # If handshake completed this step, fall through to the
            # plaintext-equivalent read round via serve_read_round_tls.
            if self._conns[idx].is_tls():
                if is_tls_handshake_state(self._conns[idx]._state):
                    var hs = drive_tls_handshake(self._conns[idx])
                    var hs_outcome = hs[0]
                    var hs_mask = hs[1]
                    var hs_next_state = hs[2]
                    self._conns[idx]._state = hs_next_state
                    if hs_outcome == TLS_OUTCOME_ERROR:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                        i = i + 1
                        continue
                    # Update reactor interest if needed.
                    if hs_mask != 0 and (
                        hs_mask != self._reactor.interest_set(self._conns[idx]._reg)
                    ):
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, hs_mask,
                            )
                        except e:
                            _ = e
                            try:
                                close_and_remove(  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                _ = e2  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            i = i + 1  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            continue  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                    # If still mid-handshake (outcome was BLOCKED_*),
                    # return to the event loop and wait.
                    if hs_outcome != TLS_OUTCOME_DONE:
                        i = i + 1
                        continue
                    # The header clock starts at the end of the handshake.
                    self._conns[idx]._since_ns = self._clock.now_ns()
                    # handshake just completed.
                    # Read back the ALPN-negotiated protocol and pivot.
                    var alpn_opt = self._conns[idx].tls_stream_ref(
                    ).value().negotiated_protocol()
                    if alpn_opt:
                        if alpn_opt.value() == String("h2"):
                            # ALPN selected h2 → install H2ConnectionState
                            # and transition to CONN_STATE_H2_PREFACE_WAIT.
                            # Subsequent read events drive serve_read_round_h2.
                            self._conns[idx].install_h2_state(
                                H2ConnectionState()
                            )
                            self._conns[idx]._state = (
                                CONN_STATE_H2_PREFACE_WAIT
                            )
                    # "http/1.1" / None → h1 path unchanged (state was
                    # set to CONN_STATE_READING by drive_handshake DONE).

                # h2 dispatch branch.
                if self._conns[idx].is_h2():
                    var keep_alive_h2 = serve_read_round_h2(
                        self._conns[idx],
                        self._router,
                        self._grpc,
                        self._reqs_handled,
                        self._bytes_sent,
                    )
                    if not keep_alive_h2:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                    i = i + 1
                    continue

                # Post-handshake or already-handshaked: TLS read round (h1).
                var keep_alive = serve_read_round_tls(
                    self._conns[idx],
                    self._io_buf,
                    self._resp_buf,
                    self._resp_len,
                    self._config.to_parse_limits(),
                    self._config.enable_expect_continue,
                    self._reqs_handled,
                    self._bytes_sent,
                )
                if not keep_alive:
                    try:
                        close_and_remove(
                            self._conns, self._fd_to_idx, idx,
                        )
                    except e:
                        _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # Plaintext path.
            if self._serve_h2_or_sniff(idx):
                i = i + 1
                continue
            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                var drained = resume_pending_write(
                    self._conns[idx], self._bytes_sent,
                )
                if drained:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_READ:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_READ,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                _ = e2  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            i = i + 1  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            continue  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                    # After draining the pending write, try one more
                    # read round to absorb any pipelined follow-up
                    # requests buffered by the kernel.
                    var keep_alive: Bool
                    if self._chain:
                        ref chain_ref = self._chain.value()
                        keep_alive = serve_read_round_chained(
                            self._conns[idx],
                            self._io_buf,
                            self._config.to_parse_limits(),
                            self._config.enable_expect_continue,
                            chain_ref,
                            self._reqs_handled,
                            self._bytes_sent,
                        )
                    else:
                        keep_alive = serve_read_round(
                            self._conns[idx],
                            self._io_buf,
                            self._resp_buf,
                            self._resp_len,
                            self._config.to_parse_limits(),
                            self._config.enable_expect_continue,
                            self._reqs_handled,
                            self._bytes_sent,
                        )
                    if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                        if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                            try:
                                self._reactor.modify(
                                    self._conns[idx]._reg, INTEREST_WRITE,
                                )
                            except e:
                                _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                keep_alive = False
                    if not keep_alive:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                else:
                    # Still backed up OR hard error.
                    if self._conns[idx]._pending_len < 0:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # READING state.
            var keep_alive: Bool
            if self._chain:
                ref chain_ref = self._chain.value()
                keep_alive = serve_read_round_chained(
                    self._conns[idx],
                    self._io_buf,
                    self._config.to_parse_limits(),
                    self._config.enable_expect_continue,
                    chain_ref,
                    self._reqs_handled,
                    self._bytes_sent,
                )
            else:
                keep_alive = serve_read_round(
                    self._conns[idx],
                    self._io_buf,
                    self._resp_buf,
                    self._resp_len,
                    self._config.to_parse_limits(),
                    self._config.enable_expect_continue,
                    self._reqs_handled,
                    self._bytes_sent,
                )
            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                    try:
                        self._reactor.modify(
                            self._conns[idx]._reg, INTEREST_WRITE,
                        )
                    except e:
                        _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                        keep_alive = False
            if not keep_alive:
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            i = i + 1

        self._after_events(completions)
        return n_events

    def serve_for_iterations(
        mut self,
        max_iters: Int,
        timeout_us: Int32,
    ) raises -> HttpServerStats:
        """Drive up to `max_iters` poll cycles. State persists across
        calls; the returned stats are CUMULATIVE counters since server
        construction.

        For test orchestration: the test interleaves client send/recv
        with this method to step the server forward. The per-iteration
        timeout bounds the wall time so a hung client doesn't hang the
        test forever.
        """
        var iter_count = 0
        while iter_count < max_iters:
            _ = self.serve_one_iteration(timeout_us)
            iter_count = iter_count + 1
        return HttpServerStats(
            reqs_handled=self._reqs_handled,
            bytes_sent=self._bytes_sent,
        )

    def serve_one_iteration_dispatch[
        D: RequestDispatcher,
        RT: Runtime,
    ](
        mut self,
        mut dispatcher: D,
        timeout_us: Int32,
    ) raises -> Int:
        """Drive ONE poll cycle, routing parser-success through a
        `RequestDispatcher` conformer (the route→handler leaf the
        canned / chained paths lack).

        This is the runnable-service variant of `serve_one_iteration`: it
        reuses the SAME reactor accept loop, RFC-7230 parser, per-conn state
        machine, and EWOULDBLOCK-buffer machinery, replacing only the canned
        write with `dispatcher.dispatch[RT](reactor, parsed_request)`.

        The dispatcher is passed PER iteration (not owned by the server) so a
        stateful service (e.g. one mutating a DB through the handler) keeps
        the server transport-only.

        the server threads its OWN reactor
        (`self._reactor` — the one it just polled `poll_completions` on) into
        each `serve_read_round_dispatch[D, RT]` call, which forwards it to
        `dispatcher.dispatch[RT](reactor, req)`. So a handler that performs
        async I/O (the heartbeat handler's `[RT]` DB reads) PARKS on the SAME
        reactor that serves HTTP — one event loop, fully unified serving + DB.
        The `[RT]` is supplied by the caller; `RT.Sink` MUST equal the server
        reactor's sink (today `NoopSink`), enforced by the type of
        `self._reactor` at the `serve_read_round_dispatch` call below (a
        mismatched `RT.Sink` is a compile error there). No reactor is stored —
        it is threaded per-call as a `mut` borrow (no wildcard
        field, no borrow held across the poll).

        HTTP/1.1 over plaintext, and HTTP/2 over plaintext when
        `HttpServerConfig.h2_prior_knowledge` is set (its requests go to the
        router and the gRPC service, not to `dispatcher`). A TLS conn, on a
        server built with a TLS config, is dropped. The heartbeat listener is
        plaintext (TLS on the internal :8081 endpoint is a follow-on).

        Returns the number of reactor events processed this cycle.
        """
        # the server's reactor is `Reactor[NoopSink]`; the
        # dispatch seam wants `Reactor[RT.Sink]`. We constrain `RT.Sink ==
        # NoopSink` so the two are the SAME type, then `rebind` the field-typed
        # reactor reference to the trait-expected `Reactor[RT.Sink]` at each
        # dispatch call. The constraint makes this a compile-time-proven
        # no-op narrowing (a mismatched `RT.Sink` is a clean comptime error
        # here, not a confusing converter failure deeper in).
        comptime assert (RT.Sink == NoopSink), ("serve_one_iteration_dispatch[D, RT]: RT.Sink must be NoopSink " "(the HttpServer pins Reactor[NoopSink]).")
        var completions = self._reactor.poll_completions(timeout_us)
        var n_events = len(completions)
        var i = 0
        while i < n_events:
            var c = completions[i]
            var ev_fd = Int32(c.op_id)
            if ev_fd == self._listen_fd:
                try:
                    self._accept_new()
                except e:
                    _ = e  # cov: unreachable accept_one_and_register raises only if registering a just-accepted fd fails
                i = i + 1
                continue

            var maybe_idx = self._fd_to_idx.find(Int(ev_fd))
            if not maybe_idx:
                i = i + 1
                continue
            var idx = maybe_idx.value()

            # A plaintext h2 conn (`HttpServerConfig.h2_prior_knowledge`).
            if self._serve_h2_or_sniff(idx):
                i = i + 1
                continue
            # A TLS/H2 conn accepted by `serve_one_iteration` (same table) can
            # reach this loop: drop it unread rather than mis-dispatch it.
            if self._conns[idx].is_tls() or self._conns[idx].is_h2():
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                var drained = resume_pending_write(
                    self._conns[idx], self._bytes_sent,
                )
                if drained:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_READ:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_READ,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                _ = e2  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            i = i + 1  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            continue  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                    var keep_alive_w = serve_read_round_dispatch[D, RT](
                        self._conns[idx],
                        rebind[Reactor[RT.Sink]](self._reactor),
                        self._io_buf,
                        self._config.to_parse_limits(),
                        self._config.enable_expect_continue,
                        dispatcher,
                        self._reqs_handled,
                        self._bytes_sent,
                        self._config.trace_project,
                    )
                    if self._conns[idx]._state == (
                        CONN_STATE_WAITING_FOR_WRITABLE
                    ):
                        if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                            try:
                                self._reactor.modify(
                                    self._conns[idx]._reg, INTEREST_WRITE,
                                )
                            except e:
                                _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                keep_alive_w = False
                    if not keep_alive_w:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                else:
                    if self._conns[idx]._pending_len < 0:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # READING state — dispatch.
            var keep_alive = serve_read_round_dispatch[D, RT](
                self._conns[idx],
                rebind[Reactor[RT.Sink]](self._reactor),
                self._io_buf,
                self._config.to_parse_limits(),
                self._config.enable_expect_continue,
                dispatcher,
                self._reqs_handled,
                self._bytes_sent,
                self._config.trace_project,
            )
            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                    try:
                        self._reactor.modify(
                            self._conns[idx]._reg, INTEREST_WRITE,
                        )
                    except e:
                        _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                        keep_alive = False
            if not keep_alive:
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            i = i + 1

        self._after_events(completions)
        return n_events

    def serve_one_iteration_dispatch_chained[
        D: CtxRequestDispatcher,
        M: Middleware,
        RT: Runtime,
    ](
        mut self,
        mut chain: MiddlewareChain,
        mut auth_mw: M,
        mut dispatcher: D,
        timeout_us: Int32,
    ) raises -> Int:
        """Drive ONE poll cycle, routing parser-success through the MIDDLEWARE
        CHAIN and THEN a `CtxRequestDispatcher`.

        This is the middleware-in-path variant of `serve_one_iteration_dispatch`:
        identical reactor accept loop / parser / per-conn state machine /
        EWOULDBLOCK-buffer machinery, but the per-request leaf runs
        `serve_read_round_dispatch_chained[D, M, RT]` — the chain's `before`
        legs (CORS / Tracing / Logging, then `auth_mw` which resolves
        `ctx.principal` or short-circuits 401) run BEFORE the dispatcher, and
        a 401 short-circuit means the dispatcher / handler is never reached.

        Backward-compat: this is ADDITIVE. Chain-less callers (JobDispatcher,
        McpHttpDispatcher) keep using `serve_one_iteration_dispatch[D, RT]` and
        are completely untouched. The chain + auth middleware are passed PER
        iteration (not owned by the server) so the caller owns their lifetime.

        the server threads its OWN reactor into the
        chained dispatch, so the dispatcher's handler async I/O parks on the
        SAME reactor that serves HTTP. `RT.Sink` MUST equal the server reactor's
        sink (`NoopSink`) — enforced by the constraint below.

        HTTP/1.1 over plaintext, and HTTP/2 over plaintext when
        `HttpServerConfig.h2_prior_knowledge` is set (its requests go to the
        router and the gRPC service, not through the chain). A TLS conn, on a
        server built with a TLS config, is dropped. Returns the number of
        reactor events processed.
        """
        comptime assert (RT.Sink == NoopSink), ("serve_one_iteration_dispatch_chained[D, M, RT]: RT.Sink must be " "NoopSink (the HttpServer pins Reactor[NoopSink]).")
        var completions = self._reactor.poll_completions(timeout_us)
        var n_events = len(completions)
        var i = 0
        while i < n_events:
            var c = completions[i]
            var ev_fd = Int32(c.op_id)
            if ev_fd == self._listen_fd:
                try:
                    self._accept_new()
                except e:
                    _ = e  # cov: unreachable accept_one_and_register raises only if registering a just-accepted fd fails
                i = i + 1
                continue

            var maybe_idx = self._fd_to_idx.find(Int(ev_fd))
            if not maybe_idx:
                i = i + 1
                continue
            var idx = maybe_idx.value()

            # A plaintext h2 conn (`HttpServerConfig.h2_prior_knowledge`).
            if self._serve_h2_or_sniff(idx):
                i = i + 1
                continue
            if self._conns[idx].is_tls() or self._conns[idx].is_h2():
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                var drained = resume_pending_write(
                    self._conns[idx], self._bytes_sent,
                )
                if drained:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_READ:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_READ,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                _ = e2  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                            i = i + 1  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            continue  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                    var keep_alive_w = serve_read_round_dispatch_chained[
                        D, M, RT
                    ](
                        self._conns[idx],
                        rebind[Reactor[RT.Sink]](self._reactor),
                        self._io_buf,
                        self._config.to_parse_limits(),
                        self._config.enable_expect_continue,
                        chain,
                        auth_mw,
                        dispatcher,
                        self._reqs_handled,
                        self._bytes_sent,
                    )
                    if self._conns[idx]._state == (
                        CONN_STATE_WAITING_FOR_WRITABLE
                    ):
                        if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                            try:
                                self._reactor.modify(
                                    self._conns[idx]._reg, INTEREST_WRITE,
                                )
                            except e:
                                _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                                keep_alive_w = False
                    if not keep_alive_w:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                else:
                    if self._conns[idx]._pending_len < 0:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # READING state — chained dispatch (middleware-in-path).
            var keep_alive = serve_read_round_dispatch_chained[D, M, RT](
                self._conns[idx],
                rebind[Reactor[RT.Sink]](self._reactor),
                self._io_buf,
                self._config.to_parse_limits(),
                self._config.enable_expect_continue,
                chain,
                auth_mw,
                dispatcher,
                self._reqs_handled,
                self._bytes_sent,
            )
            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                    try:
                        self._reactor.modify(
                            self._conns[idx]._reg, INTEREST_WRITE,
                        )
                    except e:
                        _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                        keep_alive = False
            if not keep_alive:
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            i = i + 1

        self._after_events(completions)
        return n_events

    def _deliver_suspended_responses[
        SD: SuspendableDispatcher,
    ](
        mut self,
        mut driver: SuspendableHandlerDriver[NoopSink, SD.Handler],
    ) raises:
        """Drain the driver's DELIVERED responses (finished suspendable frames)
        and write each one back to its originating connection (the conn whose fd
        == the frame's request_id). A delivered response may belong to a
        DIFFERENT conn than the one whose event triggered this cycle (a resume
        completes a frame that parked on an EARLIER cycle), which is exactly why
        the frame carries its conn fd as the routing key.

        For each delivered (request_id, response): look the fd up in
        `_fd_to_idx`; if the conn is still live, write the response (EWOULDBLOCK
        buffers + arms EPOLLOUT); a partial write leaves the conn in
        WAITING_FOR_WRITABLE (the normal write path drains it); a hard write
        error or a since-closed conn drops the conn. A response whose conn
        already vanished is discarded (benign — the client went away).

        The handler's response type `SD.Handler.Resp` MUST be `HttpResponse`
        (the seam serializes HTTP) — enforced by the constraint below; the
        `rebind` is the compile-time-proven no-op narrowing of the generic
        `SD.Handler.Resp` to the concrete `HttpResponse` the writer wants."""
        comptime assert (SD.Handler.Resp == HttpResponse), ("serve_one_iteration_dispatch_suspendable: the handler's response " "type (SD.Handler.Resp) must be HttpResponse.")
        var delivered = driver.take_delivered()
        var n = len(delivered)
        var k = 0
        while k < n:
            # Always take index 0 — take_at shifts the tail down, keeping the
            # drain dense across the n iterations.
            var rec = delivered.take_at(0)
            var rid = rec.request_id
            var maybe_idx = self._fd_to_idx.find(Int(rid))
            if maybe_idx:
                var idx = maybe_idx.value()
                # `rec.response` is statically typed `SD.Handler.Resp`, which the
                # constraint above proves is `HttpResponse`. `write_delivered_to_
                # conn[SD.Handler.Resp]` BORROWS it (no copy/move) and serializes
                # it via the proven generic→concrete reinterpret.
                var rw = write_delivered_to_conn[SD.Handler.Resp](
                    self._conns[idx],
                    rec.response,
                    self._reqs_handled,
                    self._bytes_sent,
                )
                if rw == 1:
                    # Partial write — arm EPOLLOUT so the pending tail drains via
                    # the normal WAITING_FOR_WRITABLE path on the next cycle.
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_WRITE,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                _ = e2  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                elif rw < 0:
                    try:
                        close_and_remove(self._conns, self._fd_to_idx, idx)
                    except e:
                        _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            # else: conn vanished before the response could be delivered — `rec`
            # (and its response) is dropped at end-of-iteration; benign.
            _ = rec^
            k = k + 1
        _ = delivered^

    def serve_one_iteration_dispatch_suspendable[
        SD: SuspendableDispatcher,
        RT: Runtime,
    ](
        mut self,
        mut dispatcher: SD,
        mut driver: SuspendableHandlerDriver[NoopSink, SD.Handler],
        timeout_us: Int32,
    ) raises -> Int:
        """Drive ONE poll cycle in the SUSPENDABLE serve loop (RUNTIME-STEP1
        Stage 3). ADDITIVE: this runs BESIDE `serve_one_iteration_dispatch[D,
        RT]`; it does NOT change any existing serve path.

        THE OP_ID DEMUX (the genuinely new piece) — a THIRD bucket beside the
        listener-fd and conn-fd buckets. `Completion.op_id` is a shared Int64
        namespace; the three buckets are checked in this strict order:
          1. `ev_op == self._listen_fd`           -> accept new conn(s).
          2. `op >= HANDLER_OP_ID_BIAS` AND the driver is parked on it
             (`driver.is_parked_op_id(op)`)        -> RESUME the parked handler
                                                       frame (NOT the conn read
                                                       path). The completion is
                                                       the handler's awaited I/O
                                                       (e.g. its PG read fd) — it
                                                       MUST NOT be demuxed to the
                                                       conn that happens to share
                                                       the fd value, which the
                                                       allocation-time op_id bias
                                                       (`Reactor.alloc_op_id`)
                                                       makes structurally
                                                       impossible (a parked op_id
                                                       is >= 2^40; an fd-cookie is
                                                       small).
          3. `self._fd_to_idx.find(op)`            -> a connection READ event:
                                                       run a suspendable read
                                                       round (parse -> make_frame
                                                       -> admit to driver).
        A mis-route in either direction corrupts the handler state machine (a
        conn-read completion stepping a parked frame) or mis-parses PG bytes as
        an HTTP request (a handler-resume completion entering the conn path); the
        bias + the strict ordering make both impossible.

        After processing each completion, the driver's DELIVERED responses
        (frames that finished this cycle — a one-step un-migrated handler, or a
        resumed migrated handler reaching DONE) are written back to their conns
        via `_deliver_suspended_responses`.

        UN-MIGRATED ZERO-CHANGE: with a dispatcher whose `make_frame` wraps every
        route in `SyncToSuspendable` (the Stage-3/4 default for un-converted
        routes), each request finishes in ONE admit step and is delivered the
        same cycle — byte-identical to `serve_one_iteration_dispatch`.

        `RT.Sink` MUST equal `NoopSink` (the HttpServer pins `Reactor[NoopSink]`,
        and the driver is `SuspendableHandlerDriver[NoopSink, ...]`) — enforced
        by the constraint below. Plaintext only (TLS/H2 conns are dropped).
        Returns the number of reactor events processed."""
        comptime assert (RT.Sink == NoopSink), ("serve_one_iteration_dispatch_suspendable[SD, RT]: RT.Sink must be " "NoopSink (the HttpServer pins Reactor[NoopSink]).")
        var completions = self._reactor.poll_completions(timeout_us)
        var n_events = len(completions)
        var i = 0
        while i < n_events:
            var c = completions[i]
            var ev_op = c.op_id

            # BUCKET 1 — listener fd: accept new conn(s).
            if ev_op == Int64(self._listen_fd):
                try:
                    self._accept_new()
                except e:
                    _ = e  # cov: unreachable accept_one_and_register raises only if registering a just-accepted fd fails
                i = i + 1
                continue

            # BUCKET 2 — a parked handler frame's awaited op_id (in the biased
            # space). Resume the frame; the conn path is NEVER reached for this
            # completion.
            if driver.is_parked_op_id(ev_op):
                # `driver` is SuspendableHandlerDriver[NoopSink, ...]; its
                # `resume` wants Reactor[NoopSink] — pass the server reactor
                # directly (no rebind; it IS Reactor[NoopSink]).
                driver.resume(ev_op, self._reactor)
                self._deliver_suspended_responses[SD](driver)
                i = i + 1
                continue

            # BUCKET 3 — a connection event (fd-cookie). Below
            # HANDLER_OP_ID_BIAS, so it is unambiguously a conn/listener fd.
            var ev_fd = Int32(ev_op)
            var maybe_idx = self._fd_to_idx.find(Int(ev_fd))
            if not maybe_idx:
                i = i + 1
                continue
            var idx = maybe_idx.value()

            if self._conns[idx].is_tls() or self._conns[idx].is_h2():
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # A conn mid pending-write: drain it (a delivered response that
            # partial-wrote on an earlier cycle).
            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                var drained = resume_pending_write(
                    self._conns[idx], self._bytes_sent,
                )
                if drained:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_READ:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_READ,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                _ = e2  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                else:
                    if self._conns[idx]._pending_len < 0:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # READING state — suspendable read round: parse -> make_frame ->
            # admit. The request_id is this conn's fd (the response routing key).
            var keep_alive = serve_read_round_suspendable[SD, RT](
                self._conns[idx],
                rebind[Reactor[RT.Sink]](self._reactor),
                self._io_buf,
                self._config.to_parse_limits(),
                self._config.enable_expect_continue,
                dispatcher,
                rebind[SuspendableHandlerDriver[RT.Sink, SD.Handler]](driver),
                Int64(ev_fd),
                self._reqs_handled,
                self._bytes_sent,
            )
            # Write back any responses delivered this cycle (one-step handlers).
            # A conn whose request PARKED is written nothing now (its response
            # lands on a later resume cycle).
            self._deliver_suspended_responses[SD](driver)
            if not keep_alive:
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            i = i + 1

        self._after_events(completions)
        return n_events

    def _deliver_erased_responses[
        ED: ErasedDispatcher,
    ](
        mut self,
        mut driver: ErasedHandlerDriver[NoopSink, ED.Resp],
    ) raises:
        """The TYPE-ERASED counterpart of `_deliver_suspended_responses`: drain the
        erased driver's DELIVERED responses (finished erased frames) and write each
        back to its originating connection (the conn whose fd == the frame's
        request_id). Identical delivery semantics — only the driver type differs
        (`ErasedHandlerDriver[NoopSink, ED.Resp]` instead of
        `SuspendableHandlerDriver[NoopSink, SD.Handler]`). `ED.Resp` MUST be
        `HttpResponse` (the seam serializes HTTP)."""
        comptime assert (ED.Resp == HttpResponse), ("serve_one_iteration_dispatch_erased: the dispatcher's response type " "(ED.Resp) must be HttpResponse.")
        var delivered = driver.take_delivered()
        var n = len(delivered)
        var k = 0
        while k < n:
            var rec = delivered.take_at(0)
            var rid = rec.request_id
            var maybe_idx = self._fd_to_idx.find(Int(rid))
            if maybe_idx:
                var idx = maybe_idx.value()
                var rw = write_delivered_to_conn[ED.Resp](
                    self._conns[idx],
                    rec.response,
                    self._reqs_handled,
                    self._bytes_sent,
                )
                if rw == 1:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_WRITE:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_WRITE,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                _ = e2  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                elif rw < 0:
                    try:
                        close_and_remove(self._conns, self._fd_to_idx, idx)
                    except e:
                        _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            _ = rec^
            k = k + 1
        _ = delivered^

    def serve_one_iteration_dispatch_erased[
        ED: ErasedDispatcher,
        RT: Runtime,
    ](
        mut self,
        mut dispatcher: ED,
        mut driver: ErasedHandlerDriver[NoopSink, ED.Resp],
        timeout_us: Int32,
    ) raises -> Int:
        """Drive ONE poll cycle in the TYPE-ERASED suspendable serve loop
        The scalable counterpart of
        `serve_one_iteration_dispatch_suspendable[SD, RT]`: identical OP_ID DEMUX
        (the three buckets — listener fd, biased parked-frame op_id, conn fd — in
        the SAME strict order), identical delivery, but the driver is
        `ErasedHandlerDriver[NoopSink, ED.Resp]` (NOT monomorphized on a handler
        type) and the read round is `serve_read_round_erased`. The dispatcher's
        `make_erased_frame` route-demuxes each request to its concrete handler and
        erases it into ONE `ErasedFrame` shape; the driver multiplexes N distinct
        handler types through one parked slab — no `KomiraSuspendableHandler` sum,
        no per-route serve-loop arm.

        `RT.Sink` AND `ED.Sink` MUST equal `NoopSink` (the HttpServer pins
        `Reactor[NoopSink]` + the erased driver is `ErasedHandlerDriver[NoopSink,
        ...]`). Plaintext only (TLS/H2 conns are dropped). Returns the number of
        reactor events processed."""
        comptime assert (RT.Sink == NoopSink) and (ED.Sink == NoopSink), ("serve_one_iteration_dispatch_erased[ED, RT]: RT.Sink AND ED.Sink " "must be NoopSink (the HttpServer pins Reactor[NoopSink]).")
        var completions = self._reactor.poll_completions(timeout_us)
        var n_events = len(completions)
        var i = 0
        while i < n_events:
            var c = completions[i]
            var ev_op = c.op_id

            # BUCKET 1 — listener fd: accept new conn(s).
            if ev_op == Int64(self._listen_fd):
                try:
                    self._accept_new()
                except e:
                    _ = e  # cov: unreachable accept_one_and_register raises only if registering a just-accepted fd fails
                i = i + 1
                continue

            # BUCKET 2 — a parked erased-handler frame's awaited op_id (biased).
            if driver.is_parked_op_id(ev_op):
                driver.resume(ev_op, self._reactor)
                self._deliver_erased_responses[ED](driver)
                i = i + 1
                continue

            # BUCKET 3 — a connection event (fd-cookie, below HANDLER_OP_ID_BIAS).
            var ev_fd = Int32(ev_op)
            var maybe_idx = self._fd_to_idx.find(Int(ev_fd))
            if not maybe_idx:
                i = i + 1
                continue
            var idx = maybe_idx.value()

            if self._conns[idx].is_tls() or self._conns[idx].is_h2():
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            if self._conns[idx]._state == CONN_STATE_WAITING_FOR_WRITABLE:
                var drained = resume_pending_write(
                    self._conns[idx], self._bytes_sent,
                )
                if drained:
                    if self._reactor.interest_set(self._conns[idx]._reg) != INTEREST_READ:
                        try:
                            self._reactor.modify(
                                self._conns[idx]._reg, INTEREST_READ,
                            )
                        except e:
                            _ = e  # cov: unreachable Reactor.modify fails only if epoll_ctl or kevent rejects a registered open fd
                            try:
                                close_and_remove(  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                    self._conns, self._fd_to_idx, idx,
                                )
                            except e2:  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                                _ = e2  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                else:
                    if self._conns[idx]._pending_len < 0:
                        try:
                            close_and_remove(
                                self._conns, self._fd_to_idx, idx,
                            )
                        except e:
                            _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
                i = i + 1
                continue

            # READING state — erased read round: parse -> make_erased_frame ->
            # admit. The request_id is this conn's fd (the response routing key).
            var keep_alive = serve_read_round_erased[ED, RT](
                self._conns[idx],
                rebind[Reactor[RT.Sink]](self._reactor),
                self._io_buf,
                self._config.to_parse_limits(),
                self._config.enable_expect_continue,
                dispatcher,
                rebind[ErasedHandlerDriver[ED.Sink, ED.Resp]](driver),
                Int64(ev_fd),
                self._reqs_handled,
                self._bytes_sent,
            )
            self._deliver_erased_responses[ED](driver)
            if not keep_alive:
                try:
                    close_and_remove(self._conns, self._fd_to_idx, idx)
                except e:
                    _ = e  # cov: unreachable close_and_remove raises only for an fd missing from fd_to_idx; idx came from it
            i = i + 1

        self._after_events(completions)
        return n_events

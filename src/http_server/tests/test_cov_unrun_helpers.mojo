# =============================================================================
# test_cov_unrun_helpers.mojo: the small public helpers no scenario test calls
# =============================================================================
#
# Each test calls one helper and asserts what it returns or changes, at an
# ordinary value and at a boundary.
#
# Groups (and the defect each would catch):
#   S  connection states and a connection's write buffer: a state number
#      outside the two h2 states answered as h2, a buffer view that starts
#      before the drained bytes, a clear that leaves the old length, a start
#      offset past the end read as a negative length.
#   C  the middleware chain: the trace project not kept, the CORS accessor
#      returning another slot, the free `run_chain` not running the chain.
#   M  the metrics types: a metric built with its endpoints swapped, a
#      cleared sink still holding entries, the borrowed sink or outer
#      middleware being a copy.
#   E  the error mapper's chain-driver stubs: a `before` that answers, an
#      `after` that edits the response.
#   D  `consumable_request_for`: the body or path parameters copied rather
#      than moved, or the method, path, query or headers lost.
#   R  `AppRouter.build`: a router that does not route like the constructor.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import RegistrationHandle
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpStream
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_server.connection import (
    CONN_STATE_H2_ACTIVE,
    CONN_STATE_H2_PREFACE_WAIT,
    CONN_STATE_READING,
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
    is_h2_state,
)
from http_server.dispatch import consumable_request_for
from http_server.middleware import (
    CorsMiddleware,
    ErrorMappingMiddleware,
    MiddlewareChain,
    RequestContext,
)
from http_server.middleware.chain import run_chain
from http_server.middleware.logging import LogEntry
from http_server.middleware.metrics import (
    CapturingSink,
    MetricsMiddleware,
    PairMiddleware,
    RequestMetric,
)
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.routing.route import AppRouter, Route, RouteBlock

comptime _Rt = BlockingRuntime[NoopSink]


# -----------------------------------------------------------------------------
# S: connection states and the write buffer.
# -----------------------------------------------------------------------------


def test_only_the_two_h2_states_are_h2_states() raises:
    assert_true(is_h2_state(CONN_STATE_H2_PREFACE_WAIT))
    assert_true(is_h2_state(CONN_STATE_H2_ACTIVE))
    assert_false(is_h2_state(CONN_STATE_READING))
    assert_false(is_h2_state(CONN_STATE_WAITING_FOR_WRITABLE))
    assert_false(is_h2_state(UInt8(16)))
    assert_false(is_h2_state(UInt8(17)))
    assert_false(is_h2_state(CONN_STATE_H2_PREFACE_WAIT - 1))
    assert_false(is_h2_state(CONN_STATE_H2_ACTIVE + 1))


def _socketpair() raises -> Array[Int32, 2]:
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a stack local that outlives the call; socketpair(2)
    # writes two ints into it and retains nothing.
    var rc = external_call["socketpair", Int32](
        Int32(1), Int32(1), Int32(0), pair.unsafe_ptr()
    )
    if rc < 0:
        raise Error("socketpair(AF_UNIX, SOCK_STREAM) failed")
    for i in range(2):
        if external_call["komira_fcntl_set_nonblock", Int32](pair[i]) < 0:
            raise Error("set_nonblock failed")
    return pair^


def _bytes(*values: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def _view_of(entry: ConnEntry) -> List[UInt8]:
    var out = List[UInt8]()
    var view = entry.pending_view()
    for i in range(len(view)):
        out.append(view[i])
    return out^


def test_a_new_connection_keeps_alive_with_nothing_pending() raises:
    var fds = _socketpair()
    var entry = ConnEntry(
        stream=TcpStream(fds[0]), reg=RegistrationHandle(_fd=fds[0])
    )
    assert_true(entry.keep_alive())
    assert_equal(entry.state(), CONN_STATE_READING)
    assert_equal(entry.pending_len(), 0)
    assert_equal(entry.pending_off(), 0)
    assert_equal(entry.head_carry_len(), 0)
    _ = external_call["close", Int32](fds[1])


def test_the_pending_tail_is_drained_marked_failed_and_cleared() raises:
    var fds = _socketpair()
    var entry = ConnEntry(
        stream=TcpStream(fds[0]), reg=RegistrationHandle(_fd=fds[0])
    )
    entry.set_pending_from_list(_bytes(10, 11, 12), 0)
    assert_equal(entry.pending_len(), 3)
    assert_equal(entry.pending_off(), 0)
    assert_equal(entry.state(), CONN_STATE_WAITING_FOR_WRITABLE)
    assert_equal(len(_view_of(entry)), 3)
    assert_equal(_view_of(entry)[0], UInt8(10))
    assert_equal(_view_of(entry)[2], UInt8(12))

    entry.drain_pending(2)
    assert_equal(entry.pending_off(), 2)
    assert_equal(len(_view_of(entry)), 1)
    assert_equal(_view_of(entry)[0], UInt8(12))

    entry.mark_pending_error()
    assert_equal(entry.pending_len(), -1)

    entry.clear_pending()
    assert_equal(entry.pending_len(), 0)
    assert_equal(entry.pending_off(), 0)
    assert_equal(entry.state(), CONN_STATE_READING)
    assert_equal(len(_view_of(entry)), 0)
    _ = external_call["close", Int32](fds[1])


def test_set_pending_from_list_holds_the_tail_from_the_start_offset() raises:
    var fds = _socketpair()
    var entry = ConnEntry(
        stream=TcpStream(fds[0]), reg=RegistrationHandle(_fd=fds[0])
    )
    var src = _bytes(1, 2, 3, 4, 5, 6)
    entry.set_pending_from_list(src, 2)
    assert_equal(entry.pending_len(), 4)
    assert_equal(entry.pending_off(), 0)
    assert_equal(entry.state(), CONN_STATE_WAITING_FOR_WRITABLE)
    var got = _view_of(entry)
    assert_equal(len(got), 4)
    assert_equal(got[0], UInt8(3))
    assert_equal(got[3], UInt8(6))

    # A start offset past the end leaves an empty tail, never a negative
    # length.
    entry.set_pending_from_list(src, 9)
    assert_equal(entry.pending_len(), 0)
    assert_equal(len(_view_of(entry)), 0)
    assert_equal(entry.state(), CONN_STATE_WAITING_FOR_WRITABLE)

    # A start offset of the length is the boundary: empty as well.
    entry.set_pending_from_list(src, 6)
    assert_equal(entry.pending_len(), 0)
    _ = external_call["close", Int32](fds[1])


def test_head_carry_len_counts_the_kept_head_bytes() raises:
    var fds = _socketpair()
    var entry = ConnEntry(
        stream=TcpStream(fds[0]), reg=RegistrationHandle(_fd=fds[0])
    )
    var part = _bytes(71, 69, 84)
    assert_true(entry.carry_head(Span(part)))
    assert_equal(entry.head_carry_len(), 3)
    _ = external_call["close", Int32](fds[1])


# -----------------------------------------------------------------------------
# C: the middleware chain.
# -----------------------------------------------------------------------------


def test_trace_project_is_empty_until_set() raises:
    var chain = MiddlewareChain.default()
    assert_equal(chain.trace_project(), String(""))
    chain = chain^.with_trace_project(String("proj-1"))
    assert_equal(chain.trace_project(), String("proj-1"))
    chain = chain^.with_trace_project(String(""))
    assert_equal(chain.trace_project(), String(""))


def test_cors_ref_is_the_cors_slot() raises:
    var chain = MiddlewareChain.default()
    assert_true(Bool(chain.cors_ref()))
    var bare = MiddlewareChain()
    assert_false(Bool(bare.cors_ref()))
    assert_false(bare.has_cors())


def test_run_chain_returns_the_canned_response_through_the_chain() raises:
    var chain = MiddlewareChain.default()
    var req = HttpRequest(HttpMethod.get(), String("/via-run-chain"))
    var outcome = run_chain(chain, req^, HttpResponse.ok(String("canned")))
    assert_equal(Int(outcome.response.status), 200)
    assert_false(outcome.short_circuited)
    assert_equal(len(outcome.response.body), 6)
    ref lg = chain.logging_ref()
    assert_equal(lg.value().entries_len(), 1)
    assert_equal(lg.value().entry(0).path, String("/via-run-chain"))


# -----------------------------------------------------------------------------
# M: the metrics types.
# -----------------------------------------------------------------------------


def test_request_metric_of_keeps_both_endpoints_in_order() raises:
    var entry = LogEntry(
        method=HttpMethod.get(),
        path=String("/m"),
        status=Int32(204),
        latency_ns=UInt64(7),
        span_id=UInt64(3),
        short_circuit=False,
    )
    var m = RequestMetric.of(entry^, UInt64(100), UInt64(250))
    assert_equal(m.start_mono_ns, UInt64(100))
    assert_equal(m.end_mono_ns, UInt64(250))
    assert_equal(m.entry.path, String("/m"))
    assert_equal(m.entry.status, Int32(204))
    assert_equal(m.entry.latency_ns, UInt64(7))
    assert_equal(m.entry.span_id, UInt64(3))


def test_capturing_sink_clear_drops_every_entry_and_keeps_working() raises:
    var sink = CapturingSink()
    var entry = LogEntry(
        method=HttpMethod.get(),
        path=String("/a"),
        status=Int32(200),
        latency_ns=UInt64(0),
        span_id=UInt64(0),
        short_circuit=False,
    )
    sink.record(RequestMetric.of(entry, UInt64(1), UInt64(2)))
    sink.record(RequestMetric.of(entry, UInt64(3), UInt64(4)))
    assert_equal(sink.len(), 2)
    sink.clear()
    assert_equal(sink.len(), 0)
    sink.record(RequestMetric.of(entry, UInt64(5), UInt64(6)))
    assert_equal(sink.len(), 1)
    assert_equal(sink.at(0).start_mono_ns, UInt64(5))


def test_metrics_middleware_sink_mut_drains_the_configured_sink() raises:
    var mw = MetricsMiddleware[CapturingSink].new(CapturingSink())
    var req = HttpRequest(HttpMethod.get(), String("/drain"))
    var resp = HttpResponse(status=Int32(200))
    var ctx = RequestContext.new()
    _ = mw.before(req, ctx)
    mw.after(req, resp, ctx)
    assert_equal(mw.sink_ref().len(), 1)
    mw.sink_mut().clear()
    assert_equal(mw.sink_ref().len(), 0)


def test_pair_middleware_outer_mut_is_the_outer_member_itself() raises:
    var pair = PairMiddleware[
        MetricsMiddleware[CapturingSink], PassthroughMiddleware
    ].of(
        MetricsMiddleware[CapturingSink].new(CapturingSink()),
        PassthroughMiddleware(),
    )
    var req = HttpRequest(HttpMethod.get(), String("/pair"))
    var resp = HttpResponse(status=Int32(200))
    var ctx = RequestContext.new()
    _ = pair.before(req, ctx)
    pair.after(req, resp, ctx)
    assert_equal(pair.outer_ref().sink_ref().len(), 1)
    pair.outer_mut().sink_mut().clear()
    assert_equal(pair.outer_ref().sink_ref().len(), 0)


def test_pair_middleware_inner_ref_is_the_inner_member_itself() raises:
    var pair = PairMiddleware[
        PassthroughMiddleware, MetricsMiddleware[CapturingSink]
    ].of(
        PassthroughMiddleware(),
        MetricsMiddleware[CapturingSink].new(CapturingSink()),
    )
    var req = HttpRequest(HttpMethod.get(), String("/inner"))
    var resp = HttpResponse(status=Int32(200))
    var ctx = RequestContext.new()
    _ = pair.before(req, ctx)
    pair.after(req, resp, ctx)
    assert_equal(pair.inner_ref().sink_ref().len(), 1)
    assert_equal(pair.inner_ref().sink_ref().at(0).entry.path, String("/inner"))


# -----------------------------------------------------------------------------
# E: the error mapper's chain-driver stubs.
# -----------------------------------------------------------------------------


def test_error_mapper_before_and_after_leave_request_and_response_alone() raises:
    var em = ErrorMappingMiddleware.default()
    var req = HttpRequest(HttpMethod.get(), String("/e"))
    var ctx = RequestContext.new()
    assert_false(Bool(em.before(req, ctx)))
    assert_false(ctx.short_circuit)
    var resp = HttpResponse(status=Int32(418))
    em.after(req, resp, ctx)
    assert_equal(Int(resp.status), 418)
    assert_equal(len(resp.body), 0)
    assert_equal(em.diagnostic_log_len(), 0)


# -----------------------------------------------------------------------------
# D: consumable_request_for.
# -----------------------------------------------------------------------------


def test_consumable_request_moves_body_and_params_and_copies_the_rest() raises:
    var req = HttpRequest(HttpMethod.post(), String("/items/7"))
    req.query_string = String("a=1&b=2")
    req.headers[String("x-one")] = String("1")
    req.body = _bytes(9, 8, 7)
    req.path_params[String("id")] = String("7")

    var owned = consumable_request_for(req)

    assert_equal(owned.method.code, HttpMethod.post().code)
    assert_equal(owned.path, String("/items/7"))
    assert_equal(owned.query_string, String("a=1&b=2"))
    assert_equal(owned.headers[String("x-one")], String("1"))
    assert_equal(len(owned.body), 3)
    assert_equal(owned.body[0], UInt8(9))
    assert_equal(owned.path_params[String("id")], String("7"))

    assert_equal(req.method.code, HttpMethod.post().code)
    assert_equal(req.path, String("/items/7"))
    assert_equal(req.query_string, String("a=1&b=2"))
    assert_equal(req.headers[String("x-one")], String("1"))
    assert_equal(len(req.body), 0)
    assert_equal(len(req.path_params), 0)


def test_consumable_request_of_an_empty_request_is_empty() raises:
    var req = HttpRequest()
    var owned = consumable_request_for(req)
    assert_equal(owned.path, String(""))
    assert_equal(len(owned.body), 0)
    assert_equal(len(owned.path_params), 0)


# -----------------------------------------------------------------------------
# R: AppRouter.build.
# -----------------------------------------------------------------------------


struct _PingRoute(Movable, Deinitable, Route):
    comptime METHOD = HttpMethod.get()
    comptime PATTERN = "/ping"

    def __init__(out self):
        pass

    def handle[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        _ = req^
        return HttpResponse.ok(String("pong"))


def test_app_router_build_routes_like_the_constructor() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var router = AppRouter[_PingRoute].build(
        RouteBlock[_PingRoute](_PingRoute())
    )
    assert_equal(router.route_count(), 1)
    var hit = router.dispatch[_Rt](
        reactor, HttpRequest(HttpMethod.get(), String("/ping"))
    )
    assert_equal(Int(hit.status), 200)
    assert_equal(len(hit.body), 4)
    var miss = router.dispatch[_Rt](
        reactor, HttpRequest(HttpMethod.get(), String("/other"))
    )
    assert_equal(Int(miss.status), 404)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
